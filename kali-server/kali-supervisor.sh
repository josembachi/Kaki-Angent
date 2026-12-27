#!/usr/bin/env bash
# PrivateAgent - Supervisor "eterno" do acesso remoto Kali.
# Garante que server.py + ngrok estão SEMPRE a escuta:
#  - arranca no boot (cron @reboot) mesmo sem login
#  - reinicia automaticamente qualquer processo que morra
#  - re-estabelece o túnel ngrok se a rede cair/voltar
#  - usa a URL fixa reservada (umbrella-fancied-blast.ngrok-free.dev)
# Uso: ./kali-supervisor.sh
#      (deve ficar em execução; o @reboot e o systemd --user tratam disso)

set -u
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NGROK="$HOME/bin/ngrok"
PORT=8765
FIXED_URL="https://umbrella-fancied-blast.ngrok-free.dev"
TOKEN="kali-pa-9b01-c0de"
LOCK=/tmp/privateagent-supervisor.lock

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> /tmp/privateagent-supervisor.log; echo "[$(date '+%H:%M:%S')] $*"; }

# Mantém apenas UMA instância do supervisor (cron @reboot + systemd podem arrancar juntos).
if [ -e "$LOCK" ]; then
  OTHER=$(cat "$LOCK" 2>/dev/null)
  if kill -0 "$OTHER" 2>/dev/null; then
    log "Já existe supervisor (pid $OTHER). A sair."
    exit 0
  fi
  log "Lock órfão (pid $OTHER já não existe). A assumir."
fi
echo $$ > "$LOCK"
trap 'rm -f "$LOCK"' EXIT

# No boot, a rede pode demorar a ficar pronta. Esperamos um pouco antes do 1º ciclo.
sleep 15

# ── A: servidor Python ────────────────────────────────
start_server() {
  if pgrep -f "python3 server.py" >/dev/null 2>&1; then
    return 0
  fi
  log "A arrancar server.py em :$PORT ..."
  cd "$DIR"
  nohup python3 server.py >>/tmp/kali-server.log 2>&1 &
  sleep 2
  if pgrep -f "python3 server.py" >/dev/null 2>&1; then
    log "server.py OK (pid $(pgrep -f 'python3 server.py' | head -1))"
  else
    log "FALHA ao arrancar server.py — a tentar de novo em 5s."
  fi
}

# ── B: túnel ngrok com URL fixa ───────────────────────
tunnel_live() {
  local url
  url=$(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels 2>/dev/null | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null)
  [ -n "$url" ]
}

start_ngrok() {
  if tunnel_live; then
    return 0
  fi
  log "A (re)arrancar ngrok → $FIXED_URL ..."
  pkill -9 -f "bin/ngrok http" 2>/dev/null
  sleep 2
  cd "$DIR"
  setsid nohup "$NGROK" http "$PORT" --url="$FIXED_URL" >>/tmp/ngrok.log 2>&1 < /dev/null &
  disown
  # espera ativa até o túnel estar no ar (até ~60s)
  for _ in $(seq 1 10); do
    sleep 3
    if tunnel_live; then
      log "ngrok online: $(curl -sf -m 3 http://127.0.0.1:4040/api/tunnels | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[\"tunnels\"][0][\"public_url\"])' 2>/dev/null)"
      return 0
    fi
  done
  log "ngrok ainda sem URL — o ciclo seguinte volta a tentar."
  tail -3 /tmp/ngrok.log >>/tmp/privateagent-supervisor.log
}

# ── C: ciclo de manutenção (nunca termina) ────────────
log "Supervisor iniciado (pid $$). Fixando servidor+ngrok a :$PORT/$FIXED_URL"

FAILS=0
while true; do
  start_server
  start_ngrok

  if ! tunnel_live || ! pgrep -f "python3 server.py" >/dev/null 2>&1; then
    FAILS=$((FAILS+1))
    if [ $FAILS -ge 3 ]; then
      log "3 falhas seguidas — a reiniciar tudo do zero."
      pkill -9 -f "bin/ngrok http" 2>/dev/null
      pkill -9 -f "python3 server.py" 2>/dev/null
      sleep 3
      FAILS=0
    fi
  else
    FAILS=0
  fi

  sleep 15
done