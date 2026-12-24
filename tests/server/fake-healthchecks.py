# Stands in for Healthchecks.io in tests/server/run.sh. It answers every
# GET with 200 and appends the path, such as "backup", to the log file,
# so a check can count the pings each job sent.
#
#   python3 fake-healthchecks.py PORT LOG-FILE
import http.server
import sys

port, log_file = int(sys.argv[1]), sys.argv[2]


class Ping(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(log_file, "a", encoding="utf-8") as log:
            log.write(self.path.lstrip("/") + "\n")
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"OK")

    def log_message(self, *_):
        pass


http.server.HTTPServer(("127.0.0.1", port), Ping).serve_forever()
