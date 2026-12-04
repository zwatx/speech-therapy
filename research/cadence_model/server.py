"""Loopback HTTP service for CONTRACT.md v1 (stdlib only).

    python -m cadence_model.server [--bundle work/cadence-rebuild-20261204/model/bundle-v3-positive] [--port 8765]

POST /v1/analyze (multipart/form-data: audio=WAV, request=JSON); GET /v1/health.
Binds to 127.0.0.1 only. Research prototype: not a diagnostic device.
"""
import argparse
from pathlib import Path
from email.parser import BytesParser
from email.policy import HTTP
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import traceback

from .analyzer import Analyzer, RequestError

MAX_BODY = 25_000_000


def parse_multipart(content_type, body):
    if not content_type or "multipart/form-data" not in content_type:
        raise RequestError("invalid_request", "Use multipart/form-data with audio and request parts")
    message = BytesParser(policy=HTTP).parsebytes(
        b"Content-Type: " + content_type.encode("latin-1") + b"\r\nMIME-Version: 1.0\r\n\r\n" + body)
    if not message.is_multipart():
        raise RequestError("invalid_request", "Malformed multipart body")
    parts = {}
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if name:
            parts[name] = part.get_payload(decode=True) or b""
    return parts


class Handler(BaseHTTPRequestHandler):
    analyzer = None
    lock = threading.Lock()
    server_version = "CadenceModel/1"

    def log_message(self, fmt, *args):
        pass

    def send_json(self, status, obj):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/") == "/v1/health":
            return self.send_json(200, {"ok": True, "model_version": self.analyzer.model_version})
        self.send_json(404, {"error": "not_found", "message": "Unknown path"})

    def do_POST(self):
        if self.path.rstrip("/") != "/v1/analyze":
            return self.send_json(404, {"error": "not_found", "message": "Unknown path"})
        try:
            length = int(self.headers.get("Content-Length", 0))
            if length <= 0 or length > MAX_BODY:
                raise RequestError("invalid_request", "Missing or oversized body", 413 if length > MAX_BODY else 400)
            parts = parse_multipart(self.headers.get("Content-Type"), self.rfile.read(length))
            if "audio" not in parts or "request" not in parts:
                raise RequestError("invalid_request", "Both 'audio' and 'request' parts are required")
            try:
                request = json.loads(parts["request"].decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as e:
                raise RequestError("invalid_request", f"request is not valid JSON: {e}")
            with self.lock:  # one inference at a time on the GPU
                result = self.analyzer.analyze(parts["audio"], request)
            self.send_json(200, result)
        except RequestError as e:
            self.send_json(e.status, {"error": e.code, "message": str(e)})
        except Exception as e:  # pragma: no cover
            traceback.print_exc()
            self.send_json(500, {"error": "internal", "message": type(e).__name__})


def main():
    ap = argparse.ArgumentParser()
    # Service default since phase 2 review (2026-12-04): bundle-v3-positive (v3 with every error
    # verdict and named pattern disabled; phase2/REVIEW-astra.md). Full v3 error mode for research:
    # --bundle work/cadence-rebuild-20261204/model/bundle-v3; v2.1: .../model/bundle
    default = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/bundle-v3-positive"
    ap.add_argument("--bundle", default=str(default))
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args()
    Handler.analyzer = Analyzer(args.bundle)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"Cadence model {Handler.analyzer.model_version} on http://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
