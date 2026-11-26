#!/bin/bash
set -e

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYPKGS_DIR="/tmp/r2s_pypackages"
export PYTHONUNBUFFERED=1
export PYTHONDONTWRITEBYTECODE=1
export PYTHONPATH="${PYPKGS_DIR}${PYTHONPATH:+:${PYTHONPATH}}"

HOST="0.0.0.0"
PORT="${PORT:-3000}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --port)
            PORT="$2"
            shift 2
            ;;
        --port=*)
            PORT="${1#*=}"
            shift
            ;;
        --host)
            HOST="$2"
            shift 2
            ;;
        --host=*)
            HOST="${1#*=}"
            shift
            ;;
        *)
            shift
            ;;
    esac
done

export PORT

# Fast path: dependencies already available (warm start or pre-installed)
if python3 -c "import flask, flask_wtf, werkzeug.serving, psycopg2, dotenv, PIL, gunicorn" 2>/dev/null; then
    exec python3 -m gunicorn \
        --workers 1 \
        --threads 4 \
        --bind "${HOST}:${PORT}" \
        --timeout 120 \
        --graceful-timeout 10 \
        --access-logfile - \
        --error-logfile - \
        app:app
fi

# Cold-boot path: bind PORT immediately so the runtime health check succeeds
# while ensure_python_deps.sh installs packages (~8s), then exec into Gunicorn.
exec python3 - "${APP_DIR}" "${HOST}" "${PORT}" "${PYPKGS_DIR}" <<'PYEOF'
import http.server
import os
import signal
import socketserver
import subprocess
import sys
import threading
import time

app_dir, host, port_str, pypkgs_dir = sys.argv[1:5]
port = int(port_str)
install_result = {"rc": None, "proc": None}

LOADING_HTML = b"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta http-equiv="refresh" content="2">
  <title>Starting Rent2Swap...</title>
  <style>
    body { margin: 0; min-height: 100vh; display: grid; place-items: center;
           background: #0b1020; color: #e2e8f0; font-family: system-ui, sans-serif; }
    .box { text-align: center; padding: 2rem; }
    .spin { width: 32px; height: 32px; margin: 0 auto 1rem; border-radius: 50%;
            border: 3px solid rgba(255,255,255,.2); border-top-color: #38bdf8;
            animation: s .8s linear infinite; }
    @keyframes s { to { transform: rotate(360deg); } }
  </style>
</head>
<body><div class="box"><div class="spin"></div><p>Starting Rent2Swap server...</p></div></body>
</html>"""


class ReusableTCPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class BootstrapHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/health"):
            body = b'{"status":"starting"}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(LOADING_HTML)))
            self.end_headers()
            self.wfile.write(LOADING_HTML)

    def log_message(self, format, *args):
        pass


httpd = ReusableTCPServer((host, port), BootstrapHandler)


def handle_sig(signum, frame):
    proc = install_result.get("proc")
    if proc and proc.poll() is None:
        proc.terminate()
    sys.exit(0)


signal.signal(signal.SIGTERM, handle_sig)
signal.signal(signal.SIGINT, handle_sig)


def run_install():
    for attempt in range(2):
        proc = subprocess.Popen(["bash", os.path.join(app_dir, "ensure_python_deps.sh")])
        install_result["proc"] = proc
        rc = proc.wait()
        if rc == 0:
            install_result["rc"] = 0
            httpd.shutdown()
            return
        time.sleep(1)
    install_result["rc"] = 1
    httpd.shutdown()


installer = threading.Thread(target=run_install, daemon=True)
installer.start()
httpd.serve_forever()
httpd.server_close()

if install_result["rc"] != 0:
    sys.stderr.write("[Bootstrap Error] Failed to install Python dependencies.\n")
    sys.exit(1)

env = os.environ.copy()
existing_pp = env.get("PYTHONPATH", "")
env["PYTHONPATH"] = f"{pypkgs_dir}:{existing_pp}" if existing_pp else pypkgs_dir
env["PORT"] = port_str

os.execvpe(
    sys.executable,
    [
        sys.executable,
        "-m",
        "gunicorn",
        "--workers", "1",
        "--threads", "4",
        "--bind", f"{host}:{port}",
        "--timeout", "120",
        "--graceful-timeout", "10",
        "--access-logfile", "-",
        "--error-logfile", "-",
        "app:app",
    ],
    env,
)
PYEOF
