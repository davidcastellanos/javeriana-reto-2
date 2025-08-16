#!/bin/bash

# Script para configurar credenciales Gmail en AWS Secrets Manager

set -e

PROJECT_NAME=${PROJECT_NAME:-vehicle-alerts}
ENVIRONMENT=${ENVIRONMENT:-prod}
REGION=${REGION:-us-east-1}

echo "🔐 Configuración de Credenciales Gmail en AWS Secrets Manager"
echo "============================================================="
echo

# Verificar que estamos autenticados en AWS
if ! aws sts get-caller-identity >/dev/null 2>&1; then
    echo "❌ Error: No se pudo verificar credenciales AWS"
    echo "💡 Ejecuta: aws configure"
    exit 1
fi

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
echo "✅ Autenticado en AWS - Cuenta: $ACCOUNT_ID"
echo

# Solicitar credenciales Gmail
echo "📧 Configuración de Gmail:"
echo "-------------------------"
echo
echo "IMPORTANTE: Para usar Gmail necesitas:"
echo "1. Habilitar 2FA en tu cuenta Gmail"
echo "2. Generar un 'App Password' específico para esta aplicación"
echo "3. NO uses tu contraseña normal de Gmail"
echo
echo "📖 Guía para generar App Password:"
echo "   1. Ve a https://myaccount.google.com/security"
echo "   2. Busca 'App passwords' o 'Contraseñas de aplicaciones'"
echo "   3. Genera una nueva contraseña para 'Mail'"
echo "   4. Usa esa contraseña de 16 caracteres aquí"
echo

read -p "📧 Ingresa tu cuenta Gmail: " GMAIL_USER
read -s -p "🔑 Ingresa tu App Password de Gmail (16 caracteres): " GMAIL_APP_PASS
echo
echo

# Validar formato básico
if [[ ! "$GMAIL_USER" =~ ^[a-zA-Z0-9._%+-]+@gmail\.com$ ]]; then
    echo "❌ Error: El email debe ser una cuenta @gmail.com válida"
    exit 1
fi

if [ ${#GMAIL_APP_PASS} -ne 16 ]; then
    echo "❌ Error: El App Password debe tener exactamente 16 caracteres"
    echo "💡 Asegúrate de usar el App Password, no tu contraseña normal"
    exit 1
fi

echo "✅ Credenciales validadas"
echo

# Nombre del secret
SECRET_NAME="$PROJECT_NAME/$ENVIRONMENT/gmail-credentials"

echo "🔐 Creando secret en AWS Secrets Manager..."
echo "Secret: $SECRET_NAME"
echo "Región: $REGION"
echo

# JSON con las credenciales
SECRET_VALUE=$(cat <<EOF
{
  "gmail_user": "$GMAIL_USER",
  "gmail_app_password": "$GMAIL_APP_PASS"
}
EOF
)

# Verificar si el secret ya existe
if aws secretsmanager describe-secret --secret-id "$SECRET_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "🔄 Secret existente encontrado, actualizando..."
    
    aws secretsmanager update-secret \
        --secret-id "$SECRET_NAME" \
        --secret-string "$SECRET_VALUE" \
        --region "$REGION" \
        >/dev/null
    
    echo "✅ Secret actualizado"
else
    echo "➕ Creando nuevo secret..."
    
    aws secretsmanager create-secret \
        --name "$SECRET_NAME" \
        --description "Credenciales Gmail para sistema de alertas vehiculares" \
        --secret-string "$SECRET_VALUE" \
        --region "$REGION" \
        >/dev/null
    
    echo "✅ Secret creado"
fi

echo

# Verificar que se puede leer el secret
echo "🔍 Verificando secret..."

if aws secretsmanager get-secret-value --secret-id "$SECRET_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "✅ Secret verificado correctamente"
    
    # Mostrar información (sin revelar contraseña)
    STORED_USER=$(aws secretsmanager get-secret-value \
        --secret-id "$SECRET_NAME" \
        --region "$REGION" \
        --query 'SecretString' \
        --output text | jq -r '.gmail_user')
    
    echo "📧 Usuario almacenado: $STORED_USER"
    echo "🔑 App Password: **************** (oculto)"
else
    echo "❌ Error: No se pudo verificar el secret"
    exit 1
fi

echo

# Reiniciar servicios ECS para que usen las nuevas credenciales
echo "🔄 Reiniciando servicios ECS para aplicar credenciales..."

STACK_NAME="$PROJECT_NAME-$ENVIRONMENT-main"

# Obtener cluster ECS
ECS_CLUSTER=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`ClusterName`].OutputValue' \
    --output text 2>/dev/null)

if [ -n "$ECS_CLUSTER" ] && [ "$ECS_CLUSTER" != "None" ]; then
    echo "🎯 Cluster ECS encontrado: $ECS_CLUSTER"
    
    # Reiniciar solo el worker-emergency que necesita Gmail
    SERVICE_NAME="$PROJECT_NAME-$ENVIRONMENT-worker-emergency"
    
    echo "🔄 Reiniciando $SERVICE_NAME..."
    
    aws ecs update-service \
        --cluster "$ECS_CLUSTER" \
        --service "$SERVICE_NAME" \
        --force-new-deployment \
        --region "$REGION" \
        >/dev/null
    
    echo "✅ Servicio reiniciado"
else
    echo "⚠️  Cluster ECS no encontrado, saltando reinicio de servicios"
    echo "💡 Los servicios usarán las nuevas credenciales en el próximo deployment"
fi

echo

# Mostrar comandos útiles
echo "🔧 Comandos útiles:"
echo "------------------"
echo
echo "# Ver el secret (sin mostrar la contraseña):"
echo "aws secretsmanager describe-secret --secret-id $SECRET_NAME --region $REGION"
echo
echo "# Ver logs del worker de emergencias:"
echo "aws logs filter-log-events --log-group-name=/ecs/$PROJECT_NAME-$ENVIRONMENT/worker-emergency --region $REGION --start-time \$(date -d '5 minutes ago' +%s)000"
echo
echo "# Probar el sistema:"
echo "./run-k6-test.sh"
echo
echo "# Verificar si llegó el email de prueba:"
echo "# Revisa tu bandeja de entrada en $GMAIL_USER"
echo

echo "🎉 CONFIGURACIÓN COMPLETADA"
echo "==========================="
echo
echo "✅ Credenciales Gmail configuradas correctamente"
echo "📧 Usuario: $GMAIL_USER"
echo "🔐 Secret ARN: arn:aws:secretsmanager:$REGION:$ACCOUNT_ID:secret:$SECRET_NAME"
echo
echo "📤 Próximos pasos:"
echo "   1. Ejecutar prueba k6 para generar un evento de emergencia"
echo "   2. Verificar que llegue el email de alerta"
echo "   3. Revisar logs en CloudWatch si hay problemas"
echo
echo "⚠️  IMPORTANTE: Guarda tu App Password en un lugar seguro"
echo "   Si lo pierdes, tendrás que generar uno nuevo en Gmail"