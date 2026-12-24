"""Lets the walkthrough switch the simulator between light and dark: GET /light or /dark."""
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        look = self.path.strip("/")
        ok = look in ("light", "dark") and subprocess.run(
            ["xcrun", "simctl", "ui", sys.argv[1], "appearance", look]).returncode == 0
        self.send_response(200 if ok else 500)
        self.send_header("Content-Length", "0")
        self.end_headers()


HTTPServer(("127.0.0.1", 8098), Handler).serve_forever()
