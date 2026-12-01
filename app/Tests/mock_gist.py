"""A pretend gist on one loopback port, for testing the menu app without any meeting.

Usage: mock_gist.py <port> <log file> <pretend-home>
Records every request (method, path, key name, body) as JSON lines. Never contacts anything.
"""
import json
import os
import sys
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, log_path, home = int(sys.argv[1]), sys.argv[2], sys.argv[3]
KEYS = {"read-key-test": "read", "control-key-test": "control"}
state = {
    "meetings": [{"id": 1, "platform": "google_meet", "native_meeting_id": "old-pretend-one", "status": "completed",
                  "start_time": "2026-11-29T09:00:00", "created_at": "2026-11-29T09:00:00", "end_time": "2026-11-29T09:12:00"}],
    "next": 2,
}
SEGMENTS = [
    {"start": 0, "speaker": "Pretend Speaker A", "text": "This is a pretend transcript line.", "language": "en"},
    {"start": 65, "speaker": "Pretend Speaker B", "text": "Das ist eine Testzeile.", "language": "de"},
]


FIXTURES = {}
if os.environ.get("MOCK_ONLY_FIXTURES"):  # no built-in meeting: only the made-up ones
    state["meetings"] = []
if os.environ.get("MOCK_FIXTURES"):  # made-up meetings for clicking through the app
    for name in sorted(os.listdir(os.environ["MOCK_FIXTURES"])):
        with open(os.path.join(os.environ["MOCK_FIXTURES"], name), encoding="utf-8") as handle:
            data = json.load(handle)
        FIXTURES[str(data["id"])] = data["segments"]
        state["meetings"].append({"id": data["id"], "platform": data["platform"], "native_meeting_id": data["native_meeting_id"],
                                  "status": "completed", "start_time": data["start_time"], "created_at": data["start_time"],
                                  "end_time": data.get("end_time")})
    state["next"] = 200


DELIVERIES = {}  # pretend OpenBot: message id -> delivery
OPENBOT_AGENT = {"id": "agent-pretend-notes", "name": "pretend-notes", "routines": []}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body=None, headers=None):
        data = json.dumps(body if body is not None else {}).encode()
        self.send_response(code)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def record(self, body=None):
        if self.path in ("/health", "/turbo/health", "/vaani/health", "/apex/health", "/small/health", "/web"):
            return
        with open(log_path, "a") as handle:
            handle.write(json.dumps({"method": self.command, "path": self.path,
                                     "key": KEYS.get(self.headers.get("X-API-Key"), None), "body": body}) + "\n")

    def mode(self):
        try:
            return open(os.path.join(home, "mode")).read().strip()
        except OSError:
            return "up"

    def engine(self):
        try:
            return open(os.path.join(home, "engine")).read().strip()
        except OSError:
            return "turbo"

    # A pretend OpenBot local scripts API. A delivery completes when the test puts the agent's answer in
    # <home>/openbot-answers/<message id>; the files openbot-off (403) and openbot-fail change that.
    def openbot(self, body=None):
        if self.headers.get("Authorization") != "Bearer openbot-token-test":
            return self.reply(401, {"error": "unauthorized"})
        with open(log_path, "a") as handle:
            handle.write(json.dumps({"method": self.command, "path": self.path, "key": "openbot", "body": body}) + "\n")
        parts = self.path.strip("/").split("/")
        if parts == ["v1", "agents"]:
            return self.reply(200, [] if os.path.exists(os.path.join(home, "openbot-off")) else [OPENBOT_AGENT])
        if os.path.exists(os.path.join(home, "openbot-off")):
            return self.reply(403, {"error": "Local scripts is off"})
        if len(parts) == 4 and parts[3] == "messages" and body is not None:
            message = body["clientMessageId"]
            delivery = DELIVERIES.setdefault(message, "delivery-%d" % (len(DELIVERIES) + 1))
            return self.reply(202, {"messageId": message, "deliveries": [{"id": delivery, "status": "queued"}]})
        if len(parts) == 5 and parts[3] == "deliveries":
            message = next((m for m, d in DELIVERIES.items() if d == parts[4]), None)
            if message is None:
                return self.reply(404, {"error": "unknown delivery"})
            answer = os.path.join(home, "openbot-answers", message)
            if os.path.exists(os.path.join(home, "openbot-fail")):
                return self.reply(200, {"id": parts[4], "status": "failed", "error": "pretend model error", "answer": None})
            if os.path.exists(answer):
                with open(answer, encoding="utf-8") as handle:
                    return self.reply(200, {"id": parts[4], "status": "completed", "error": None, "answer": handle.read()})
            return self.reply(200, {"id": parts[4], "status": "running", "error": None, "answer": None})
        self.reply(404, {"error": "not found"})

    def do_GET(self):
        if self.path.startswith("/v1/"):
            return self.openbot()
        self.record()
        mode = self.mode()
        if self.path == "/health":
            return self.reply(200 if mode == "up" else 503, {})
        fallback = os.path.exists(os.path.join(home, "fallback"))  # the small model is running
        if self.path in ("/turbo/health", "/vaani/health", "/apex/health"):  # like the real script: only the chosen Mac engine runs
            wanted = self.path.split("/")[1]
            if mode != "up" or fallback or self.engine() != wanted:
                return self.reply(503)
            return self.reply(200, {"status": "ok", "model": {"turbo": "whisper-large-v3-turbo", "vaani": "vaani-2.1-flash",
                                                               "apex": "whisper-hindi2hinglish-apex"}[wanted]})
        if self.path == "/small/health":
            return self.reply(200 if mode == "up" and fallback else 503)
        if self.path == "/redirect":
            return self.reply(302, headers={"Location": "/stolen"})
        if mode != "up":
            return self.reply(503)
        if self.headers.get("X-API-Key") not in KEYS:
            return self.reply(401, {"detail": "no key"})
        # A test can "end" a made-up meeting now: <home>/new-meeting holds the id of a fixture to copy.
        trigger = os.path.join(home, "new-meeting")
        if os.path.exists(trigger):
            with open(trigger) as handle:
                source = handle.read().strip()
            os.remove(trigger)
            number, stamp = state["next"], datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")
            state["next"] += 1
            FIXTURES[str(number)] = FIXTURES.get(source, SEGMENTS)
            state["meetings"].append({"id": number, "platform": "google_meet", "native_meeting_id": "just-ended-%d" % number,
                                      "status": "completed", "start_time": stamp, "created_at": stamp, "end_time": stamp})
        if self.path.startswith("/meetings"):
            return self.reply(200, {"meetings": list(reversed(state["meetings"]))})
        if self.path.startswith("/transcripts/by-id/"):
            number = self.path.rsplit("/", 1)[1]
            override = os.path.join(home, "segments-%s.json" % number)
            if os.path.exists(override):
                with open(override, encoding="utf-8") as handle:
                    return self.reply(200, {"segments": json.load(handle)})
            return self.reply(200, {"segments": FIXTURES.get(number, SEGMENTS)})
        self.reply(404, {"detail": "not found"})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if self.path.startswith("/v1/"):
            return self.openbot(body)
        self.record(body)
        if KEYS.get(self.headers.get("X-API-Key")) != "control":
            return self.reply(403, {"detail": "wrong scope"})
        url = body.get("meeting_url", "")
        if "refuse" in url:
            return self.reply(422, {"detail": "pretend refusal"})
        recording = "recorded" in url  # pretend a server that ignores the request
        meeting = {"id": state["next"], "platform": "google_meet", "native_meeting_id": url.rstrip("/").split("/")[-1],
                   "status": "awaiting_admission", "created_at": "2026-11-30T10:00:00",
                   "data": {"recording_enabled": recording, "passcode": "never-shown"}}
        state["next"] += 1
        state["meetings"].append(meeting)
        self.reply(201, meeting)

    def do_DELETE(self):
        self.record()
        if KEYS.get(self.headers.get("X-API-Key")) != "control":
            return self.reply(403, {"detail": "wrong scope"})
        native = self.path.rstrip("/").split("/")[-1]
        for meeting in state["meetings"]:
            if meeting["native_meeting_id"] == native and meeting["status"] != "completed":
                meeting["status"] = "completed"
                return self.reply(202, {"message": "stopping"})
        self.reply(404, {"detail": "No active meeting for this bot"})


ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
