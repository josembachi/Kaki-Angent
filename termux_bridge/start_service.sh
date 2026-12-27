#!/usr/bin/env bash
set -euo pipefail

AGENT_DIR="${AGENT_HOME:-$HOME/.kali-agent}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$AGENT_DIR"

if [[ "$SCRIPT_DIR/agent_runtime.py" != "$AGENT_DIR/agent_runtime.py" ]]; then
  cp "$SCRIPT_DIR/agent_runtime.py" "$AGENT_DIR/agent_runtime.py"
fi
if [[ "$SCRIPT_DIR/start_service.sh" != "$AGENT_DIR/start_service.sh" ]]; then
  cp "$SCRIPT_DIR/start_service.sh" "$AGENT_DIR/start_service.sh"
fi

if [[ -z "${KALI_SERVER_TOKEN:-}" ]]; then
  echo "Erro: define KALI_SERVER_TOKEN antes de iniciar."
  echo "Exemplo: export KALI_SERVER_TOKEN=\"$(python -c 'import secrets; print(secrets.token_urlsafe(32))')\""
  exit 1
fi
printf 'export KALI_SERVER_TOKEN=%q\n' "$KALI_SERVER_TOKEN" > "$AGENT_DIR/runtime.env"
chmod 600 "$AGENT_DIR/runtime.env"

if ! python -c "import aiohttp" >/dev/null 2>&1; then
  echo "A instalar dependência aiohttp..."
  python -m pip install --upgrade aiohttp
fi

PID_FILE="$AGENT_DIR/runtime.pid"
if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "Kali Agent runtime já está activo (PID $(cat "$PID_FILE"))."
  exit 0
fi

export AGENT_HOME="$AGENT_DIR"
nohup python "$AGENT_DIR/agent_runtime.py" \
  >> "$AGENT_DIR/runtime.log" 2>&1 &
echo $! > "$PID_FILE"
sleep 1
if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "Kali Agent runtime iniciado."
  echo "Host: ${AGENT_BIND_HOST:-127.0.0.1}  Porta: ${AGENT_PORT:-8765}"
  echo "SQLite: $AGENT_DIR/runtime.sqlite3"
  echo "Logs: $AGENT_DIR/runtime.log"
else
  echo "Falha ao iniciar. Últimas linhas do log:"
  tail -n 40 "$AGENT_DIR/runtime.log" || true
  exit 1
fi
