"""GET /healthz returns `ok packaging=<version>` on :$PORT (default 8080); the version proves the pip lock was used."""
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from importlib.metadata import version

import packaging  # noqa: F401  (from //third_party:py.lock through @pypi)

BODY = f"ok packaging={version('packaging')}\n".encode()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/healthz":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(BODY)))
        self.end_headers()
        self.wfile.write(BODY)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    HTTPServer(("", int(os.environ.get("PORT", "8080"))), Handler).serve_forever()
