FROM python:3.13-slim
WORKDIR /app
COPY app.py /app/app.py
RUN mkdir -p /data && chown 10001:10001 /data
USER 10001:10001
CMD ["python", "/app/app.py"]
