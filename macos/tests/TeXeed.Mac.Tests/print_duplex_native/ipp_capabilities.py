"""Loopback IPP capability service for the real libcups destination query."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import struct
import subprocess
from threading import Thread


SIDES = {
    "Fixture-Single": (False, False),
    "Fixture-Long": (True, False),
    "Fixture-Short": (False, True),
    "Fixture-Both": (True, True),
    "Fixture-Unreported": None,
}
EXPECTED = {"Fixture-Single": [], "Fixture-Long": [1], "Fixture-Short": [2], "Fixture-Both": [1, 2],
            "Fixture-Unreported": []}


def attribute(tag, name, value):
    name = name.encode()
    value = value.encode() if isinstance(value, str) else value
    return bytes([tag]) + struct.pack("!H", len(name)) + name + struct.pack("!H", len(value)) + value


class Capabilities(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def do_POST(self):
        request = self.rfile.read(int(self.headers["Content-Length"]))
        uri_key = b"\x45\x00\x0bprinter-uri"
        _, _, uri_value = request.partition(uri_key)
        length = int.from_bytes(uri_value[:2], "big")
        queue = uri_value[2:2 + length].decode().rpartition("/")[2]
        # Respond only to IPP Get-Printer-Attributes. This fixture accepts no jobs.
        valid = request[2:4] == b"\x00\x0b" and queue in SIDES
        status = b"\x00\x00" if valid else b"\x04\x06"
        payload = request[:2] + status + request[4:8] + b"\x01"
        payload += attribute(0x47, "attributes-charset", "utf-8")
        payload += attribute(0x48, "attributes-natural-language", "en")
        if valid:
            uri = f"ipp://127.0.0.1:{self.server.server_port}/printers/{queue}"
            payload += b"\x04" + attribute(0x42, "printer-name", queue)
            payload += attribute(0x45, "printer-uri-supported", uri)
            if SIDES[queue] is not None:
                payload += attribute(0x44, "sides-supported", "one-sided")
                for enabled, value in zip(SIDES[queue], ("two-sided-long-edge", "two-sided-short-edge")):
                    if enabled:
                        payload += attribute(0x44, "", value)
            self.server.queries.add(queue)
        payload += b"\x03"
        self.send_response(200)
        self.send_header("Content-Type", "application/ipp")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def verify(binary):
    with HTTPServer(("127.0.0.1", 0), Capabilities) as server:
        server.queries = set()
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            env = dict(os.environ, CUPS_SERVER=f"127.0.0.1:{server.server_port}")
            result = subprocess.run([binary, "--capabilities", *SIDES], env=env, capture_output=True,
                                    text=True, check=True, timeout=15)
            observed = json.loads(result.stdout)
            if observed != EXPECTED or server.queries != set(SIDES):
                raise AssertionError(f"Unexpected duplex capabilities {observed}. Queried {server.queries}.")
            return observed
        finally:
            server.shutdown()
            worker.join()
