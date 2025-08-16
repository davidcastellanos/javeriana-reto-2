import os, json
from datetime import datetime, timezone
import boto3

REGION = os.getenv("AWS_DEFAULT_REGION","us-east-1")
# Para AWS real, no usamos endpoint_url personalizado
SQS_ENDPOINT = os.getenv("SQS_ENDPOINT")  # None para AWS real
Q_LOGS = os.getenv("SQS_LOGS_URL")

# Log group para CloudWatch (solo en AWS real)
LOG_GROUP_NAME = os.getenv("LOG_GROUP_NAME")

# Configurar clientes para AWS real
if SQS_ENDPOINT:
    # LocalStack o testing
    sqs = boto3.client("sqs", endpoint_url=SQS_ENDPOINT, region_name=REGION)
    cloudwatch_logs = None
else:
    # AWS real
    sqs = boto3.client("sqs", region_name=REGION)
    cloudwatch_logs = boto3.client("logs", region_name=REGION)

LOG_PATH = "/logs/observability.log"

def append_log(line):
    """Escribir a archivo local y opcionalmente a CloudWatch"""
    # Siempre escribir a archivo local para compatibilidad
    with open(LOG_PATH, "a", encoding="utf-8") as f:
        f.write(line + "\n")
    
    # En AWS real, también enviar a CloudWatch Logs
    if cloudwatch_logs and LOG_GROUP_NAME:
        try:
            log_stream_name = f"aggregator-{datetime.now().strftime('%Y-%m-%d')}"
            
            # Crear log stream si no existe
            try:
                cloudwatch_logs.create_log_stream(
                    logGroupName=LOG_GROUP_NAME,
                    logStreamName=log_stream_name
                )
            except cloudwatch_logs.exceptions.ResourceAlreadyExistsException:
                pass
            
            # Enviar log event
            cloudwatch_logs.put_log_events(
                logGroupName=LOG_GROUP_NAME,
                logStreamName=log_stream_name,
                logEvents=[
                    {
                        'timestamp': int(datetime.now(timezone.utc).timestamp() * 1000),
                        'message': line
                    }
                ]
            )
        except Exception as e:
            print(f"Error enviando a CloudWatch: {e}")

while True:
    resp = sqs.receive_message(
        QueueUrl=Q_LOGS,
        MaxNumberOfMessages=10,
        WaitTimeSeconds=20,
        VisibilityTimeout=60
    )
    for m in resp.get("Messages", []):
        rh = m["ReceiptHandle"]
        try:
            body = json.loads(m["Body"])
            append_log(json.dumps(body, ensure_ascii=False))
            print(json.dumps({"level":"info","event":"LogPersisted"}))
            sqs.delete_message(QueueUrl=Q_LOGS, ReceiptHandle=rh)
        except Exception as e:
            print(json.dumps({"level":"error","event":"LogPersistError","error":str(e)}))