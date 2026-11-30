"""Small disposable web/API/worker workload used by VM acceptance tests."""
import json
import os
import sqlite3
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import urlopen

DB = os.environ.get("DB_PATH", "/data/workload.sqlite3")


def record(message):
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    with sqlite3.connect(DB, timeout=5) as db:
        db.execute("CREATE TABLE IF NOT EXISTS events (message TEXT NOT NULL, created INTEGER NOT NULL)")
        db.execute("INSERT INTO events VALUES (?, ?)", (message, int(time.time())))


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
            return
        if self.path == "/api/":
            with sqlite3.connect(DB, timeout=5) as db:
                db.execute("CREATE TABLE IF NOT EXISTS events (message TEXT NOT NULL, created INTEGER NOT NULL)")
                count = db.execute("SELECT count(*) FROM events").fetchone()[0]
            payload = json.dumps({"status": "ok", "events": count}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(payload)
            return
        if self.path == "/":
            try:
                with urlopen("http://api:8081/api/", timeout=3) as response:
                    payload = response.read()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(payload)
            except Exception:
                self.send_error(503, "API unavailable")
            return
        self.send_error(404)

    def log_message(self, _format, *_args):
        print("workload request", flush=True)


mode = os.environ.get("ROLE", "api")
if mode == "worker":
    while True:
        try:
            record("worker heartbeat")
        except sqlite3.Error as error:
            print(f"database write failed: {error}", flush=True)
        time.sleep(2)
else:
    port = 8081 if mode == "api" else 8080
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
