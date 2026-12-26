"""Exercise the real Dart client against a short-lived loopback TLS service."""
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

import uvicorn
from start import certificate
from connections import create_app

if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder, socket.socket() as listener:
        root = Path(folder)
        cert, key, pin = certificate(root)
        listener.bind(("127.0.0.1", 0))
        address = f"https://127.0.0.1:{listener.getsockname()[1]}#{pin}"
        server = uvicorn.Server(uvicorn.Config(
            create_app(root / "test.sqlite3"), ssl_certfile=str(cert),
            ssl_keyfile=str(key), access_log=False, log_level="warning"))
        thread = threading.Thread(target=server.run, kwargs={"sockets": [listener]}, daemon=True)
        thread.start()
        try:
            for _ in range(100):
                if server.started:
                    break
                time.sleep(0.05)
            subprocess.run([sys.argv[1], "tool/connection_smoke.dart", address],
                           cwd=Path(__file__).resolve().parent.parent, timeout=60, check=True)
        finally:
            server.should_exit = True
            thread.join(5)
