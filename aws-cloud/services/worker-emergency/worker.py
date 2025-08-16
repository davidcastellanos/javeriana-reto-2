import os, json, time
from datetime import datetime, timezone
import boto3
import random

REGION = os.getenv("AWS_DEFAULT_REGION","us-east-1")
PROJECT_NAME = os.getenv("PROJECT_NAME", "vehicle-alerts")
ENVIRONMENT = os.getenv("ENVIRONMENT", "prod")

# SQS Configuration
SQS_ENDPOINT = os.getenv("SQS_ENDPOINT")  # None para AWS real
Q_EMERGENCY = os.getenv("SQS_EVENTS_EMERGENCY_URL")
Q_LOGS = os.getenv("SQS_LOGS_URL")

# Email Configuration
VERIFIED_EMAIL = os.getenv("VERIFIED_EMAIL")  # Email verificado en SES
EMAIL_TEMPLATE_NAME = os.getenv("EMAIL_TEMPLATE_NAME")  # Template SES
SES_CONFIG_SET = os.getenv("SES_CONFIG_SET")  # Configuration Set SES

# Fallback Gmail (para LocalStack)
GMAIL_USER = os.getenv("GMAIL_USER", "")
GMAIL_APP_PASS = os.getenv("GMAIL_APP_PASS", "")

# AWS Clients
if SQS_ENDPOINT:
    # LocalStack
    sqs = boto3.client("sqs", endpoint_url=SQS_ENDPOINT, region_name=REGION)
else:
    # AWS real
    sqs = boto3.client("sqs", region_name=REGION)
    ses = boto3.client("ses", region_name=REGION)
    secrets_client = boto3.client("secretsmanager", region_name=REGION)

# Control de rate limiting
last_email_time = 0
email_count = 0

def send_emergency_email_ses(vehicle_data, correlation_id, ingestion_timestamp):
    """Envío de email usando AWS SES con template"""
    try:
        # Preparar datos del template
        template_data = {
            "vehicle_plate": vehicle_data.get("vehicle_plate", "N/A"),
            "correlation_id": correlation_id,
            "latitude": str(vehicle_data.get("coordinates", {}).get("latitude", "N/A")),
            "longitude": str(vehicle_data.get("coordinates", {}).get("longitude", "N/A")),
            "status": vehicle_data.get("status", "Emergency"),
            "timestamp": ingestion_timestamp,
            "latency_ms": "Calculando..."
        }
        
        # Enviar email usando template SES
        response = ses.send_templated_email(
            Source=VERIFIED_EMAIL,
            Destination={'ToAddresses': [VERIFIED_EMAIL]},
            Template=EMAIL_TEMPLATE_NAME,
            TemplateData=json.dumps(template_data),
            ConfigurationSetName=SES_CONFIG_SET,
            Tags=[
                {'Name': 'Purpose', 'Value': 'EmergencyAlert'},
                {'Name': 'Vehicle', 'Value': template_data['vehicle_plate']},
                {'Name': 'CorrelationId', 'Value': correlation_id}
            ]
        )
        
        print(json.dumps({
            "level": "info",
            "event": "SESEmailSent",
            "messageId": response['MessageId'],
            "vehicle_plate": template_data['vehicle_plate'],
            "correlationId": correlation_id
        }))
        
        return True, response['MessageId']
        
    except Exception as e:
        print(json.dumps({
            "level": "error",
            "event": "SESEmailFailed",
            "error": str(e),
            "vehicle_plate": vehicle_data.get("vehicle_plate", "N/A"),
            "correlationId": correlation_id
        }))
        return False, str(e)

def get_gmail_credentials():
    """Obtener credenciales Gmail desde Secrets Manager (fallback para LocalStack)"""
    global GMAIL_USER, GMAIL_APP_PASS
    
    if SQS_ENDPOINT:
        # LocalStack - usar variables de entorno
        return GMAIL_USER, GMAIL_APP_PASS
    
    # En AWS real ya no necesitamos esto, pero mantenemos para compatibility
    try:
        secret_name = f"{PROJECT_NAME}/{ENVIRONMENT}/gmail-credentials"
        response = secrets_client.get_secret_value(SecretId=secret_name)
        secret_data = json.loads(response['SecretString'])
        return secret_data['gmail_user'], secret_data['gmail_app_password']
    except Exception as e:
        print(f"Error obteniendo credenciales Gmail: {e}")
        return GMAIL_USER, GMAIL_APP_PASS

def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")

def send_email_gmail_fallback(subject, body, to_addr):
    """Envío de email usando Gmail SMTP como fallback para LocalStack"""
    import smtplib
    from email.mime.text import MIMEText
    
    global last_email_time, email_count
    current_time = time.time()
    
    # Rate limiting para Gmail
    time_since_last = current_time - last_email_time
    if time_since_last < 10:
        wait_time = 10 - time_since_last + random.uniform(1, 3)
        time.sleep(wait_time)
    
    email_count += 1
    
    for attempt in range(3):
        try:
            gmail_user, gmail_app_pass = get_gmail_credentials()
            
            with smtplib.SMTP("smtp.gmail.com", 587, timeout=20) as server:
                server.starttls()
                server.login(gmail_user, gmail_app_pass)
                
                msg = MIMEText(body)
                msg["Subject"] = subject
                msg["From"] = gmail_user
                msg["To"] = to_addr
                
                result = server.sendmail(gmail_user, [to_addr], msg.as_string())
                last_email_time = time.time()
                
                print(json.dumps({
                    "level": "info", 
                    "event": "GmailEmailSent",
                    "attempt": attempt + 1,
                    "email_count_session": email_count
                }))
                
                return True, "Gmail SMTP"
                
        except Exception as e:
            if attempt < 2:
                wait_time = (2 ** attempt) + random.uniform(1, 3)
                time.sleep(wait_time)
    
    return False, "Gmail SMTP failed after 3 attempts"

def send_emergency_alert(vehicle_data, correlation_id, ingestion_timestamp):
    """Función unificada para envío de alertas - SES o Gmail según ambiente"""
    global email_count
    
    if SQS_ENDPOINT:
        # LocalStack - usar Gmail SMTP
        vehicle_plate = vehicle_data.get("vehicle_plate", "N/A")
        subject = f"🚨 ALERTA: {vehicle_plate}"
        body = f"""EMERGENCIA VEHICULAR

Vehículo: {vehicle_plate}
ID: {correlation_id}
Coordenadas: {vehicle_data.get('coordinates', {}).get('latitude', 'N/A')}, {vehicle_data.get('coordinates', {}).get('longitude', 'N/A')}
Estado: {vehicle_data.get('status', 'N/A')}
Recibido: {ingestion_timestamp}

Sistema Alerta Vehicular"""
        
        return send_email_gmail_fallback(subject, body, GMAIL_USER)
    else:
        # AWS real - usar SES
        return send_emergency_email_ses(vehicle_data, correlation_id, ingestion_timestamp)

def send_log(obj):
    try:
        sqs.send_message(QueueUrl=Q_LOGS, MessageBody=json.dumps(obj, ensure_ascii=False))
    except Exception as e:
        print(json.dumps({"level": "error", "event": "LoggingError", "error": str(e)}))

print(json.dumps({
    "level": "info", 
    "event": "WorkerStarted",
    "version": "AWS SES + Gmail fallback",
    "emailMethod": "SES" if not SQS_ENDPOINT else "Gmail",
    "verifiedEmail": VERIFIED_EMAIL if not SQS_ENDPOINT else GMAIL_USER,
    "configSet": SES_CONFIG_SET if not SQS_ENDPOINT else "N/A",
    "emailTemplate": EMAIL_TEMPLATE_NAME if not SQS_ENDPOINT else "N/A"
}))

while True:
    try:
        resp = sqs.receive_message(
            QueueUrl=Q_EMERGENCY,
            MaxNumberOfMessages=1,  # Procesar de uno en uno para mejor control
            WaitTimeSeconds=20,
            VisibilityTimeout=120
        )
        
        for m in resp.get("Messages", []):
            rh = m["ReceiptHandle"]
            try:
                body = json.loads(m["Body"])
                t_ingest = body.get("ingestionTimestamp")
                corr = body.get("correlationId")
                vehicle_plate = body.get("vehicle_plate", "N/A")
                
                print(json.dumps({
                    "level": "info", 
                    "event": "ProcessingEmergency",
                    "correlationId": corr,
                    "vehicle_plate": vehicle_plate,
                    "emailMethod": "SES" if not SQS_ENDPOINT else "Gmail"
                }))
                
                # Envío usando método unificado (SES en AWS, Gmail en LocalStack)
                success, result = send_emergency_alert(body, corr, t_ingest)
                
                t_email = now_iso()
                
                # Calcular latencia
                latency_ms = None
                try:
                    latency_ms = int((datetime.fromisoformat(t_email) - datetime.fromisoformat(t_ingest)).total_seconds()*1000)
                except:
                    pass
                
                # Log resultado
                if success:
                    log_obj = {
                        "level": "info", 
                        "event": "EmergencyEmailSent",
                        "correlationId": corr, 
                        "vehicle_plate": vehicle_plate,
                        "ingestionTimestamp": t_ingest, 
                        "emailSentTimestamp": t_email,
                        "endToEndLatencyMs": latency_ms,
                        "success": True,
                        "email_count_session": email_count
                    }
                else:
                    log_obj = {
                        "level": "error",
                        "event": "EmergencyEmailFailed", 
                        "correlationId": corr,
                        "vehicle_plate": vehicle_plate,
                        "ingestionTimestamp": t_ingest,
                        "failureTimestamp": t_email,
                        "endToEndLatencyMs": latency_ms,
                        "error": result,
                        "success": False,
                        "email_count_session": email_count
                    }
                
                send_log(log_obj)
                print(json.dumps(log_obj))
                
                sqs.delete_message(QueueUrl=Q_EMERGENCY, ReceiptHandle=rh)
                
            except Exception as e:
                error_msg = f"Error procesando mensaje: {str(e)}"
                send_log({"level":"error","event":"EmergencyProcessingError","error":error_msg})
                print(json.dumps({"level":"error","event":"EmergencyProcessingError","error":error_msg}))
                
    except KeyboardInterrupt:
        print(json.dumps({"level": "info", "event": "WorkerShutdown"}))
        break
        
    except Exception as e:
        print(json.dumps({"level": "error", "event": "WorkerLoopError", "error": str(e)}))
        time.sleep(5)

print(json.dumps({
    "level": "info", 
    "event": "WorkerTerminated",
    "total_emails_sent": email_count
}))