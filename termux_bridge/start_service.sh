#!/usr/bin/env bash
set -euo pipefail

AGENT_DIR="${AGENT_HOME:-$HOME/.kali-agent}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$AGENT_DIR"

for file in agent_runtime.py cloud_poller.py start_service.sh; do
  if [[ -f "$SCRIPT_DIR/$file" && "$SCRIPT_DIR/$file" != "$AGENT_DIR/$file" ]]; then
    cp "$SCRIPT_DIR/$file" "$AGENT_DIR/$file"
  fi
done

# Restore the protected runtime configuration when the script is started again.
if [[ -f "$AGENT_DIR/runtime.env" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$AGENT_DIR/runtime.env"
  set +a
fi

if [[ -z "${KALI_SERVER_TOKEN:-}" ]]; then
  echo "Erro: define KALI_SERVER_TOKEN antes de iniciar."
  echo 'Exemplo: export KALI_SERVER_TOKEN="$(python -c '\''import secrets; print(secrets.token_urlsafe(32))'\'')"'
  exit 1
fi

{
  printf 'export KALI_SERVER_TOKEN=%q\n' "$KALI_SERVER_TOKEN"
  if [[ -n "${KALI_CLOUD_URL:-}" ]]; then
    printf 'export KALI_CLOUD_URL=%q\n' "$KALI_CLOUD_URL"
  fi
  if [[ -n "${KALI_CLOUD_TOKEN:-}" ]]; then
    printf 'export KALI_CLOUD_TOKEN=%q\n' "$KALI_CLOUD_TOKEN"
  fi
  if [[ -n "${KALI_DEVICE_ID:-}" ]]; then
    printf 'export KALI_DEVICE_ID=%q\n' "$KALI_DEVICE_ID"
  fi
} > "$AGENT_DIR/runtime.env"
chmod 600 "$AGENT_DIR/runtime.env"

if ! python -c "import aiohttp" >/dev/null 2>&1; then
  echo "A instalar dependência aiohttp..."
  python -m pip install --upgrade aiohttp
fi

start_cloud_poller() {
  if [[ -z "${KALI_CLOUD_URL:-}" || -z "${KALI_CLOUD_TOKEN:-}" ]]; then
    echo "Cloud bridge não configurada; runtime local mantém-se activo."
    return 0
  fi
  local cloud_pid="$AGENT_DIR/cloud_poller.pid"
  if [[ -f "$cloud_pid" ]] && kill -0 "$(cat "$cloud_pid")" 2>/dev/null; then
    echo "Cloud bridge já está activa (PID $(cat "$cloud_pid"))."
    return 0
  fi
  nohup python "$AGENT_DIR/cloud_poller.py" >> "$AGENT_DIR/cloud_poller.log" 2>&1 &
  echo $! > "$cloud_pid"
  sleep 1
  if kill -0 "$(cat "$cloud_pid")" 2>/dev/null; then
    echo "Cloud bridge iniciada (PID $(cat "$cloud_pid"))."
  else
    echo "Falha ao iniciar cloud bridge. Consulta $AGENT_DIR/cloud_poller.log"
  fi
}

PID_FILE="$AGENT_DIR/runtime.pid"
if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "Kali Agent runtime já está activo (PID $(cat "$PID_FILE"))."
  start_cloud_poller
  exit 0
fi

export AGENT_HOME="$AGENT_DIR"
nohup python "$AGENT_DIR/agent_runtime.py" >> "$AGENT_DIR/runtime.log" 2>&1 &
echo $! > "$PID_FILE"
sleep 1
if kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
  echo "Kali Agent runtime iniciado."
  echo "Host: ${AGENT_BIND_HOST:-127.0.0.1}  Porta: ${AGENT_PORT:-8765}"
  echo "SQLite: $AGENT_DIR/runtime.sqlite3"
  echo "Logs: $AGENT_DIR/runtime.log"
  start_cloud_poller
else
  echo "Falha ao iniciar. Últimas linhas do log:"
  tail -n 40 "$AGENT_DIR/runtime.log" || true
  exit 1
fi
