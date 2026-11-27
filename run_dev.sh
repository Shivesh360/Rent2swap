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

# Detect optional Gunicorn flags cleanly across versions
GUNICORN_FLAGS=(
    --workers 1
    --threads 4
    --bind "${HOST}:${PORT}"
    --reuse-port
    --timeout 120
    --graceful-timeout 10
    --access-logfile -
    --error-logfile -
)

# Fast path: dependencies already available (warm start or pre-installed)
if python3 -c "import flask, flask_wtf, werkzeug.serving, psycopg2, dotenv, PIL, gunicorn" 2>/dev/null; then
    if python3 -m gunicorn --help 2>/dev/null | grep -q -- "--no-control-socket"; then
        GUNICORN_FLAGS+=(--no-control-socket)
    fi
    exec python3 -m gunicorn "${GUNICORN_FLAGS[@]}" app:app
fi

# Cold-boot path: bind PORT immediately so the runtime health check succeeds
# while ensure_python_deps.sh installs packages (~8s), then exec into Gunicorn.
exec python3 - "${APP_DIR}" "${HOST}" "${PORT}" "${PYPKGS_DIR}" <<'PYEOF'
import http.server
import os
import signal
import socket
import socketserver
import subprocess
import sys
import threading
import time

app_dir, host, port_str, pypkgs_dir = sys.argv[1:5]
port = int(port_str)
install_result = {"rc": None, "proc": None}
install_done = threading.Event()
stop_requested = threading.Event()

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

    def server_bind(self):
        if hasattr(socket, "SO_REUSEPORT"):
            try:
                self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            except OSError:
                pass
        super().server_bind()


class BootstrapHandler(http.server.BaseHTTPRequestHandler):
    def _respond(self, send_body=True):
        if self.path.startswith("/health"):
            body = b'{"status":"starting"}'
            ctype = "application/json"
        else:
            body = LOADING_HTML
            ctype = "text/html; charset=utf-8"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if send_body:
            self.wfile.write(body)

    def do_GET(self):
        self._respond(send_body=True)

    def do_HEAD(self):
        self._respond(send_body=False)

    def do_OPTIONS(self):
        self._respond(send_body=False)

    def do_POST(self):
        self._respond(send_body=True)

    def log_message(self, format, *args):
        pass


httpd = ReusableTCPServer((host, port), BootstrapHandler)
httpd.timeout = 0.25


def handle_sig(signum, frame):
    stop_requested.set()
    install_done.set()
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
            install_done.set()
            return
        if stop_requested.is_set():
            break
        time.sleep(1)
    install_result["rc"] = 1
    install_done.set()


print(f"[Bootstrap] Listening on http://{host}:{port} while preparing Python environment...", flush=True)
installer = threading.Thread(target=run_install, daemon=True)
installer.start()

while not install_done.is_set():
    httpd.handle_request()

httpd.server_close()

if stop_requested.is_set():
    sys.exit(0)

if install_result["rc"] != 0:
    sys.stderr.write("[Bootstrap Error] Failed to install Python dependencies.\n")
    sys.exit(1)

env = os.environ.copy()
existing_pp = env.get("PYTHONPATH", "")
env["PYTHONPATH"] = f"{pypkgs_dir}:{existing_pp}" if existing_pp else pypkgs_dir
env["PORT"] = port_str

cmd = [
    sys.executable,
    "-m",
    "gunicorn",
    "--workers", "1",
    "--threads", "4",
    "--bind", f"{host}:{port}",
    "--reuse-port",
    "--timeout", "120",
    "--graceful-timeout", "10",
    "--access-logfile", "-",
    "--error-logfile", "-",
]

try:
    help_out = subprocess.check_output(
        [sys.executable, "-m", "gunicorn", "--help"],
        env=env,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=5,
    )
    if "--no-control-socket" in help_out:
        cmd.append("--no-control-socket")
except Exception:
    pass

cmd.append("app:app")
os.execvpe(sys.executable, cmd, env)
PYEOF
