import os, json
from datetime import datetime, timezone
import boto3

REGION = os.getenv("AWS_DEFAULT_REGION","us-east-1")
# Para AWS real, no usamos endpoint_url personalizado
SQS_ENDPOINT = os.getenv("SQS_ENDPOINT")  # None para AWS real
Q_POSITION = os.getenv("SQS_EVENTS_POSITION_URL")
Q_LOGS = os.getenv("SQS_LOGS_URL")

# Configurar cliente SQS para AWS real
if SQS_ENDPOINT:
    # LocalStack o testing
    sqs = boto3.client("sqs", endpoint_url=SQS_ENDPOINT, region_name=REGION)
else:
    # AWS real
    sqs = boto3.client("sqs", region_name=REGION)

def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")

def send_log(obj):
    sqs.send_message(QueueUrl=Q_LOGS, MessageBody=json.dumps(obj, ensure_ascii=False))

while True:
    resp = sqs.receive_message(
        QueueUrl=Q_POSITION,
        MaxNumberOfMessages=10,
        WaitTimeSeconds=20,
        VisibilityTimeout=60
    )
    for m in resp.get("Messages", []):
        rh = m["ReceiptHandle"]
        try:
            body = json.loads(m["Body"])
            log_obj = {
                "level":"info","event":"PositionProcessed",
                "correlationId": body.get("correlationId"),
                "vehicle_plate": body.get("vehicle_plate"),
                "ingestionTimestamp": body.get("ingestionTimestamp"),
                "processedTimestamp": now_iso()
            }
            send_log(log_obj)
            print(json.dumps(log_obj))
            sqs.delete_message(QueueUrl=Q_POSITION, ReceiptHandle=rh)
        except Exception as e:
            send_log({"level":"error","event":"PositionProcessingError","error":str(e)})
            print(json.dumps({"level":"error","event":"PositionProcessingError","error":str(e)}))