#!/data/data/com.termux/files/usr/bin/bash

set -e

FILE="server.py"
BACKUP="server.py.backup-$(date +%Y%m%d-%H%M%S)"

if [ ! -f "$FILE" ]; then
    echo "❌ $FILE não encontrado."
    echo "Execute este script dentro de ~/termux-command-center"
    exit 1
fi

echo "📦 Criando backup..."
cp "$FILE" "$BACKUP"

python - <<'PY'
from pathlib import Path

file = Path("server.py")
text = file.read_text()

# ---------------------------------------------------------
# 1. Adicionar endpoint /api/execute
# ---------------------------------------------------------

marker = '    def do_DELETE(self):'

if '/api/execute' not in text:

    endpoint = r'''
    # =========================================================
    # TERMINAL WEB
    # =========================================================

    def execute_from_web(self, command):

        command = command.strip()

        if not command:
            return {
                "status": "error",
                "output": "Comando vazio."
            }

        # Usa a mesma proteção existente
        if is_dangerous(command):

            save_command(
                "Web Panel",
                "Terminal",
                command,
                command,
                "BLOCKED",
                "Comando bloqueado pela proteção."
            )

            return {
                "status": "blocked",
                "command": command,
                "output": "❌ Comando bloqueado pela proteção."
            }

        code, output = execute_command(command)

        status = (
            "SUCCESS"
            if code == 0
            else "ERROR"
        )

        save_command(
            "Web Panel",
            "Terminal",
            command,
            command,
            status,
            output
        )

        return {
            "status": status,
            "command": command,
            "return_code": code,
            "output": output
        }


'''

    text = text.replace(
        marker,
        endpoint + marker,
        1
    )

# ---------------------------------------------------------
# 2. Adicionar tratamento dentro do do_POST existente
# ---------------------------------------------------------

post_marker = '    def do_POST(self):'

if '/api/execute' not in text:

    raise SystemExit(
        "Não foi possível encontrar do_POST."
    )

# Procuramos o início do do_POST e adicionamos
# o endpoint logo depois dele.

pos = text.find(post_marker)

body_start = pos + len(post_marker)

web_handler = r'''

        # ==========================================
        # COMANDO ENVIADO PELO TERMINAL WEB
        # ==========================================

        if parsed.path == "/api/execute":

            try:

                length = int(
                    self.headers.get(
                        "Content-Length",
                        "0"
                    )
                )

                raw = self.rfile.read(length)

                data = json.loads(
                    raw.decode("utf-8")
                )

                command = data.get(
                    "command",
                    ""
                ).strip()

                result = self.execute_from_web(
                    command
                )

                self.send_json(result)

            except Exception as e:

                self.send_json({
                    "status": "error",
                    "message": str(e)
                }, 400)

            return

'''

# Só adiciona se ainda não houver o bloco
if 'parsed.path == "/api/execute"' not in text:
    text = (
        text[:body_start]
        + web_handler
        + text[body_start:]
    )

# ---------------------------------------------------------
# 3. Adicionar terminal à interface
# ---------------------------------------------------------

html_marker = '<div class="cards">'

terminal_html = r'''
<div class="panel">

    <div class="panel-header">
        🖥️ Terminal
    </div>

    <div style="padding:15px">

        <div style="
            display:flex;
            gap:10px;
            align-items:center;
        ">

            <span style="
                color:#3fb950;
                font-family:monospace;
                font-size:18px;
            ">$</span>

            <input
                id="command"
                class="search"
                autocomplete="off"
                autocapitalize="off"
                spellcheck="false"
                placeholder="Digite um comando..."
                onkeydown="commandKey(event)"
            >

            <button onclick="executeCommand()">
                EXECUTAR
            </button>

        </div>

        <div
            id="terminalOutput"
            class="output"
            style="
                margin-top:15px;
                min-height:120px;
            "
        >Pronto.</div>

    </div>

</div>

'''

if 'id="terminalOutput"' not in text:

    text = text.replace(
        html_marker,
        terminal_html + html_marker,
        1
    )

# ---------------------------------------------------------
# 4. Adicionar JavaScript
# ---------------------------------------------------------

js_marker = 'load();'

javascript = r'''
async function executeCommand() {

    const input =
        document.getElementById("command");

    const output =
        document.getElementById("terminalOutput");

    const command =
        input.value.trim();

    if (!command) {
        return;
    }

    output.textContent =
        "$ " + command +
        "\n\nExecutando...";

    try {

        const response = await fetch(
            "/api/execute",
            {
                method: "POST",

                headers: {
                    "Content-Type":
                        "application/json"
                },

                body: JSON.stringify({
                    command: command
                })
            }
        );

        const data =
            await response.json();

        if (data.status === "blocked") {

            output.textContent =
                "$ " + command +
                "\n\n" +
                data.output;

        } else if (data.status === "error") {

            output.textContent =
                "❌ " +
                (data.message || data.output);

        } else {

            output.textContent =
                "$ " + command +
                "\n\n" +
                (data.output || "(sem saída)");

        }

        input.value = "";

        load();

    } catch (error) {

        output.textContent =
            "❌ Erro de comunicação:\n" +
            error;

    }
}


function commandKey(event) {

    if (event.key === "Enter") {

        event.preventDefault();

        executeCommand();

    }

}

'''

if 'async function executeCommand()' not in text:

    text = text.replace(
        js_marker,
        javascript + "\n" + js_marker,
        1
    )

file.write_text(text)

print("OK")
PY

echo
echo "=========================================="
echo "   ✅ TERMINAL WEB ADICIONADO"
echo "=========================================="
echo
echo "Backup:"
echo "  $BACKUP"
echo
echo "Inicie o servidor:"
echo
echo "  python server.py"
echo
echo "Depois abra:"
echo
echo "  http://127.0.0.1:8765"
echo
