#!/bin/bash

# Script principal de deployment para AWS Cloud
# Despliega toda la infraestructura y servicios del sistema de alertas vehiculares

set -e

# Configuración
PROJECT_NAME=${PROJECT_NAME:-vehicle-alerts}
ENVIRONMENT=${ENVIRONMENT:-prod}
REGION=${REGION:-us-east-1}
STACK_NAME="${PROJECT_NAME}-${ENVIRONMENT}-main"
ALERT_EMAIL=${ALERT_EMAIL:-}
GMAIL_USER=${GMAIL_USER:-}
GMAIL_APP_PASS=${GMAIL_APP_PASS:-}

echo "🚀 Deployment del Sistema de Alertas Vehiculares a AWS Cloud"
echo "============================================================="
echo "📋 Proyecto: $PROJECT_NAME"
echo "🌍 Ambiente: $ENVIRONMENT"
echo "🗺️  Región: $REGION"
echo "📦 Stack: $STACK_NAME"
echo

# Validaciones previas
echo "🔍 Validaciones previas..."

# Verificar AWS CLI
if ! command -v aws &> /dev/null; then
    echo "❌ Error: AWS CLI no está instalado"
    exit 1
fi

# Verificar credenciales AWS
if ! aws sts get-caller-identity >/dev/null 2>&1; then
    echo "❌ Error: Credenciales AWS no configuradas"
    echo "💡 Configura credenciales con: aws configure"
    exit 1
fi

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "✅ AWS CLI configurado - Cuenta: $ACCOUNT_ID"

# Verificar Docker
if ! command -v docker &> /dev/null; then
    echo "❌ Error: Docker no está instalado"
    exit 1
fi

echo "✅ Docker disponible"

# Verificar email para alertas (SES)
if [ -z "$ALERT_EMAIL" ]; then
    echo "❌ Error: ALERT_EMAIL es requerido para configurar SES"
    echo "💡 Usa: export ALERT_EMAIL=\"tu-email@gmail.com\""
    echo "💡 Este email debe ser verificado en SES para recibir alertas"
    exit 1
fi

# Verificar credenciales Gmail (fallback para LocalStack)
if [ -z "$GMAIL_USER" ] || [ -z "$GMAIL_APP_PASS" ]; then
    echo "⚠️  Credenciales Gmail no proporcionadas (opcional - solo para fallback)"
    echo "💡 Puedes configurarlas después con: ./configure-secrets.sh"
    GMAIL_USER="temp-user@gmail.com"
    GMAIL_APP_PASS="temp-password"
fi

echo "📧 Email principal (SES): $ALERT_EMAIL"
echo "📧 Gmail fallback: $GMAIL_USER"
echo

# Paso 1: Deployment de infraestructura
echo "📦 PASO 1: Desplegando infraestructura CloudFormation..."
echo "-------------------------------------------------------"

aws cloudformation deploy \
    --template-file infrastructure/cloudformation/main.yaml \
    --stack-name "$STACK_NAME" \
    --parameter-overrides \
        ProjectName="$PROJECT_NAME" \
        Environment="$ENVIRONMENT" \
        AlertEmail="$ALERT_EMAIL" \
        GmailUser="$GMAIL_USER" \
        GmailAppPassword="$GMAIL_APP_PASS" \
    --capabilities CAPABILITY_NAMED_IAM \
    --region "$REGION" \
    --no-fail-on-empty-changeset

echo "✅ Infraestructura desplegada"
echo

# Paso 2: Configurar variables de entorno
echo "🔧 PASO 2: Configurando variables de entorno..."
echo "-----------------------------------------------"

./configure-env.sh "$STACK_NAME" "$REGION"

echo "✅ Variables configuradas"
echo

# Paso 3: Construir y subir imágenes Docker
echo "🐳 PASO 3: Construyendo y subiendo imágenes Docker..."
echo "----------------------------------------------------"

# Obtener URIs de ECR
INGESTION_REPO=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`IngestionRepositoryURI`].OutputValue' \
    --output text)

WORKER_EMERGENCY_REPO=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`WorkerEmergencyRepositoryURI`].OutputValue' \
    --output text)

WORKER_POSITION_REPO=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`WorkerPositionRepositoryURI`].OutputValue' \
    --output text)

LOGS_AGGREGATOR_REPO=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`LogsAggregatorRepositoryURI`].OutputValue' \
    --output text)

echo "📋 Repositorios ECR:"
echo "   Ingestion: $INGESTION_REPO"
echo "   Worker Emergency: $WORKER_EMERGENCY_REPO"
echo "   Worker Position: $WORKER_POSITION_REPO"
echo "   Logs Aggregator: $LOGS_AGGREGATOR_REPO"
echo

# Login a ECR
echo "🔐 Autenticando con ECR..."
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com"

# Construir y subir cada imagen
echo "🔨 Construyendo imágenes..."

services=("ingestion" "worker-emergency" "worker-position" "logs-aggregator")
repos=("$INGESTION_REPO" "$WORKER_EMERGENCY_REPO" "$WORKER_POSITION_REPO" "$LOGS_AGGREGATOR_REPO")

for i in "${!services[@]}"; do
    service="${services[$i]}"
    repo="${repos[$i]}"
    
    echo "📦 Construyendo $service..."
    
    docker build -t "$service" "services/$service/"
    docker tag "$service:latest" "$repo:latest"
    
    echo "⬆️  Subiendo $service a ECR..."
    docker push "$repo:latest"
    
    echo "✅ $service desplegado"
done

echo "✅ Todas las imágenes subidas a ECR"
echo

# Paso 4: Actualizar servicios ECS
echo "🚀 PASO 4: Iniciando servicios ECS..."
echo "------------------------------------"

ECS_CLUSTER=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`ClusterName`].OutputValue' \
    --output text)

echo "🎯 Cluster ECS: $ECS_CLUSTER"

# Forzar nuevo deployment de servicios para usar imágenes actualizadas
services_ecs=("ingestion" "worker-emergency" "worker-position" "logs-aggregator")

for service in "${services_ecs[@]}"; do
    service_name="$PROJECT_NAME-$ENVIRONMENT-$service"
    echo "🔄 Actualizando servicio: $service_name"
    
    aws ecs update-service \
        --cluster "$ECS_CLUSTER" \
        --service "$service_name" \
        --force-new-deployment \
        --region "$REGION" \
        >/dev/null
    
    echo "✅ $service_name actualizado"
done

echo "✅ Servicios ECS iniciados"
echo

# Paso 5.5: Verificar email SES automáticamente
echo "📧 PASO 5.5: Verificando configuración SES..."
echo "---------------------------------------------"

# Verificar identidad SES
echo "🔍 Verificando identidad SES para: $ALERT_EMAIL"
SES_STATUS=$(aws ses get-identity-verification-attributes \
    --identities "$ALERT_EMAIL" \
    --region "$REGION" \
    --query 'VerificationAttributes."'$ALERT_EMAIL'".VerificationStatus' \
    --output text 2>/dev/null || echo "NotFound")

if [ "$SES_STATUS" = "Success" ]; then
    echo "✅ Email $ALERT_EMAIL está verificado en SES"
    
    # Verificar si estamos en sandbox
    SEND_QUOTA=$(aws ses get-send-quota --region "$REGION" --query 'Max24HourSend' --output text)
    if [ "$SEND_QUOTA" = "200.0" ] || [ "$SEND_QUOTA" = "200" ]; then
        echo "⚠️  ATENCIÓN: SES está en modo Sandbox (límite: 200 emails/día)"
        echo "💡 Para producción, solicita salida de Sandbox en AWS Support"
    else
        echo "✅ SES en modo Producción (límite: $SEND_QUOTA emails/día)"
    fi
    
    # Verificar template
    TEMPLATE_STATUS=$(aws ses get-template \
        --template-name "$PROJECT_NAME-$ENVIRONMENT-emergency-alert" \
        --region "$REGION" \
        --query 'Template.TemplateName' \
        --output text 2>/dev/null || echo "NotFound")
    
    if [ "$TEMPLATE_STATUS" != "NotFound" ]; then
        echo "✅ Template SES configurado correctamente"
    else
        echo "⚠️  Template SES no encontrado"
    fi
    
elif [ "$SES_STATUS" = "Pending" ]; then
    echo "⏳ Email $ALERT_EMAIL pendiente de verificación"
    echo "📧 Revisa tu bandeja de entrada y confirma la verificación"
else
    echo "❌ Email $ALERT_EMAIL no está verificado o no existe"
    echo "🔧 Iniciando verificación automática..."
    
    # Intentar verificar automáticamente
    aws ses verify-email-identity \
        --email-address "$ALERT_EMAIL" \
        --region "$REGION" >/dev/null 2>&1
    
    echo "📧 Email de verificación enviado a: $ALERT_EMAIL"
    echo "⚠️  IMPORTANTE: Revisa tu bandeja de entrada y confirma la verificación"
fi

echo "✅ Verificación SES completada"
echo

# Paso 5: Deployment de monitoring (opcional)
echo "📊 PASO 5: Desplegando monitoring CloudWatch..."
echo "----------------------------------------------"

if [ -f "infrastructure/cloudformation/monitoring.yaml" ]; then
    aws cloudformation deploy \
        --template-file infrastructure/cloudformation/monitoring.yaml \
        --stack-name "$STACK_NAME-monitoring" \
        --parameter-overrides \
            ProjectName="$PROJECT_NAME" \
            Environment="$ENVIRONMENT" \
            AlarmEmail="$GMAIL_USER" \
        --region "$REGION" \
        --no-fail-on-empty-changeset

    echo "✅ Monitoring desplegado"
else
    echo "⚠️  Archivo monitoring.yaml no encontrado, saltando..."
fi

echo

# Paso 6: Verificación del deployment
echo "🔍 PASO 6: Verificando deployment..."
echo "-----------------------------------"

# Verificar servicios ECS
echo "📋 Estado de servicios ECS:"
aws ecs describe-services \
    --cluster "$ECS_CLUSTER" \
    --services \
        "$PROJECT_NAME-$ENVIRONMENT-ingestion" \
        "$PROJECT_NAME-$ENVIRONMENT-worker-emergency" \
        "$PROJECT_NAME-$ENVIRONMENT-worker-position" \
        "$PROJECT_NAME-$ENVIRONMENT-logs-aggregator" \
    --region "$REGION" \
    --query 'services[*].[serviceName,status,runningCount,desiredCount]' \
    --output table

# Obtener API Gateway endpoint
API_GATEWAY_ENDPOINT=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`APIGatewayEndpoint`].OutputValue' \
    --output text)

echo
echo "🎉 DEPLOYMENT COMPLETADO"
echo "========================"
echo
echo "📍 Endpoints principales:"
echo "   API Gateway: $API_GATEWAY_ENDPOINT"
echo "   Events: $API_GATEWAY_ENDPOINT/events"
echo "   Health: $API_GATEWAY_ENDPOINT/health"
echo
echo "🎯 ECS Cluster: $ECS_CLUSTER"
echo "📧 Email configurado: $GMAIL_USER"
echo
echo "📊 CloudWatch Dashboard: https://$REGION.console.aws.amazon.com/cloudwatch/home?region=$REGION#dashboards:name=$PROJECT_NAME-$ENVIRONMENT-system-dashboard"
echo
echo "🧪 Próximos pasos:"
echo "   1. **Email SES**: Verificación realizada automáticamente"
echo "      - Si aparece ⏳ o ❌ arriba, revisa tu bandeja: $ALERT_EMAIL"
echo "      - Consola SES: https://$REGION.console.aws.amazon.com/sesv2/home?region=$REGION#/identities"
echo "      - Para producción, solicita salida de Sandbox en AWS Support"
echo
echo "   2. Configurar credenciales Gmail fallback (opcional):"
echo "      ./configure-secrets.sh"
echo
echo "   3. Ejecutar prueba de carga:"
echo "      ./run-k6-test.sh"
echo
echo "   4. Verificar logs y métricas SES:"
echo "      aws logs filter-log-events --log-group-name=/ecs/$PROJECT_NAME-$ENVIRONMENT/worker-emergency --region $REGION"
echo "      aws ses get-send-statistics --region $REGION"
echo
echo "   5. CloudWatch Dashboard:"
echo "      https://$REGION.console.aws.amazon.com/cloudwatch/home?region=$REGION#dashboards:name=$PROJECT_NAME-$ENVIRONMENT-system-dashboard"
echo
echo "   6. Limpiar recursos (cuando termines):"
echo "      ./cleanup.sh"
echo
echo "📧 **VERIFICACIÓN SES REQUERIDA**"
echo "================================================"
echo "⚠️  IMPORTANTE: El email $ALERT_EMAIL debe ser verificado en SES antes de poder enviar alertas."
echo "⚠️  Si estás en SES Sandbox, solo puedes enviar a emails verificados."
echo "⚠️  Para producción, solicita salida de SES Sandbox en AWS Support."
echo
echo "✅ Sistema de alertas vehiculares desplegado exitosamente en AWS!"