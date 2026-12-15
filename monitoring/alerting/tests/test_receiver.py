import contextlib
import http.client
import io
import json
import sys
import threading
import unittest
from pathlib import Path
from http.server import HTTPServer

sys.path.insert(
    0,
    str(Path(__file__).resolve().parents[1] / "webhook")
)

from receiver import WebhookHandler, MAX_BODY_SIZE


class ReceiverTests(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(
            ("127.0.0.1", 0),
            WebhookHandler
        )

        cls.port = cls.server.server_address[1]

        cls.thread = threading.Thread(
            target=cls.server.serve_forever,
            daemon=True
        )

        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def request(self, method, path, body=None, headers=None):
        connection = http.client.HTTPConnection(
            "127.0.0.1",
            self.port,
            timeout=5
        )

        try:
            connection.request(
                method,
                path,
                body=body,
                headers=headers or {}
            )

            response = connection.getresponse()
            return response.status, json.loads(response.read())

        finally:
            connection.close()

    def payload(self, status="firing"):
        return {
            "status": status,
            "alerts": [{
                "status": status,
                "labels": {
                    "alertname": "ApplicationUnavailable",
                    "severity": "critical",
                    "namespace": "production",
                    "probe_type": "gateway"
                },
                "fingerprint": "test-fingerprint"
            }]
        }

    def post(self, payload):
        return self.request(
            "POST",
            "/alerts",
            json.dumps(payload),
            {"Content-Type": "application/json"}
        )

    def test_health(self):
        status, _ = self.request("GET", "/healthz")
        self.assertEqual(status, 200)

    def test_unknown_get_path(self):
        status, _ = self.request("GET", "/unknown")
        self.assertEqual(status, 404)

    def test_unknown_post_path(self):
        status, _ = self.request("POST", "/unknown")
        self.assertEqual(status, 404)

    def test_firing_notification(self):
        output = io.StringIO()

        with contextlib.redirect_stdout(output):
            status, _ = self.post(self.payload())

        self.assertEqual(status, 200)

        event = json.loads(output.getvalue())

        self.assertEqual(event["alert_status"], "firing")
        self.assertEqual(
            event["alertname"],
            "ApplicationUnavailable"
        )

    def test_resolved_notification(self):
        output = io.StringIO()

        with contextlib.redirect_stdout(output):
            status, _ = self.post(
                self.payload("resolved")
            )

        self.assertEqual(status, 200)

        event = json.loads(output.getvalue())

        self.assertEqual(event["alert_status"], "resolved")

    def test_invalid_json(self):
        status, _ = self.request(
            "POST", "/alerts", "{invalid",
            {"Content-Type": "application/json"}
        )

        self.assertEqual(status, 400)

    def test_invalid_content_type(self):
        status, _ = self.request(
            "POST", "/alerts", "hello",
            {"Content-Type": "text/plain"}
        )

        self.assertEqual(status, 415)

    def test_empty_body(self):
        status, _ = self.request(
            "POST", "/alerts", "",
            {"Content-Type": "application/json"}
        )

        self.assertEqual(status, 400)

    def test_invalid_content_length(self):
        status, _ = self.request(
            "POST", "/alerts", "",
            {
                "Content-Type": "application/json",
                "Content-Length": "invalid"
            }
        )

        self.assertEqual(status, 400)

    def test_oversized_payload(self):
        status, _ = self.request(
            "POST", "/alerts", "",
            {
                "Content-Type": "application/json",
                "Content-Length": str(MAX_BODY_SIZE + 1)
            }
        )

        self.assertEqual(status, 413)

    def test_invalid_notification_status(self):
        payload = self.payload()
        payload["status"] = "unknown"

        status, _ = self.post(payload)
        self.assertEqual(status, 400)

    def test_empty_alert_list(self):
        payload = self.payload()
        payload["alerts"] = []

        status, _ = self.post(payload)
        self.assertEqual(status, 400)

    def test_missing_alertname(self):
        payload = self.payload()

        del payload["alerts"][0]["labels"]["alertname"]

        status, _ = self.post(payload)
        self.assertEqual(status, 400)

    def test_invalid_alert_status(self):
        payload = self.payload()
        payload["alerts"][0]["status"] = "unknown"

        status, _ = self.post(payload)
        self.assertEqual(status, 400)

    def test_invalid_payload_type(self):
        status, _ = self.post([])
        self.assertEqual(status, 400)

    def test_unsupported_transfer_encoding(self):
        status, _ = self.request(
            "POST", "/alerts", "",
            {
                "Content-Type": "application/json",
                "Transfer-Encoding": "chunked"
            }
        )

        self.assertEqual(status, 400)

    def test_multiple_alerts(self):
        payload = self.payload()
        payload["alerts"].append(
            self.payload()["alerts"][0]
        )

        output = io.StringIO()

        with contextlib.redirect_stdout(output):
            status, _ = self.post(payload)

        self.assertEqual(status, 200)
        self.assertEqual(
            len(output.getvalue().splitlines()),
            2
        )

    def test_invalid_batch_not_logged(self):
        payload = self.payload()
        payload["alerts"].append({})

        output = io.StringIO()

        with contextlib.redirect_stdout(output):
            status, _ = self.post(payload)

        self.assertEqual(status, 400)
        self.assertEqual(output.getvalue(), "")


if __name__ == "__main__":
    unittest.main(verbosity=2)
