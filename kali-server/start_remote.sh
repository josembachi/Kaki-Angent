#!/usr/bin/env bash
# PrivateAgent - Acesso remoto Kali via ngrok + servidor
# Mantém server.py e ngrok vivos, com auto-restart.
# Uso: ./start_remote.sh

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NGROK="$HOME/bin/ngrok"
PORT=8765

log() { echo "[$(date '+%H:%M:%S')] $*"; }

# ── 1. Servidor Python ────────────────────────────────
start_server() {
  if pgrep -f "python3 server.py" >/dev/null 2>&1; then
    log "server.py já a correr."
  else
    log "A iniciar server.py em :$PORT..."
    cd "$DIR"
    nohup python3 server.py >/tmp/kali-server.log 2>&1 &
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
  echo "   PrivateAgent — Kali Remoto (ngrok)"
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
  echo "  Token:   kali-pa-9b01-c0de"
  echo "  Teste:   curl -X POST $url/api/run -H 'X-Auth-Token: kali-pa-9b01-c0de' -d '{\"command\":\"whoami\"}'"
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
    if ! pgrep -f "python3 server.py" >/dev/null 2>&1; then
      log "server.py caiu — a reiniciar..."
      start_server
    fi
  done
}

start_server
start_ngrok
show_url