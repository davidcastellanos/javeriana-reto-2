#!/bin/bash

# Script para configurar variables de entorno después del deployment CloudFormation
# Este script extrae los outputs de CloudFormation y actualiza .env.production

set -e

STACK_NAME=${1:-vehicle-alerts-prod-main}
REGION=${2:-us-east-1}
ENV_FILE="config/.env.production"

echo "🔧 Configurando variables de entorno desde CloudFormation..."
echo "📋 Stack: $STACK_NAME"
echo "🌍 Región: $REGION"
echo

# Verificar que el stack existe
if ! aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "❌ Error: Stack $STACK_NAME no encontrado en región $REGION"
    exit 1
fi

echo "✅ Stack encontrado, extrayendo outputs..."

# Extraer outputs del stack
OUTPUTS=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs' \
    --output json)

# Función para extraer valor de output
get_output_value() {
    local key=$1
    echo "$OUTPUTS" | jq -r ".[] | select(.OutputKey==\"$key\") | .OutputValue"
}

# Extraer valores necesarios
API_GATEWAY_ENDPOINT=$(get_output_value "APIGatewayEndpoint")
EMERGENCY_QUEUE_URL=$(get_output_value "EmergencyQueueUrl")
POSITION_QUEUE_URL=$(get_output_value "PositionQueueUrl")
LOGS_QUEUE_URL=$(get_output_value "LogsQueueUrl")
ECS_CLUSTER=$(get_output_value "ECSCluster")

# Valores SES
SES_CONFIG_SET=$(get_output_value "SESConfigurationSet")
VERIFIED_EMAIL=$(get_output_value "VerifiedEmail")
EMAIL_TEMPLATE_NAME=$(get_output_value "EmailTemplateName")

echo "📊 Valores extraídos:"
echo "   API Gateway: $API_GATEWAY_ENDPOINT"
echo "   Emergency Queue: $EMERGENCY_QUEUE_URL"
echo "   Position Queue: $POSITION_QUEUE_URL"
echo "   Logs Queue: $LOGS_QUEUE_URL"
echo "   ECS Cluster: $ECS_CLUSTER"
echo "   SES Config Set: $SES_CONFIG_SET"
echo "   Verified Email: $VERIFIED_EMAIL"
echo "   Email Template: $EMAIL_TEMPLATE_NAME"
echo

# Crear archivo .env.production actualizado
cat > "$ENV_FILE" << EOF
# Configuración AWS Producción - Sistema de Alertas Vehiculares
# Generado automáticamente desde CloudFormation Stack: $STACK_NAME
# Fecha: $(date)

# AWS Configuration
AWS_DEFAULT_REGION=$REGION
PROJECT_NAME=vehicle-alerts
ENVIRONMENT=prod

# SQS Configuration (URLs reales desde CloudFormation)
SQS_EVENTS_EMERGENCY_URL=$EMERGENCY_QUEUE_URL
SQS_EVENTS_POSITION_URL=$POSITION_QUEUE_URL
SQS_LOGS_URL=$LOGS_QUEUE_URL

# NO configurar SQS_ENDPOINT para AWS real
# SQS_ENDPOINT=

# API Gateway Configuration
API_GATEWAY_ENDPOINT=$API_GATEWAY_ENDPOINT
EVENTS_ENDPOINT=$API_GATEWAY_ENDPOINT/events
HEALTH_ENDPOINT=$API_GATEWAY_ENDPOINT/health

# ECS Configuration
ECS_CLUSTER_ARN=$ECS_CLUSTER

# CloudWatch Logs
LOG_GROUP_NAME=/ecs/vehicle-alerts-prod/logs-aggregator

# SES Configuration (AWS Simple Email Service)
VERIFIED_EMAIL=$VERIFIED_EMAIL
EMAIL_TEMPLATE_NAME=$EMAIL_TEMPLATE_NAME
SES_CONFIG_SET=$SES_CONFIG_SET

# Gmail Configuration Fallback (desde AWS Secrets Manager)
# Los valores reales están en Secrets Manager: vehicle-alerts/prod/gmail-credentials
# Solo se usan como fallback si SES no está disponible

# ECS Task Configuration
TASK_CPU=256
TASK_MEMORY=512
EMERGENCY_TASK_CPU=512
EMERGENCY_TASK_MEMORY=1024

# Rate Limiting (configurado en API Gateway)
API_GATEWAY_RATE_LIMIT=15
API_GATEWAY_BURST_LIMIT=30

# Deployment Configuration
DESIRED_COUNT_INGESTION=2
DESIRED_COUNT_EMERGENCY=5
DESIRED_COUNT_POSITION=1
DESIRED_COUNT_LOGS=1

# Monitoring Configuration
ENABLE_CLOUDWATCH_MONITORING=true
LOG_RETENTION_DAYS=14

# Security Configuration
ENABLE_CONTAINER_INSIGHTS=true
ENABLE_ECR_SCANNING=true
EOF

echo "✅ Archivo $ENV_FILE actualizado con valores de CloudFormation"
echo
echo "🚀 Variables principales configuradas:"
echo "   API Gateway Events URL: $API_GATEWAY_ENDPOINT/events"
echo "   Emergency Queue: $(basename "$EMERGENCY_QUEUE_URL")"
echo "   Position Queue: $(basename "$POSITION_QUEUE_URL")"
echo "   Logs Queue: $(basename "$LOGS_QUEUE_URL")"
echo
echo "📝 Próximos pasos:"
echo "   1. **VERIFICAR EMAIL SES**: $VERIFIED_EMAIL debe estar verificado"
echo "   2. Configura credenciales Gmail fallback en AWS Secrets Manager (opcional)"
echo "   3. Construye y sube imágenes Docker a ECR"
echo "   4. Actualiza task definitions con URIs de ECR"
echo "   5. Ejecuta deployment de servicios ECS"
echo

# Mostrar comandos útiles
echo "🔧 Comandos útiles:"
echo
echo "# Verificar identidad SES:"
echo "aws ses get-identity-verification-attributes --identities $VERIFIED_EMAIL --region $REGION"
echo
echo "# Verificar template SES:"
echo "aws ses get-template --template-name $EMAIL_TEMPLATE_NAME --region $REGION"
echo
echo "# Ver métricas SES:"
echo "aws ses get-send-statistics --region $REGION"
echo
echo "# Verificar secrets Gmail (fallback):"
echo "aws secretsmanager get-secret-value --secret-id vehicle-alerts/prod/gmail-credentials --region $REGION"
echo
echo "# Listar imágenes ECR:"
echo "aws ecr describe-repositories --region $REGION --query 'repositories[?starts_with(repositoryName, \`vehicle-alerts/\`)].repositoryName'"
echo
echo "# Verificar servicios ECS:"
echo "aws ecs list-services --cluster $ECS_CLUSTER --region $REGION"
echo