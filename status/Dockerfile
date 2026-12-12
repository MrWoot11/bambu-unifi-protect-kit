FROM python:3.12-alpine
RUN pip install --no-cache-dir paho-mqtt==2.*
COPY bambu_status.py /app/bambu_status.py
CMD ["python", "-u", "/app/bambu_status.py"]
