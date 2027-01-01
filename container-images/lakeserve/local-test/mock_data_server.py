# Stdlib-only mock HTTP data server for local Lakeserve smoke testing.
# Serves CSV and NDJSON datasets over HTTP (with HEAD and Range support) and logs each request.
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FILES = {
    "/data/trips.csv": (
        "text/csv",
        b"id,city,fare,passengers\n"
        b"1,Oslo,12.50,1\n"
        b"2,Lima,7.00,2\n"
        b"3,Oslo,18.25,1\n"
        b"4,Tokyo,24.00,3\n"
        b"5,Lima,9.50,1\n",
    ),
    "/data/events.jsonl": (
        "application/x-ndjson",
        b'{"event":"page_view","ms":120}\n'
        b'{"event":"query","ms":45}\n'
        b'{"event":"query","ms":30}\n'
        b'{"event":"page_view","ms":95}\n'
        b'{"event":"export","ms":310}\n',
    ),
}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _serve(self, head_only=False):
        entry = FILES.get(self.path)
        if entry is None:
            self.send_response(404)
            self.send_header("content-length", "9")
            self.end_headers()
            if not head_only:
                self.wfile.write(b"not found")
            return
        ctype, payload = entry
        print(f"MOCK {'HEAD' if head_only else 'GET'} {self.path} bytes={len(payload)}", flush=True)
        self.send_response(200)
        self.send_header("content-type", ctype)
        self.send_header("accept-ranges", "bytes")
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        if not head_only:
            self.wfile.write(payload)

    def do_HEAD(self):
        self._serve(head_only=True)

    def do_GET(self):
        self._serve(head_only=False)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 19000
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
