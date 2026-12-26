"""Start a single-machine Ripple server with a persistent local TLS certificate."""
import argparse
import hashlib
import ipaddress
import os
from pathlib import Path
import socket
import ssl
import subprocess

import uvicorn

from connections import create_app


def certificate(folder):
    folder.mkdir(parents=True, exist_ok=True)
    cert, key = folder / "server.pem", folder / "server.key"
    if not key.exists() and not cert.exists():
        old = os.umask(0o077)
        try:
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                            "-days", "365", "-subj", "/CN=Ripple LAN", "-keyout", str(key),
                            "-out", str(cert)], check=True, stderr=subprocess.PIPE)
        finally:
            os.umask(old)
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    return cert, key, fingerprint


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--data", type=Path, default=Path(__file__).parent / "data")
    args = parser.parse_args()
    addresses = [args.host]
    if args.host == "0.0.0.0":
        addresses = sorted({a for a in socket.gethostbyname_ex(socket.gethostname())[2]
                            if ipaddress.ip_address(a).is_private and not a.startswith("127.")})
        if not addresses:
            raise SystemExit("No LAN address found. Connect to Wi-Fi and retry.")
        if len(addresses) > 1:
            for n, address in enumerate(addresses, 1):
                print(f"{n}. {address}")
            choice = input("Select your Wi-Fi adapter number: ").strip()
            if not choice.isdigit() or not 1 <= int(choice) <= len(addresses):
                raise SystemExit("Invalid selection")
            addresses = [addresses[int(choice)-1]]
        args.host = addresses[0]
    cert, key, fingerprint = certificate(args.data)
    app = create_app(args.data / "connections.sqlite3")
    for ip in addresses:
        print(f"https://{ip}:{args.port}#{fingerprint}", flush=True)
    uvicorn.run(app, host=args.host, port=args.port, access_log=False, proxy_headers=False,
                ssl_certfile=str(cert), ssl_keyfile=str(key))
