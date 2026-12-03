import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

from botocore.exceptions import BotoCoreError, ClientError

from flujo import INTERNA, MAX_BODY, VENTAS, cliente_sqs, cola, consumir, producir, proxy, respuesta, transferir


class Gateway(BaseHTTPRequestHandler):
    def handle_request(self):
        url = urlsplit(self.path)
        try:
            length = int(self.headers.get("Content-Length", 0))
        except ValueError:
            length = -1
        if length < 0 or length > MAX_BODY:
            self.close_connection = True
            return self.send_result(respuesta(413, {"error": "Longitud de cuerpo inválida"}))
        body = self.rfile.read(length)
        headers = {k.lower(): v for k, v in self.headers.items()}
        event = {
            "rawPath": url.path, "rawQueryString": url.query, "headers": headers,
            "body": body.decode("utf-8", errors="replace"),
            "requestContext": {"http": {"method": self.command}},
        }
        if self.command == "GET" and url.path == "/health":
            result = respuesta(200, {"estado": "OK"})
        elif self.command == "POST" and url.path == VENTAS and os.getenv("SQS_ENDPOINT_URL"):
            result = producir(event, None)
        elif self.command == "POST" and url.path == INTERNA and os.getenv("PRIVATE_CALLBACK") == "true":
            try:
                result = transferir(os.getenv("ORDENES_URL", "http://ordenes-service:8083"),
                                   "POST", INTERNA, headers={"content-type": "application/json",
                                   "x-internal-key": headers.get("x-internal-key", "")}, body=body)
            except OSError:
                result = respuesta(502, {"error": "Órdenes no disponible"})
        else:
            result = proxy(event, None)
        self.send_result(result)

    def send_result(self, result):
        data = result["body"].encode("utf-8")
        self.send_response(result["statusCode"])
        for key, value in result["headers"].items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = handle_request


def worker():
    sqs = cliente_sqs()
    while True:
        try:
            url = cola(sqs)
            messages = sqs.receive_message(QueueUrl=url, MaxNumberOfMessages=1, WaitTimeSeconds=10)
            for message in messages.get("Messages", []):
                event = {"Records": [{"messageId": message["MessageId"], "body": message["Body"]}]}
                if not consumir(event, None)["batchItemFailures"]:
                    sqs.delete_message(QueueUrl=url, ReceiptHandle=message["ReceiptHandle"])
        except (BotoCoreError, ClientError) as error:
            print(f"Esperando cola: {type(error).__name__}", flush=True)
            time.sleep(2)


if __name__ == "__main__":
    if sys.argv[1:] == ["worker"]:
        worker()
    else:
        ThreadingHTTPServer(("0.0.0.0", 8080), Gateway).serve_forever()
