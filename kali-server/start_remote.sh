#!/usr/bin/env bash
# Kali Agent - Acesso remoto Kali via ngrok + servidor
# Mantém o runtime persistente e ngrok vivos, com auto-restart.
# Uso: ./start_remote.sh

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$DIR/.." && pwd)"
RUNTIME="$ROOT_DIR/termux_bridge/agent_runtime.py"
NGROK="$HOME/bin/ngrok"
PORT=8765

log() { echo "[$(date '+%H:%M:%S')] $*"; }

# ── 1. Servidor Python ────────────────────────────────
start_server() {
  if pgrep -f "python3 .*agent_runtime.py" >/dev/null 2>&1; then
    log "Kali Agent runtime já está a correr."
  else
    if [ -z "${KALI_SERVER_TOKEN:-}" ]; then
      log "ERRO: define KALI_SERVER_TOKEN antes de iniciar o servidor."
      return 1
    fi
    if ! python3 -c "import aiohttp" >/dev/null 2>&1; then
      log "ERRO: instala as dependências com: python3 -m pip install -r $ROOT_DIR/termux_bridge/requirements.txt"
      return 1
    fi
    log "A iniciar Kali Agent runtime em :$PORT..."
    AGENT_BIND_HOST=0.0.0.0 AGENT_PORT="$PORT" AGENT_HOME="$HOME/.kali-agent" \
      KALI_SERVER_TOKEN="$KALI_SERVER_TOKEN" \
      nohup python3 "$RUNTIME" >/tmp/kali-server.log 2>&1 &
    sleep 2
  fi
}

# ── 2. webhook/ngrok www ──────────────────────────────
start_ngrok() {
  if curl -sf -m 3 http://127.0.0.1:4040/api/tunnels >/dev/null 2>&1; then
    local url
    url=$(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null)
    if [ -n "$url" ]; then
      log "ngrok já online: $url"
      return 0
    fi
  fi

  log "A iniciar ngrok ($PORT)..."
  cd "$DIR"
  # --pooling-enabled contorna ERR_NGROK_334 quando o endpoint ficou marcado online.
  setsid nohup "$NGROK" http "$PORT" --pooling-enabled >/tmp/ngrok.log 2>&1 < /dev/null &
  disown
  sleep 6

  url=$(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null)
  if [ -n "$url" ]; then
    log "ngrok online: $url"
  else
    log "AVISO: ngrok não reportou URL ainda. Log:"
    tail -3 /tmp/ngrok.log
  fi
}

show_url() {
  echo
  echo "=============================================="
  echo "   Kali Agent — Kali Remoto (ngrok)"
  echo "=============================================="
  local url
  url=$(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null)
  if [ -n "$url" ]; then
    echo
    echo "  URL REMOTA:  $url"
    echo "  Mete esta URL na app:"
    echo "    Settings → Kali Linux Remote PC → Kali PC IP/URL"
    echo
  else
    echo "  ngrok ainda a iniciar..."
  fi
  echo "----------------------------------------------"
  echo "  Autenticação: configure um token novo no servidor e na app (Settings)."
  if [ -n "${KALI_SERVER_TOKEN:-}" ]; then
    echo "  KALI_SERVER_TOKEN está definido (valor oculto)."
  else
    echo "  AVISO: KALI_SERVER_TOKEN não está definido neste ambiente."
  fi
  echo

  # Loop de manutenção: restarta se ngrok morrer
  while true; do
    sleep 20
    if ! curl -sf -m 3 http://127.0.0.1:4040/api/tunnels >/dev/null 2>&1; then
      log "ngrok caiu — a reiniciar..."
      pkill -9 -f "bin/ngrok http" 2>/dev/null
      sleep 3
      cd "$DIR"
      setsid nohup "$NGROK" http "$PORT" --pooling-enabled >/tmp/ngrok.log 2>&1 < /dev/null &
      disown
      sleep 6
      url=$(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null)
      log "ngrok reiniciado: ${url:-'?'}"
    fi
    if ! pgrep -f "python3 .*agent_runtime.py" >/dev/null 2>&1; then
      log "Kali Agent runtime caiu — a reiniciar..."
      start_server
    fi
  done
}

if [ ! -f "$RUNTIME" ]; then
  log "ERRO: runtime não encontrado em $RUNTIME"
  exit 1
fi
start_server || exit 1
start_ngrok
show_url