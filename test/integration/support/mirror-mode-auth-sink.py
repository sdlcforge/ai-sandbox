#!/usr/bin/env python3
# Minimal, dependency-free HTTP sink for mirror_mode_auth_spec.sh (phase-08
# task 004, Requirement 1). Runs INSIDE the ai-sandbox container on loopback
# (127.0.0.1:<port>) so a `claude -p` invocation whose ANTHROPIC_BASE_URL
# points here reveals exactly what credential header Claude Code's own
# resolution logic put on the wire -- the same "local HTTP sink that logs
# request headers and returns a canned response or a 401" technique
# plan/notes/claude-code-credential-resolution.md used for its own container
# evidence (see that doc's section 2, "Container" rows).
#
# Deliberately stdlib-only (http.server): the ai-sandbox image ships python3
# (docker/Dockerfile.base) with no guarantee of any third-party package, and
# this sink's whole job is "accept a connection, read one header, write one
# line" -- nothing here needs more than that.
#
# What it does, every request, any method/path: drains the request body (so a
# client is never left waiting on a broken pipe), appends the Authorization
# header's raw value (or the literal string MISSING when absent) as one line
# to --log, then answers with --status (default 401) and a small
# Anthropic-error-shaped JSON body. It is never asked to model a real
# completion -- the test's assertion is purely "did the expected bearer value
# reach this process", which the log line alone answers; the response body
# only has to be well-formed enough that Claude Code's client doesn't hang
# parsing it.
#
# Usage: mirror-mode-auth-sink.py --port <port> --log <path> [--status <code>]
#
# Intended invocation, from the host: `docker cp` this file into the running
# container, then `docker exec -d <container> python3 <path> --port ... `
# (detached, as root -- see the spec file's own header for why root is used
# for the sink but not for the `claude -p` call it captures).
import argparse
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class SinkHandler(BaseHTTPRequestHandler):
    log_path = None
    status_code = 401

    def _handle(self):
        length = int(self.headers.get("Content-Length", 0) or 0)
        if length:
            # Drain the body unconditionally -- Claude Code's client would
            # otherwise be left holding an unflushed request while this
            # process moves on to writing its response.
            self.rfile.read(length)

        auth = self.headers.get("Authorization", "MISSING")
        with open(self.log_path, "a") as fh:
            fh.write(auth + "\n")

        body = json.dumps(
            {
                "type": "error",
                "error": {
                    "type": "authentication_error",
                    "message": "mirror-mode-auth-sink: test sink, not a real Anthropic endpoint",
                },
            }
        ).encode("utf-8")
        self.send_response(self.status_code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._handle()

    def do_POST(self):
        self._handle()

    def do_PUT(self):
        self._handle()

    # Silence the default per-request stderr line -- the log file is what
    # the test reads, and a background `docker exec -d` process's stderr is
    # not collected by anything here anyway.
    def log_message(self, fmt, *args):  # noqa: A002 (shadows builtin `format`)
        pass


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--status", type=int, default=401)
    args = parser.parse_args(argv)

    SinkHandler.log_path = args.log
    SinkHandler.status_code = args.status

    # Truncate any stale log from a previous run under the same container --
    # the spec always docker cp's a fresh copy of this file in first, but the
    # log path is a plain container-local file the caller names explicitly.
    open(args.log, "w").close()

    server = ThreadingHTTPServer(("127.0.0.1", args.port), SinkHandler)
    server.serve_forever()


if __name__ == "__main__":
    main(sys.argv[1:])
