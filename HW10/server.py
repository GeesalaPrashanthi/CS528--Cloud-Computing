"""HW5's storage and SQL behavior with HW8 health checks and HW10 Pub/Sub."""
import csv
import json
import os
import sys
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

import pymysql
from google.api_core.exceptions import NotFound
from google.cloud import logging, pubsub_v1, secretmanager, storage

BANNED = {"north korea", "iran", "cuba", "myanmar", "iraq", "libya", "sudan", "zimbabwe", "syria"}
REQUEST_FIELDS = ("country", "client_ip", "gender", "age", "income", "is_banned",
                  "time_of_day", "requested_file")
FIELD_LENGTHS = {"country": 100, "gender": 30, "age": 20, "income": 100,
                 "time_of_day": 50, "requested_file": 1024}
ALLOWED_METHODS = {"GET", "POST"}
SERVER_ZONE = os.environ["ZONE"]
BUCKET = os.environ["BUCKET"]
TOPIC = os.environ["TOPIC"]
PROJECT = os.environ["PROJECT_ID"]


def db_config():
    secret = secretmanager.SecretManagerServiceClient().access_secret_version(
        name=f'{os.environ["DB_SECRET"]}/versions/latest'
    )
    return dict(host="127.0.0.1", port=3306, user=os.environ["DB_USER"],
                database=os.environ["DB_NAME"], password=secret.payload.data.decode(),
                charset="utf8mb4", connect_timeout=5, read_timeout=10, write_timeout=10)


def initialize_schema(config):
    schema = Path(__file__).with_name("schema.sql").read_text()
    with closing(pymysql.connect(**config, autocommit=True)) as conn, conn.cursor() as cur:
        cur.execute("SELECT GET_LOCK('cs528_hw10.initialize', 30)")
        if cur.fetchone()[0] != 1:
            raise RuntimeError("Timed out waiting for the schema lock")
        try:
            for statement in schema.split(";"):
                if statement.strip():
                    cur.execute(statement)
        finally:
            cur.execute("SELECT RELEASE_LOCK('cs528_hw10.initialize')")


def write_request(config, metadata, status):
    values = tuple(metadata[field] for field in REQUEST_FIELDS)
    with closing(pymysql.connect(**config)) as conn, conn.cursor() as cur:
        cur.execute("""INSERT INTO requests
            (request_time,country,client_ip,gender,age,income,is_banned,time_of_day,requested_file,http_status)
            VALUES (UTC_TIMESTAMP(6),%s,%s,%s,%s,%s,%s,%s,%s,%s)""", (*values, status))
        if status != 200:
            cur.execute("""INSERT INTO request_errors (request_time,requested_file,error_code)
                SELECT request_time,requested_file,http_status FROM requests WHERE request_id=%s""",
                        (cur.lastrowid,))
        conn.commit()


def dump_tables(config):
    with closing(pymysql.connect(**config)) as conn, conn.cursor() as cur:
        for table, key in (("requests", "request_id"), ("request_errors", "error_id")):
            cur.execute(f"SELECT * FROM {table} ORDER BY {key}")
            print(f"\n{table}")
            writer = csv.writer(sys.stdout)
            writer.writerow(column[0] for column in cur.description)
            writer.writerows(cur)


class RequestHandler(BaseHTTPRequestHandler):
    def metadata(self, path):
        country = self.header("Country")
        data = dict(country=country, client_ip=self.client_address[0], gender=self.header("Gender"),
                    age=self.header("Age"), income=self.header("Income"),
                    is_banned=bool(country and country.casefold() in BANNED),
                    time_of_day=self.header("Time-Of-Day", "X-Time", "Time"),
                    requested_file=path)
        return data

    def header(self, name, *aliases):
        for key in (f"X-{name}", name, *aliases):
            if key in self.headers:
                return self.headers[key].strip()
        return None

    def response(self, status, content):
        self.send_response(status)
        self.send_header("X-Server-Zone", SERVER_ZONE)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(content)

    def post_file(self, path):
        length = int(self.headers.get("Content-Length", "0"))
        if not 0 <= length <= 16384:
            raise ValueError("Invalid POST length")
        payload = self.rfile.read(length).decode()
        if not payload.strip():
            return path if path.strip("/") else None
        try:
            data = json.loads(payload)
        except json.JSONDecodeError:
            return payload.strip()
        if isinstance(data, dict):
            return data.get("file") or data.get("filename")
        return data

    def result(self, metadata):
        filename = metadata["requested_file"]
        if self.command == "POST":
            try:
                filename = self.post_file(filename)
            except (ValueError, UnicodeError):
                filename = None
            if isinstance(filename, str) and filename.strip():
                metadata["requested_file"] = filename.strip()
        if self.command not in ALLOWED_METHODS:
            return 501, b"501 Not Implemented", "ERROR"
        if metadata["is_banned"]:
            return 400, b"400 Forbidden country", "CRITICAL"
        if not isinstance(filename, str) or not filename.strip("/ "):
            return 400, b"400 Missing filename", "WARNING"
        object_name = filename.strip("/ ").removeprefix(f"{BUCKET}/")
        if not object_name.startswith("pages/"):
            object_name = "pages/" + object_name
        try:
            return 200, self.server.bucket.blob(object_name).download_as_bytes(timeout=5), None
        except NotFound:
            return 404, b"404 Not Found", "WARNING"

    def handle_request(self):
        path = unquote(urlsplit(self.path).path)
        if self.command == "GET" and path == "/healthz":
            self.response(200, b"ok")
            return

        metadata = self.metadata(path)
        try:
            status, content, severity = self.result(metadata)
        except Exception as exc:
            print(f"Request failed: {exc}", flush=True)
            status, content, severity = 500, b"500 Internal Server Error", "ERROR"

        for field, max_length in FIELD_LENGTHS.items():
            if metadata[field] is not None:
                metadata[field] = metadata[field][:max_length]

        event = {"method": self.command, "status": status, "zone": SERVER_ZONE,
                 "message": content.decode(errors="replace") if status != 200 else "OK",
                 **metadata}
        try:
            write_request(self.server.config, metadata, status)
        except Exception as exc:
            print(f"SQL request logging failed: {exc}", flush=True)
        try:
            if severity:
                self.server.logger.log_struct(event, severity=severity)
        except Exception as exc:
            print(f"Cloud Logging write failed: {exc}", flush=True)
        try:
            if severity == "CRITICAL":
                self.server.publisher.publish(TOPIC, json.dumps(event).encode()).result(timeout=5)
        except Exception as exc:
            print(f"Pub/Sub publish failed: {exc}", flush=True)
        self.response(status, content)

    do_GET = do_POST = do_PUT = do_DELETE = do_HEAD = do_CONNECT = handle_request
    do_OPTIONS = do_TRACE = do_PATCH = handle_request


if __name__ == "__main__":
    config = db_config()
    if sys.argv[1:] == ["dump"]:
        dump_tables(config)
    else:
        initialize_schema(config)
        with ThreadingHTTPServer(("0.0.0.0", 8080), RequestHandler) as server:
            server.config = config
            server.bucket = storage.Client(project=PROJECT).bucket(BUCKET)
            server.logger = logging.Client(project=PROJECT).logger("hw10-server")
            server.publisher = pubsub_v1.PublisherClient()
            print(f"Listening on 8080 in {SERVER_ZONE}", flush=True)
            server.serve_forever()
