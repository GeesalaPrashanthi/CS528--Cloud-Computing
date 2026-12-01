FROM python:3.12-slim

WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY server.py .

ENV PYTHONUNBUFFERED=1
ENV PORT=8080
ENV BUCKET=cs528-hw2-pgeesala

EXPOSE 8080

CMD ["python", "-u", "server.py"]
