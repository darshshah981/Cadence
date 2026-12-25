"""Serve setup on loopback, then check redirects against a separate sink."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import subprocess
import sys
import threading


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Use the opt-in provider probe runner.")
    binary = Path(sys.argv[1]).resolve(strict=True)
    if binary.name != "provider-probe" or binary.parent.parent.name != "provider-verification":
        raise SystemExit("Expected the isolated provider probe.")
    source, destination = [], []

    class Silent(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

    replies = {
        "/catalog": b'{"data":[{"id":"gpt-exact"}]}',
        "/validation": b'{"status":"completed","output":[{"type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"OK"}]}]}',
        "/routerCatalog": b'{"data":[{"id":"vendor/text-model","architecture":{"output_modalities":["text"]}}]}',
        "/routerEligibility": b'{"data":[{"model_id":"vendor/text-model"}]}',
        "/routerValidation": b'{"model":"vendor/text-model","choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"OK"}}]}',
    }
    observed = []

    class Setup(Silent):
        def do_GET(self):
            size = int(self.headers.get("Content-Length", "0"))
            validating = self.path in ("/validation", "/routerValidation")
            if (self.path not in replies
                    or self.headers.get("Authorization") != "Bearer disposable-setup-fixture"
                    or self.command != ("POST" if validating else "GET")
                    or (not 0 < size < 512 if validating else size != 0)):
                self.send_error(400)
                return
            body = self.rfile.read(size)
            if validating and (body.count(b"Cadence provider compatibility check.") != 1
                               or body.count(b"Return only OK.") != 1):
                self.send_error(400)
                return
            observed.append(self.path)
            payload = replies[self.path]
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        do_POST = do_GET

    with ThreadingHTTPServer(("127.0.0.1", 0), Setup) as fixture:
        threading.Thread(target=fixture.serve_forever, daemon=True).start()
        try:
            profile = ('(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
                       f'(allow network-outbound (remote ip "localhost:{fixture.server_port}"))')
            with (binary.parent / "lifecycle.log").open("x") as log:
                subprocess.run(["/usr/bin/sandbox-exec", "-p", profile, str(binary), "lifecycle", str(binary.parent)],
                               env={**os.environ, "CADENCE_FIXTURE_PORT": str(fixture.server_port), "NSUnbufferedIO": "YES"},
                               check=True, timeout=60, stdout=log,
                               input=b"SCRIBE_KEY_CANARY_SK_91D0\nSCRIBE_MODEL_CANARY_0E27\n")
        finally:
            fixture.shutdown()
    expected = ["/catalog", "/validation"] * 5 + ["/routerCatalog", "/routerEligibility", "/routerValidation"]
    if observed != expected:
        raise SystemExit("Unexpected phase or request count.")
    print("loopback_setup_requests=13 unexpected_origins=0")

    class Sink(Silent):
        def do_GET(self):
            destination.append("Authorization" in self.headers)
            self.send_error(400)
        do_POST = do_GET

    class Redirect(Silent):
        def do_POST(self):
            if self.path not in ("/301", "/302", "/303", "/307", "/308"):
                self.send_error(404)
                return
            size = int(self.headers.get("Content-Length", "-1"))
            if not 0 < size <= 64:
                self.send_error(400)
                return
            source.append((int(self.path[1:]),
                           self.headers.get("Authorization") == "Bearer disposable-redirect-fixture",
                           self.rfile.read(size) == b"Synthetic compatibility check"))
            self.send_response(int(self.path[1:]))
            self.send_header("Location", f"http://127.0.0.1:{sink.server_port}/excluded")
            self.send_header("Content-Length", "0")
            self.end_headers()

    with ThreadingHTTPServer(("127.0.0.1", 0), Sink) as sink, \
            ThreadingHTTPServer(("127.0.0.1", 0), Redirect) as origin:
        for server in (sink, origin):
            threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            profile = '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))' \
                      f'(allow network-outbound (remote ip "localhost:{origin.server_port}")' \
                      f'(remote ip "localhost:{sink.server_port}"))'
            subprocess.run(["/usr/bin/sandbox-exec", "-p", profile, str(binary), "redirect", str(origin.server_port)],
                           check=True, timeout=30, stdin=subprocess.DEVNULL)
        finally:
            origin.shutdown()
            sink.shutdown()
    if source != [(n, True, True) for n in (301, 302, 303, 307, 308)] or destination:
        raise SystemExit("Unexpected request count, body or redirect delivery.")
    print("local_source_requests=5 second_origin_requests=0 authorization_forwarded=false")


if __name__ == "__main__":
    main()
