import os, uuid, json
from datetime import datetime, timezone
from fastapi import FastAPI, Request, Response
import boto3

REGION = os.getenv("AWS_DEFAULT_REGION","us-east-1")
# Para AWS real, no usamos endpoint_url personalizado
SQS_ENDPOINT = os.getenv("SQS_ENDPOINT")  # None para AWS real
Q_EMERGENCY = os.getenv("SQS_EVENTS_EMERGENCY_URL")
Q_POSITION  = os.getenv("SQS_EVENTS_POSITION_URL")
Q_LOGS      = os.getenv("SQS_LOGS_URL")

api = FastAPI()

# Configurar cliente SQS para AWS real (sin endpoint_url para producción)
if SQS_ENDPOINT:
    # LocalStack o testing
    sqs = boto3.client("sqs", endpoint_url=SQS_ENDPOINT, region_name=REGION)
else:
    # AWS real
    sqs = boto3.client("sqs", region_name=REGION)

def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")

def send_sqs(url, obj):
    sqs.send_message(QueueUrl=url, MessageBody=json.dumps(obj, ensure_ascii=False))

@api.post("/events")
async def events(req: Request):
    payload = await req.json()
    corr = str(uuid.uuid4())
    t_ingest = now_iso()
    enriched = {**payload, "correlationId": corr, "ingestionTimestamp": t_ingest}

    # ruteo por tipo
    if payload.get("type") == "Emergency":
        send_sqs(Q_EMERGENCY, enriched)
        log_evt = "ReceptionEmergency"
    else:
        send_sqs(Q_POSITION, enriched)
        log_evt = "ReceptionPosition"

    # trazabilidad: log a la cola de logs
    send_sqs(Q_LOGS, {
        "level":"info","event":log_evt,
        "correlationId": corr,
        "ingestionTimestamp": t_ingest,
        "vehicle_plate": payload.get("vehicle_plate")
    })

    # opcional: también imprimir a stdout
    print(json.dumps({"level":"info","event":log_evt,
                      "correlationId": corr, "ingestionTimestamp": t_ingest}))
    return Response(status_code=202)

@api.get("/health")
async def health():
    return {"status": "healthy", "service": "ingestion"}