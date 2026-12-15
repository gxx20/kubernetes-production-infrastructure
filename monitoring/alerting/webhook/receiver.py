import json
import socket
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer

MAX_BODY_SIZE = 1024 * 1024
VALID_STATUSES = {"firing", "resolved"}


class WebhookHandler(BaseHTTPRequestHandler):

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def respond(self, status, message):
        body = json.dumps({"message": message}).encode()

        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/healthz":
            self.respond(200, "healthy")
        else:
            self.respond(404, "not found")

    def do_POST(self):
        if self.path != "/alerts":
            self.respond(404, "not found")
            return

        if self.headers.get("Transfer-Encoding"):
            self.respond(400, "unsupported transfer encoding")
            return

        if self.headers.get_content_type() != "application/json":
            self.respond(415, "unsupported content type")
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.respond(400, "invalid content length")
            return

        if length <= 0:
            self.respond(400, "empty request")
            return

        if length > MAX_BODY_SIZE:
            self.respond(413, "payload too large")
            return

        try:
            raw = self.rfile.read(length)

            if len(raw) != length:
                self.respond(400, "incomplete request")
                return

            payload = json.loads(raw)

        except socket.timeout:
            self.respond(408, "request timeout")
            return
        except (ValueError, UnicodeError):
            self.respond(400, "invalid JSON")
            return

        if not isinstance(payload, dict):
            self.respond(400, "invalid payload")
            return

        status = payload.get("status")
        alerts = payload.get("alerts")

        if status not in ("firing", "resolved"):
            self.respond(400, "invalid notification status")
            return

        if not isinstance(alerts, list) or not alerts:
            self.respond(400, "invalid alerts list")
            return

        events = []

        for alert in alerts:
            if not isinstance(alert, dict):
                self.respond(400, "invalid alert")
                return

            labels = alert.get("labels")
            alert_status = alert.get("status")

            if (
                not isinstance(labels, dict)
                or not isinstance(labels.get("alertname"), str)
                or alert_status not in ("firing", "resolved")
            ):
                self.respond(400, "invalid alert fields")
                return

            events.append({
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "event": "alert_notification",
                "notification_status": status,
                "alert_status": alert_status,
                "alertname": labels["alertname"],
                "severity": labels.get("severity"),
                "namespace": labels.get("namespace"),
                "probe_type": labels.get("probe_type"),
                "fingerprint": alert.get("fingerprint"),
                "starts_at": alert.get("startsAt"),
                "ends_at": alert.get("endsAt")
            })

        for event in events:
            print(json.dumps(event), flush=True)

        self.respond(200, "notification accepted")

    def log_message(self, format, *args):
        pass


def main():
    server = HTTPServer(("0.0.0.0", 8080), WebhookHandler)

    print(json.dumps({
        "event": "receiver_started",
        "port": 8080
    }), flush=True)

    server.serve_forever()


if __name__ == "__main__":
    main()
