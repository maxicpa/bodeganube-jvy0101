FROM python:3.12-slim
WORKDIR /app
RUN pip install --no-cache-dir boto3==1.35.99
COPY flujo.py local.py ./
USER 65532:65532
EXPOSE 8080
CMD ["python", "-u", "local.py"]
