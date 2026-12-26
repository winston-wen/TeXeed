"""Threaded mock providers on an OS-assigned IPv4 loopback port."""

from http.server import ThreadingHTTPServer
from socketserver import TCPServer


class LoopbackServer(ThreadingHTTPServer):
    def __init__(self, handler):
        super().__init__(("127.0.0.1", 0), handler)

    def server_bind(self):
        # HTTPServer resolves the FQDN even for a numeric host. These fixtures
        # only use the bound address and must not depend on runner DNS.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address
