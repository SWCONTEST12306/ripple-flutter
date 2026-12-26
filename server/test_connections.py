import json
from http.client import HTTPConnection
from pathlib import Path
import socket
import tempfile
import threading
import time
import unittest

import uvicorn

from connections import create_app, TTL


class ConnectionsTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "test.db"
        self.now = 100000
        self.start_server()
        self.addCleanup(self.stop_server)
        self.a = self.post("register", name="小明")
        self.b = self.post("register", name="小明")

    def start_server(self):
        listener = socket.socket()
        listener.bind(("127.0.0.1", 0))
        self.port = listener.getsockname()[1]
        app = create_app(self.path, clock=lambda: self.now)
        self.server = uvicorn.Server(uvicorn.Config(app, access_log=False, log_level="warning"))
        self.thread = threading.Thread(target=self.server.run, kwargs={"sockets": [listener]}, daemon=True)
        self.thread.start()
        for _ in range(100):
            if self.server.started:
                return
            time.sleep(0.05)
        self.fail("Server did not start")

    def stop_server(self):
        self.server.should_exit = True
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())

    def post(self, action, user=None, expected=200, **payload):
        http = HTTPConnection("127.0.0.1", self.port, timeout=4)
        try:
            headers = {"Content-Type": "application/json"}
            if user:
                headers["Authorization"] = "Bearer " + user["token"]
            http.request("POST", "/v1/" + action, json.dumps(payload), headers)
            response = http.getresponse()
            body = json.loads(response.read())
            self.assertEqual(response.status, expected, body)
            return body
        finally:
            http.close()

    def test_expiry_and_rotation(self):
        code = self.post("invite", self.a)["code"]
        newer = self.post("invite", self.a)["code"]
        self.post("request", self.b, 410, code=code)
        self.now += TTL
        self.post("request", self.b, 410, code=newer)
        self.assertEqual(self.post("state", self.a)["ttl"], 0)

    def test_restart_and_identity_deletion(self):
        self.assertNotEqual(self.a["id"], self.b["id"])
        code = self.post("invite", self.a)["code"]
        outgoing = self.post("request", self.b, code=code)["links"][0]
        self.assertEqual(set(outgoing), {"id", "name", "peer", "status"})
        self.post("accept", self.a, id=outgoing["id"])
        self.stop_server()
        self.start_server()
        for owner in (self.a, self.b):
            self.assertEqual(self.post("state", owner)["links"][0]["status"], "connected")
        self.post("delete", self.a)
        self.post("state", self.a, 401)
        self.assertEqual(self.post("state", self.b)["links"], [])

    def test_validation_and_no_unauthenticated_access(self):
        self.post("register", expected=422, name=" ")
        self.post("register", expected=422, name="小明", itinerary=[])
        for action in ("state", "invite", "delete", "revoke"):
            self.post(action, expected=401)
        for _ in range(30):
            self.post("request", self.a, 410, code="A"*10)
        self.post("request", self.a, 429, code="A"*10)


if __name__ == "__main__":
    unittest.main()
