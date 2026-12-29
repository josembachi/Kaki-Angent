#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
AGENT_DIR="${AGENT_HOME:-$HOME/.kali-agent}"
BOOT_DIR="$HOME/.termux/boot"

mkdir -p "$AGENT_DIR" "$BOOT_DIR"
cp "$SCRIPT_DIR/agent_runtime.py" "$AGENT_DIR/agent_runtime.py"
cp "$SCRIPT_DIR/start_service.sh" "$AGENT_DIR/start_service.sh"

cat > "$BOOT_DIR/01-kali-agent-runtime" <<'BOOT'
#!/data/data/com.termux/files/usr/bin/bash
sleep 5
AGENT_DIR="$HOME/.kali-agent"
if [[ -f "$AGENT_DIR/runtime.env" ]]; then
  source "$AGENT_DIR/runtime.env"
fi
bash "$AGENT_DIR/start_service.sh" >> "$AGENT_DIR/boot.log" 2>&1
BOOT
chmod 700 "$BOOT_DIR/01-kali-agent-runtime"
echo "Arranque automático instalado em $BOOT_DIR/01-kali-agent-runtime"
echo "Instala também a aplicação Termux:Boot e abre-a uma vez."
echo "O token é lido de $AGENT_DIR/runtime.env (permissões 600)."
