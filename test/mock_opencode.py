#!/usr/bin/env python3
"""Minimal OpenCode API mock for TTT plugin tests.

Usage: python3 test/mock_opencode.py [port] [logfile]
Serves the subset ttt-opencode-agent uses and records every request.
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8797
LOG = sys.argv[2] if len(sys.argv) > 2 else "/tmp/opencode/mock-requests.jsonl"

SESSIONS = [{
    "id": "ses_mock", "projectID": "proj", "title": "Mock session",
    "time": {"created": 1, "updated": 2, "busy": 1, "idle": 2},
    "cost": 0, "tokens": {}, "location": {"directory": "/tmp"},
}]

MESSAGES = [
    {"id": "msg_1", "type": "user", "time": {"created": 1},
     "content": [{"type": "text", "text": "hello"}]},
    {"id": "msg_2", "type": "assistant", "agent": "build",
     "model": {"id": "mock-model", "providerID": "mock"},
     "time": {"created": 2, "completed": 3},
     "content": [{"type": "text", "text": "Hi! How can I help?"}]},
]
SEQ = [2]


def add_reply(prompt_text):
    SEQ[0] += 1
    now = int(time.time() * 1000)
    MESSAGES.append({"id": f"msg_{SEQ[0]}", "type": "user", "time": {"created": now},
                     "content": [{"type": "text", "text": prompt_text}]})
    SEQ[0] += 1
    MESSAGES.append({
        "id": f"msg_{SEQ[0]}", "type": "assistant", "agent": "build",
        "model": {"id": "mock-model", "providerID": "mock"},
        "time": {"created": now, "completed": now + 1},
        "content": [{"type": "text", "text": "```lua\n-- generated tests\nlocal t = {}\n```"}],
    })


class H(BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _log(self, body=""):
        with open(LOG, "a") as f:
            f.write(json.dumps({"method": self.command, "path": self.path, "body": body}) + "\n")

    def do_GET(self):
        self._log()
        p = self.path.split("?")[0]
        if p == "/api/session":
            return self._send(200, {"location": {"directory": "/tmp"}, "data": SESSIONS})
        if p.startswith("/api/session/") and p.endswith("/message"):
            return self._send(200, {"data": MESSAGES, "cursor": {}})
        if p == "/api/provider":
            return self._send(200, {"location": {"directory": "/tmp"}, "data": [
                {"id": "mock", "name": "Mock Provider", "activation": "enabled", "package": "mock"}]})
        if p == "/api/agent":
            return self._send(200, {"data": [{"id": "build", "name": "Build", "mode": "primary", "hidden": False,
                                              "request": {}, "permissions": {}}]})
        if p == "/api/skill":
            return self._send(200, {"data": []})
        if p == "/api/command":
            return self._send(200, {"data": [{"name": "init", "description": "mock command"}]})
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(n).decode() if n else ""
        self._log(body)
        p = self.path.split("?")[0]
        if p == "/api/session":
            return self._send(200, {"data": SESSIONS[0]})
        if p.endswith("/prompt") or p.endswith("/command"):
            try:
                add_reply(json.loads(body).get("text", ""))
            except Exception:
                add_reply("")
            return self._send(200, {"data": {"id": "inbox_1"}})
        if p.endswith("/interrupt"):
            return self._send(200, {"data": True})
        if p.endswith("/model") or p.endswith("/agent"):
            return self._send(200, {"data": True})
        return self._send(404, {"error": "not found"})

    def do_PATCH(self):
        n = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(n).decode() if n else ""
        self._log(body)
        return self._send(200, {"data": SESSIONS[0]})

    def do_DELETE(self):
        self._log()
        return self._send(200, {"data": True})

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    open(LOG, "w").close()
    print(f"mock opencode on {PORT}, logging to {LOG}")
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
