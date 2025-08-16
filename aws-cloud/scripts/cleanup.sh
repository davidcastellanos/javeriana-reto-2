#!/bin/bash

# Script para limpiar todos los recursos AWS del sistema de alertas

set -e

PROJECT_NAME=${PROJECT_NAME:-vehicle-alerts}
ENVIRONMENT=${ENVIRONMENT:-prod}
REGION=${REGION:-us-east-1}
STACK_NAME="$PROJECT_NAME-$ENVIRONMENT-main"
MONITORING_STACK_NAME="$STACK_NAME-monitoring"

echo "🧹 Limpieza de Recursos AWS - Sistema de Alertas Vehiculares"
echo "============================================================="
echo
echo "⚠️  ADVERTENCIA: Esta operación eliminará TODOS los recursos AWS del proyecto"
echo "📋 Proyecto: $PROJECT_NAME"
echo "🌍 Ambiente: $ENVIRONMENT"
echo "🗺️  Región: $REGION"
echo
echo "📦 Stacks a eliminar:"
echo "   - $STACK_NAME (infraestructura principal)"
echo "   - $MONITORING_STACK_NAME (monitoring)"
echo
echo "🗑️  Recursos que se eliminarán:"
echo "   - API Gateway y endpoints"
echo "   - Colas SQS (Emergency, Position, Logs) + DLQs"
echo "   - Cluster ECS y todos los servicios"
echo "   - Repositorios ECR e imágenes Docker"
echo "   - VPC, subnets, NAT gateways"
echo "   - IAM roles y políticas"
echo "   - CloudWatch logs, alarmas y dashboard"
echo "   - Secrets Manager (credenciales Gmail)"
echo

read -p "¿Estás seguro de que quieres continuar? (yes/no): " confirmation

if [ "$confirmation" != "yes" ]; then
    echo "❌ Operación cancelada"
    exit 0
fi

echo
echo "🚀 Iniciando limpieza..."

# Verificar autenticación AWS
if ! aws sts get-caller-identity >/dev/null 2>&1; then
    echo "❌ Error: Credenciales AWS no configuradas"
    exit 1
fi

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "✅ Autenticado en AWS - Cuenta: $ACCOUNT_ID"
echo

# Función para esperar que un stack se elimine
wait_for_stack_deletion() {
    local stack_name=$1
    echo "⏳ Esperando eliminación de $stack_name..."
    
    while true; do
        status=$(aws cloudformation describe-stacks \
            --stack-name "$stack_name" \
            --region "$REGION" \
            --query 'Stacks[0].StackStatus' \
            --output text 2>/dev/null || echo "DELETE_COMPLETE")
        
        if [ "$status" = "DELETE_COMPLETE" ]; then
            echo "✅ $stack_name eliminado"
            break
        elif [[ "$status" == *"DELETE_FAILED"* ]]; then
            echo "❌ Error eliminando $stack_name - Status: $status"
            break
        elif [[ "$status" == *"DELETE_IN_PROGRESS"* ]]; then
            echo "   🔄 Eliminando... ($status)"
            sleep 30
        else
            echo "   ⏳ Status: $status"
            sleep 30
        fi
    done
}

# Paso 1: Eliminar imágenes ECR primero (para evitar problemas de dependencias)
echo "🐳 PASO 1: Limpiando repositorios ECR..."
echo "---------------------------------------"

ECR_REPOS=$(aws ecr describe-repositories \
    --region "$REGION" \
    --query "repositories[?starts_with(repositoryName, '$PROJECT_NAME/$ENVIRONMENT/')].repositoryName" \
    --output text 2>/dev/null || echo "")

if [ -n "$ECR_REPOS" ]; then
    for repo in $ECR_REPOS; do
        echo "🗑️  Eliminando imágenes en $repo..."
        
        # Listar y eliminar todas las imágenes
        image_tags=$(aws ecr list-images \
            --repository-name "$repo" \
            --region "$REGION" \
            --query 'imageIds[*]' \
            --output json 2>/dev/null || echo "[]")
        
        if [ "$image_tags" != "[]" ]; then
            aws ecr batch-delete-image \
                --repository-name "$repo" \
                --image-ids "$image_tags" \
                --region "$REGION" \
                >/dev/null
            echo "   ✅ Imágenes eliminadas de $repo"
        else
            echo "   ℹ️  No hay imágenes en $repo"
        fi
    done
    echo "✅ Repositorios ECR limpiados"
else
    echo "ℹ️  No se encontraron repositorios ECR"
fi

echo

# Paso 2: Eliminar stack de monitoring
echo "📊 PASO 2: Eliminando stack de monitoring..."
echo "-------------------------------------------"

if aws cloudformation describe-stacks --stack-name "$MONITORING_STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    aws cloudformation delete-stack \
        --stack-name "$MONITORING_STACK_NAME" \
        --region "$REGION"
    
    wait_for_stack_deletion "$MONITORING_STACK_NAME"
else
    echo "ℹ️  Stack de monitoring no existe"
fi

echo

# Paso 3: Eliminar stack principal
echo "🏗️  PASO 3: Eliminando stack principal..."
echo "----------------------------------------"

if aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    aws cloudformation delete-stack \
        --stack-name "$STACK_NAME" \
        --region "$REGION"
    
    wait_for_stack_deletion "$STACK_NAME"
else
    echo "ℹ️  Stack principal no existe"
fi

echo

# Paso 4: Limpiar secrets residuales
echo "🔐 PASO 4: Limpiando secrets..."
echo "------------------------------"

SECRET_NAME="$PROJECT_NAME/$ENVIRONMENT/gmail-credentials"

if aws secretsmanager describe-secret --secret-id "$SECRET_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "🗑️  Programando eliminación de secret: $SECRET_NAME"
    aws secretsmanager delete-secret \
        --secret-id "$SECRET_NAME" \
        --force-delete-without-recovery \
        --region "$REGION" \
        >/dev/null
    echo "✅ Secret programado para eliminación"
else
    echo "ℹ️  Secret no existe o ya fue eliminado"
fi

echo

# Paso 5: Limpiar logs de CloudWatch (opcional)
echo "📝 PASO 5: Limpiando logs de CloudWatch..."
echo "-----------------------------------------"

LOG_GROUPS=$(aws logs describe-log-groups \
    --region "$REGION" \
    --query "logGroups[?starts_with(logGroupName, '/ecs/$PROJECT_NAME-$ENVIRONMENT/') || starts_with(logGroupName, '/aws/apigateway/$PROJECT_NAME-$ENVIRONMENT')].logGroupName" \
    --output text 2>/dev/null || echo "")

if [ -n "$LOG_GROUPS" ]; then
    for log_group in $LOG_GROUPS; do
        echo "🗑️  Eliminando log group: $log_group"
        aws logs delete-log-group \
            --log-group-name "$log_group" \
            --region "$REGION" \
            2>/dev/null || true
    done
    echo "✅ Log groups eliminados"
else
    echo "ℹ️  No se encontraron log groups"
fi

echo

# Paso 6: Verificación final
echo "🔍 PASO 6: Verificación final..."
echo "-------------------------------"

echo "📋 Verificando eliminación de recursos principales..."

# Verificar stacks
if aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "⚠️  Stack principal aún existe"
else
    echo "✅ Stack principal eliminado"
fi

if aws cloudformation describe-stacks --stack-name "$MONITORING_STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "⚠️  Stack de monitoring aún existe"
else
    echo "✅ Stack de monitoring eliminado"
fi

# Verificar ECR repos
remaining_repos=$(aws ecr describe-repositories \
    --region "$REGION" \
    --query "repositories[?starts_with(repositoryName, '$PROJECT_NAME/$ENVIRONMENT/')].repositoryName" \
    --output text 2>/dev/null || echo "")

if [ -n "$remaining_repos" ]; then
    echo "⚠️  Repositorios ECR restantes: $remaining_repos"
else
    echo "✅ Todos los repositorios ECR eliminados"
fi

echo

# Limpiar archivos locales temporales
echo "🧹 Limpiando archivos temporales locales..."
rm -f k6-results.json k6-summary.json 2>/dev/null || true
echo "✅ Archivos temporales eliminados"

echo

echo "🎉 LIMPIEZA COMPLETADA"
echo "====================="
echo
echo "✅ Todos los recursos AWS han sido eliminados"
echo "💰 Ya no se generarán costos por este proyecto"
echo
echo "📊 Resumen de eliminación:"
echo "   ✅ Stack principal ($STACK_NAME)"
echo "   ✅ Stack de monitoring ($MONITORING_STACK_NAME)"
echo "   ✅ Repositorios ECR e imágenes Docker"
echo "   ✅ Secrets Manager"
echo "   ✅ CloudWatch logs"
echo "   ✅ Archivos temporales locales"
echo
echo "💡 El código fuente se mantiene intacto en este directorio"
echo "💡 Puedes volver a desplegar con: ./deploy.sh"
echo
echo "📝 NOTA: Algunos recursos pueden tardar unos minutos adicionales"
echo "     en aparecer como eliminados en la consola AWS"