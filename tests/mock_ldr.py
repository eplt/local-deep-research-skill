#!/usr/bin/env python3
"""Mock LDR service for skill tests (development-only, not part of the bundle).

Usage: mock_ldr.py <port> <mode: classic|v2> <request-log-file>

Serves the web API layout of one LDR generation:
  v2      (LDR >= 2.0, FastAPI)   /api/start_research, /api/research/{id}/status,
                                  /api/report/{id}, /api/terminate/{id},
                                  /api/history, /api/queue/status
  classic (LDR <= v1.10.x Flask)  /research/api/start, /research/api/status/{id},
                                  /research/api/report/{id},
                                  /research/api/terminate/{id},
                                  /research/api/history
Requests to the OTHER generation's paths return 404, which is exactly what
the skill's style auto-detection and path mapping tests assert against.

Every request line ("METHOD PATH?QUERY") is appended to the log file so the
test runner can verify which endpoints the script actually called.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1])
MODE = sys.argv[2]  # classic | v2
LOGFILE = sys.argv[3]

EXPECTED_START_KEYS = {
    "query", "mode", "language", "search_tool",
    "iterations", "questions_per_iteration",
}


def log_request_line(method, path):
    with open(LOGFILE, "a") as f:
        f.write(f"{method} {path}\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code, body=b"", ctype="application/json", cookie=None,
              location=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        if cookie:
            self.send_header("Set-Cookie", cookie)
        if location:
            self.send_header("Location", location)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _authed(self):
        return "session=mock123" in (self.headers.get("Cookie") or "")

    def _research(self, obj):
        self._send(200, json.dumps(obj).encode())

    # -- path helpers ------------------------------------------------------
    def _api(self, suffix):
        """Full path for a web-API route in this generation."""
        return ("/api/" + suffix) if MODE == "v2" else ("/research/api/" + suffix)

    # -- verbs -------------------------------------------------------------
    def do_GET(self):
        log_request_line("GET", self.path)
        path = self.path.split("?")[0]

        if path == "/auth/login":
            page = b'<form><input name="csrf_token" value="mockcsrf"></form>'
            self._send(200, page, ctype="text/html",
                       cookie="session=mock123; Path=/")
            return

        if not self._authed():
            self._send(401, b'{"error":"login required"}')
            return

        if path == "/api/queue/status":
            if MODE == "v2":
                self._research({"running": [], "queued": []})
            else:
                self._send(404, b'{"error":"not found"}')
            return

        if path == self._api("history"):
            self._research([
                {"id": "r-42", "query": "old job", "mode": "detailed",
                 "status": "completed"},
            ])
            return

        if MODE == "v2" and path.startswith("/api/research/") and path.endswith("/status"):
            self._research({"research_id": path.split("/")[3],
                            "state": "completed", "status": "completed",
                            "progress": 100, "message": "done"})
            return
        if MODE == "classic" and path.startswith("/research/api/status/"):
            self._research({"research_id": path.rsplit("/", 1)[-1],
                            "state": "completed", "status": "completed",
                            "progress": 100, "message": "done"})
            return

        report_prefix = "/api/report/" if MODE == "v2" else "/research/api/report/"
        if path.startswith(report_prefix):
            self._research({"research_id": path.rsplit("/", 1)[-1],
                            "query": "q", "report_markdown": "# Mock Report",
                            "sources": []})
            return

        self._send(404, b'{"error":"not found"}')

    def do_POST(self):
        log_request_line("POST", self.path)
        path = self.path.split("?")[0]
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n).decode() if n else ""

        if path == "/auth/login":
            ok = ("username=svc" in body and "password=p%40ss" in body
                  and "csrf_token=mockcsrf" in body and self._authed())
            if ok:
                self._send(302, b"", location="/")
            else:
                self._send(401, b'{"error":"bad login"}')
            return

        if not self._authed():
            self._send(401, b'{"error":"login required"}')
            return

        start_path = ("/api/start_research" if MODE == "v2"
                      else "/research/api/start")
        if path == start_path:
            try:
                data = json.loads(body)
            except Exception:
                self._send(400, b'{"error":"invalid json"}')
                return
            if set(data) - EXPECTED_START_KEYS:
                self._send(400, b'{"error":"unexpected keys"}')
                return
            if not isinstance(data.get("query"), str):
                self._send(400, b'{"error":"query required"}')
                return
            self._research({"research_id": "r-42", "mode": data.get("mode"),
                            "status": "queued"})
            return

        terminate_prefix = ("/api/terminate/" if MODE == "v2"
                            else "/research/api/terminate/")
        if path.startswith(terminate_prefix):
            self._research({"status": "success",
                            "research_id": path.rsplit("/", 1)[-1],
                            "message": "terminated"})
            return

        self._send(404, b'{"error":"not found"}')


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
