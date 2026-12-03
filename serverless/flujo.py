import base64
import hashlib
import hmac
import http.client
import json
import os
from urllib.parse import unquote, urlsplit

import boto3


RUTAS = {
    "auth": ("AUTH_URL", "http://auth-service:8081"),
    "comercios": ("AUTH_URL", "http://auth-service:8081"),
    "usuarios": ("AUTH_URL", "http://auth-service:8081"),
    "productos": ("INVENTARIO_URL", "http://inventario-service:8082"),
    "ordenes": ("ORDENES_URL", "http://ordenes-service:8083"),
    "avisos": ("ORDENES_URL", "http://ordenes-service:8083"),
    "despachos": ("PICKING_URL", "http://picking-service:8084"),
}
VENTAS = "/api/webhooks/ventas"
INTERNA = "/internal/ordenes/avisos"
MAX_BODY = 64 * 1024


def respuesta(status, datos):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json; charset=utf-8"},
        "body": json.dumps(datos, ensure_ascii=False),
    }


def cliente_sqs():
    return boto3.client("sqs", endpoint_url=os.getenv("SQS_ENDPOINT_URL"))


def cola(sqs):
    return os.getenv("QUEUE_URL") or sqs.get_queue_url(QueueName="ventas.fifo")["QueueUrl"]


def evento_http(event):
    body = event.get("body") or ""
    if event.get("isBase64Encoded"):
        body = base64.b64decode(body)
    else:
        body = body.encode("utf-8")
    return (
        event["requestContext"]["http"]["method"],
        event["rawPath"],
        event.get("rawQueryString", ""),
        {key.lower(): val for key, val in (event.get("headers") or {}).items()},
        body,
    )


def venta_valida(venta):
    def texto(valor, maximo):
        return isinstance(valor, str) and bool(valor.strip()) and len(valor) <= maximo

    def positivo(valor, maximo):
        return type(valor) is int and 0 < valor <= maximo

    if not isinstance(venta, dict):
        return False
    items = venta.get("items")
    return (
        texto(venta.get("externalId"), 100)
        and positivo(venta.get("comercioId"), 2**63 - 1)
        and texto(venta.get("cliente"), 150)
        and isinstance(items, list)
        and bool(items)
        and all(
            isinstance(item, dict)
            and texto(item.get("sku"), 255)
            and positivo(item.get("cantidad"), 2**31 - 1)
            for item in items
        )
        and sum(item["cantidad"] for item in items) <= 2**31 - 1
    )


def producir(event, _context):
    _, _, _, headers, body = evento_http(event)
    token = os.environ["WEBHOOK_TOKEN"]
    recibido = headers.get("x-webhook-token", "")
    if not token or not hmac.compare_digest(token.encode(), recibido.encode()):
        return respuesta(401, {"error": "Token de webhook inválido"})
    if len(body) > MAX_BODY:
        return respuesta(413, {"error": "El cuerpo excede 64 KiB"})
    try:
        venta = json.loads(body)
    except (UnicodeError, ValueError):
        return respuesta(400, {"error": "JSON inválido"})
    if not venta_valida(venta):
        return respuesta(400, {"error": "Venta inválida"})
    try:
        external_id = venta["externalId"]
        grupo = hashlib.sha256(external_id.encode("utf-8")).hexdigest()
        sqs = cliente_sqs()
        mensaje = sqs.send_message(
            QueueUrl=cola(sqs),
            MessageBody=json.dumps(venta, separators=(",", ":")),
            MessageGroupId=grupo,
            MessageDeduplicationId=grupo,
        )
    except Exception as error:
        print(json.dumps({"paso": "publicacion_fallida", "tipo": type(error).__name__}), flush=True)
        return respuesta(503, {"error": "Cola no disponible"})
    print(json.dumps({"paso": "encolado", "externalId": external_id, "messageId": mensaje["MessageId"]}), flush=True)
    return respuesta(202, {"estado": "ENCOLADO", "externalId": external_id, "messageId": mensaje["MessageId"]})


def transferir(url, method, path, query="", headers=None, body=b""):
    destino = urlsplit(url)
    conexion = http.client.HTTPSConnection if destino.scheme == "https" else http.client.HTTPConnection
    cliente = conexion(destino.hostname, destino.port, timeout=8)
    try:
        cliente.request(method, path + ("?" + query if query else ""), body or None, headers or {})
        result = cliente.getresponse()
        return {
            "statusCode": result.status,
            "headers": {key: val for key, val in result.getheaders()
                        if key.lower() in ("content-type", "location", "www-authenticate")},
            "body": result.read().decode("utf-8", errors="replace"),
        }
    finally:
        cliente.close()


def consumir(event, _context):
    fallos = []
    for indice, record in enumerate(event["Records"]):
        try:
            cuerpo = record["body"].encode("utf-8")
            venta = json.loads(cuerpo)
            result = transferir(os.environ["CALLBACK_ORIGIN"], "POST", INTERNA, headers={
                "content-type": "application/json",
                "x-internal-key": os.environ["INTERNAL_KEY"],
            }, body=cuerpo)
            if result["statusCode"] != 204:
                raise RuntimeError(f"Órdenes respondió HTTP {result['statusCode']}")
            print(json.dumps({"paso": "consumido", "externalId": venta["externalId"],
                              "messageId": record["messageId"], "http": 204}), flush=True)
        except Exception as error:
            print(json.dumps({"paso": "reintento", "messageId": record["messageId"],
                              "tipo": type(error).__name__, "detalle": str(error)}), flush=True)
            # En FIFO se devuelven también los mensajes que quedaron sin procesar.
            fallos = [{"itemIdentifier": pendiente["messageId"]} for pendiente in event["Records"][indice:]]
            break
    return {"batchItemFailures": fallos}


def proxy(event, _context):
    method, path, query, headers, body = evento_http(event)
    if len(body) > MAX_BODY:
        return respuesta(413, {"error": "El cuerpo excede 64 KiB"})
    partes = path.split("/")
    decodificado = unquote(path)
    if (len(partes) < 3 or partes[1] != "api" or partes[2] not in RUTAS
            or decodificado != path or any(p in (".", "..") for p in partes)
            or any(c in path for c in ("\\", ";", "?", "#"))):
        return respuesta(404, {"error": "Ruta no publicada"})
    publico = method == "POST" and path == "/api/auth/login"
    if not publico and not headers.get("authorization", "").startswith("Bearer "):
        return respuesta(401, {"error": "Se requiere un token Bearer"})
    enviados = {key: headers[key] for key in ("authorization", "content-type") if key in headers}
    try:
        if os.getenv("GATEWAY_ORIGIN"):
            return transferir(os.environ["GATEWAY_ORIGIN"], method, path, query, enviados, body)
        variable, defecto = RUTAS[partes[2]]
        return transferir(os.getenv(variable, defecto), method, path, query, enviados, body)
    except (OSError, http.client.HTTPException):
        return respuesta(502, {"error": "Microservicio no disponible"})
