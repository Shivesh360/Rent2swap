#!/bin/bash
set -e

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYPKGS_DIR="/tmp/r2s_pypackages"
LOCK_DIR="/tmp/r2s_pypackages.lock"
PIP_PYZ="/tmp/pip.pyz"

verify_deps() {
    local target_dir="$1"
    PYTHONPATH="${target_dir}" python3 -c "import flask, flask_wtf, werkzeug.serving, psycopg2, dotenv, PIL, gunicorn" 2>/dev/null
}

# Fast path: already installed in /tmp/r2s_pypackages or system Python
if verify_deps "${PYPKGS_DIR}" || python3 -c "import flask, flask_wtf, werkzeug.serving, psycopg2, dotenv, PIL, gunicorn" 2>/dev/null; then
    exit 0
fi

# Serialize concurrent postinstall / dev invocations (with stale-lock recovery)
WAIT_COUNT=0
while ! mkdir "${LOCK_DIR}" 2>/dev/null; do
    WAIT_COUNT=$((WAIT_COUNT + 1))
    if [ "${WAIT_COUNT}" -gt 120 ]; then
        rm -rf "${LOCK_DIR}"
        break
    fi
    sleep 0.25
done
trap 'rm -rf "${LOCK_DIR}"' EXIT

# Re-check after acquiring lock in case another process just finished
if verify_deps "${PYPKGS_DIR}"; then
    exit 0
fi

echo "[Setup] Installing Python dependencies..."
STAGE_DIR="/tmp/r2s_pypackages.tmp.$$"
rm -rf /tmp/r2s_pypackages.tmp.* "${STAGE_DIR}"
mkdir -p "${STAGE_DIR}"

if python3 -m pip --version >/dev/null 2>&1; then
    PIP_CMD=(python3 -m pip)
else
    if [ ! -s "${PIP_PYZ}" ]; then
        curl -fsSL --retry 3 --retry-delay 1 --connect-timeout 10 --max-time 30 \
            https://bootstrap.pypa.io/pip/pip.pyz -o "${PIP_PYZ}.tmp"
        chmod a+r "${PIP_PYZ}.tmp"
        mv "${PIP_PYZ}.tmp" "${PIP_PYZ}"
    fi
    PIP_CMD=(python3 "${PIP_PYZ}")
fi

"${PIP_CMD[@]}" install \
    --target "${STAGE_DIR}" \
    --prefer-binary \
    --no-cache-dir \
    --no-compile \
    --disable-pip-version-check \
    --root-user-action=ignore \
    -q \
    -r "${APP_DIR}/requirements.txt"

if ! verify_deps "${STAGE_DIR}"; then
    rm -rf "${STAGE_DIR}"
    echo "[Setup Error] Python dependency verification failed after install." >&2
    exit 1
fi

chmod -R a+rX "${STAGE_DIR}" 2>/dev/null || true
rm -rf "${PYPKGS_DIR}"
mv "${STAGE_DIR}" "${PYPKGS_DIR}"
echo "[Setup] Python dependencies ready."

