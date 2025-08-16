#!/bin/bash

# Script para ejecutar pruebas k6 contra API Gateway de AWS
# Extrae automáticamente la URL del API Gateway desde CloudFormation

set -e

STACK_NAME=${1:-vehicle-alerts-prod-main}
REGION=${2:-us-east-1}
K6_SCRIPT=${3:-k6/k6-script.js}

echo "🚀 Ejecutando pruebas k6 contra AWS API Gateway"
echo "📋 Stack: $STACK_NAME"
echo "🌍 Región: $REGION"
echo "📝 Script k6: $K6_SCRIPT"
echo

# Verificar que k6 está instalado
if ! command -v k6 &> /dev/null; then
    echo "❌ Error: k6 no está instalado"
    echo "💡 Instalación:"
    echo "   sudo gpg -k"
    echo "   sudo gpg --no-default-keyring --keyring /usr/share/keyrings/k6-archive-keyring.gpg --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69"
    echo "   echo 'deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main' | sudo tee /etc/apt/sources.list.d/k6.list"
    echo "   sudo apt update"
    echo "   sudo apt install k6"
    exit 1
fi

echo "✅ k6 instalado: $(k6 version)"

# Verificar que el stack existe
if ! aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" >/dev/null 2>&1; then
    echo "❌ Error: Stack $STACK_NAME no encontrado en región $REGION"
    echo "💡 Asegúrate de hacer el deployment primero:"
    echo "   ./deploy.sh"
    exit 1
fi

echo "✅ Stack encontrado, extrayendo API Gateway endpoint..."

# Extraer API Gateway endpoint
API_GATEWAY_ENDPOINT=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query 'Stacks[0].Outputs[?OutputKey==`APIGatewayEndpoint`].OutputValue' \
    --output text)

if [ -z "$API_GATEWAY_ENDPOINT" ] || [ "$API_GATEWAY_ENDPOINT" = "None" ]; then
    echo "❌ Error: No se pudo obtener API Gateway endpoint del stack"
    exit 1
fi

EVENTS_ENDPOINT="$API_GATEWAY_ENDPOINT/events"

echo "🎯 API Gateway endpoint: $API_GATEWAY_ENDPOINT"
echo "📍 Events endpoint: $EVENTS_ENDPOINT"
echo

# Verificar que el endpoint está disponible
echo "🔍 Verificando disponibilidad del endpoint..."
HEALTH_URL="$API_GATEWAY_ENDPOINT/health"

if curl -s -f "$HEALTH_URL" >/dev/null; then
    echo "✅ Endpoint disponible"
else
    echo "⚠️  Endpoint no responde, continuando con la prueba..."
fi

echo

# Ejecutar k6
echo "🏃‍♂️ Iniciando prueba de carga k6..."
echo "📊 Configuración:"
echo "   - 1000 peticiones en 30 segundos"
echo "   - 10 usuarios virtuales concurrentes"
echo "   - 999 eventos Position + 1 evento Emergency"
echo

# Variables de entorno para k6
export API_GATEWAY_EVENTS_URL="$EVENTS_ENDPOINT"
export AWS_API_GATEWAY_ENDPOINT="$API_GATEWAY_ENDPOINT"

echo "🔧 Variables de entorno configuradas:"
echo "   API_GATEWAY_EVENTS_URL=$API_GATEWAY_EVENTS_URL"
echo "   AWS_API_GATEWAY_ENDPOINT=$AWS_API_GATEWAY_ENDPOINT"
echo

# Ejecutar k6 con output mejorado
k6 run \
    --out json=k6-results.json \
    --summary-export=k6-summary.json \
    "$K6_SCRIPT"

echo
echo "📊 Resultados de la prueba:"
echo

# Mostrar resumen básico
if [ -f k6-summary.json ]; then
    echo "📈 Métricas principales:"
    jq -r '
    "   ✅ Peticiones exitosas: \(.metrics.http_req_failed.values.fails // 0)/\(.metrics.http_reqs.values.count // 0) (\(.metrics.http_req_failed.values.rate * 100 // 0)% error rate)",
    "   ⏱️  Latencia promedio: \(.metrics.http_req_duration.values.avg // 0)ms",
    "   📡 Throughput: \(.metrics.http_reqs.values.rate // 0) req/s",
    "   🏁 Duración total: \(.metrics.iteration_duration.values.avg // 0)ms por iteración"
    ' k6-summary.json
fi

echo
echo "📝 Archivos generados:"
echo "   - k6-results.json: Datos detallados de la prueba"
echo "   - k6-summary.json: Resumen de métricas"
echo

# Verificar si la prueba fue exitosa
if [ -f k6-summary.json ]; then
    ERROR_RATE=$(jq -r '.metrics.http_req_failed.values.rate // 1' k6-summary.json)
    if (( $(echo "$ERROR_RATE < 0.01" | bc -l) )); then
        echo "🎉 ¡Prueba exitosa! Error rate < 1%"
        echo
        echo "📧 Próximos pasos:"
        echo "   1. Verificar logs de emergencia en CloudWatch"
        echo "   2. Revisar si el email de emergencia fue enviado"
        echo "   3. Verificar logs en CloudWatch Logs"
        echo
        echo "🔍 Comandos para verificar:"
        echo "   # Logs de ECS:"
        echo "   aws logs filter-log-events --log-group-name=/ecs/vehicle-alerts-prod/worker-emergency --region $REGION"
        echo
        echo "   # Logs de API Gateway:"
        echo "   aws logs filter-log-events --log-group-name=/aws/apigateway/vehicle-alerts-prod --region $REGION"
    else
        echo "⚠️  Prueba completada con errores. Error rate: $(echo "$ERROR_RATE * 100" | bc)%"
        echo "💡 Revisa los logs de CloudWatch para más detalles"
    fi
fi

echo
echo "✅ Prueba k6 completada"