"""Loopback HTTP service for CONTRACT.md v1 (stdlib only).

    python -m cadence_model.server [--bundle work/cadence-rebuild-20261204/model/bundle-v4-positive-zh-unsure] [--host 127.0.0.1] [--port 8765]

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
import time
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
    uploads = threading.BoundedSemaphore(4)
    timeout = 10  # socket inactivity limit, including headers
    upload_seconds = 10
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
        if not self.uploads.acquire(blocking=False):
            return self.send_json(503, {"error": "busy", "message": "Analysis queue is full"})
        try:
            lengths = self.headers.get_all("Content-Length", [])
            if len(lengths) != 1 or not lengths[0].isascii() or not lengths[0].isdecimal():
                raise RequestError("invalid_request", "Expected a decimal Content-Length")
            digits = lengths[0].lstrip("0")
            if not digits or len(digits) > len(str(MAX_BODY)) or int(digits) > MAX_BODY:
                raise RequestError("invalid_request", "Empty or oversized body")
            length = int(digits)
            deadline = time.monotonic() + self.upload_seconds
            body = bytearray()
            while len(body) < length:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise RequestError("invalid_request", "Upload deadline exceeded")
                self.connection.settimeout(remaining)
                try:
                    chunk = self.rfile.read1(min(65536, length - len(body)))
                except TimeoutError:
                    raise RequestError("invalid_request", "Upload deadline exceeded")
                if not chunk:
                    raise RequestError("invalid_request", "Incomplete upload")
                body.extend(chunk)
            self.connection.settimeout(self.timeout)
            parts = parse_multipart(self.headers.get("Content-Type"), body)
            del body
            if "audio" not in parts or "request" not in parts:
                raise RequestError("invalid_request", "Both 'audio' and 'request' parts are required")
            if len(parts["request"]) > 16_384:
                raise RequestError("invalid_request", "Request JSON exceeds 16 KiB")
            try:
                request = json.loads(parts["request"].decode("utf-8"))
            except (ValueError, RecursionError) as e:
                raise RequestError("invalid_request", f"request is not valid JSON: {e}")
            with self.lock:  # one inference at a time on the GPU
                result = self.analyzer.analyze(parts["audio"], request)
            self.send_json(200, result)
        except RequestError as e:
            self.send_json(e.status, {"error": e.code, "message": str(e)})
        except Exception as e:  # pragma: no cover
            traceback.print_exc()
            self.send_json(500, {"error": "internal", "message": type(e).__name__})
        finally:
            self.uploads.release()


def main():
    ap = argparse.ArgumentParser()
    # Service default since 2026-12-05: bundle-v4-positive-zh-unsure (phase 4: per-phone clear
    # thresholds set by a false-clear budget, flap-aware T, weak-sound weighting; ZH never clear
    # because it exceeded its budget on TEST). Still positive-only. Earlier bundles:
    # .../model/bundle-v3-positive (previous default), .../model/bundle-v3 (error mode, research),
    # .../model/bundle (v2.1).
    default = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/bundle-v4-positive-zh-unsure"
    ap.add_argument("--bundle", default=str(default))
    ap.add_argument("--port", type=int, default=8765)
    # Loopback by default. Pass this Mac's private network address (e.g. 192.168.1.20) so an
    # iPhone on the same network can reach the service; the app only accepts private addresses.
    ap.add_argument("--host", default="127.0.0.1")
    args = ap.parse_args()
    Handler.analyzer = Analyzer(args.bundle)
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(f"Cadence model {Handler.analyzer.model_version} on http://{args.host}:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
