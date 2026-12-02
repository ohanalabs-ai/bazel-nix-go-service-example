"""The smallest useful service: GET /healthz returns "ok" on :8080 (standard library only)."""
from http.server import BaseHTTPRequestHandler, HTTPServer


class Healthz(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path != "/healthz":
            self.send_error(404)
            return
        body = b"ok\n"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    print("py_binary listening on :8080", flush=True)
    HTTPServer(("", 8080), Healthz).serve_forever()
