#!/data/data/com.termux/files/usr/bin/bash

set -e

FILE="server.py"

if [ ! -f "$FILE" ]; then
    echo "❌ server.py não encontrado."
    exit 1
fi

cp "$FILE" "$FILE.backup-$(date +%Y%m%d-%H%M%S)"

python - <<'PY'
from pathlib import Path

p = Path("server.py")
s = p.read_text()

# ==========================================================
# TERMINAL HTML
# ==========================================================

if 'id="terminalOutput"' not in s:

    html = r'''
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

    marker = '<div class="cards">'

    if marker not in s:
        raise SystemExit(
            "❌ Não encontrei o local da interface."
        )

    s = s.replace(
        marker,
        html + marker,
        1
    )

# ==========================================================
# JAVASCRIPT
# ==========================================================

if 'async function executeCommand()' not in s:

    js = r'''
async function executeCommand() {

    const input =
        document.getElementById("command");

    const output =
        document.getElementById("terminalOutput");

    const command =
        input.value.trim();

    if (!command) return;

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
                "\n\n❌ " +
                data.output;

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
            "❌ Erro:\n" + error;

    }
}


function commandKey(event) {

    if (event.key === "Enter") {

        event.preventDefault();

        executeCommand();

    }

}

'''

    marker = 'load();'

    if marker not in s:
        raise SystemExit(
            "❌ Não encontrei o JavaScript."
        )

    s = s.replace(
        marker,
        js + "\n" + marker,
        1
    )

# ==========================================================
# ENDPOINT /api/execute
# ==========================================================

if 'parsed.path == "/api/execute"' not in s:

    marker = '    def do_POST(self):'

    if marker not in s:
        raise SystemExit(
            "❌ Não encontrei do_POST()."
        )

    endpoint = r'''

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

                if not command:

                    self.send_json({
                        "status": "error",
                        "output": "Comando vazio."
                    })

                    return

                if is_dangerous(command):

                    save_command(
                        "Web Panel",
                        "Terminal",
                        command,
                        command,
                        "BLOCKED",
                        "Comando bloqueado."
                    )

                    self.send_json({
                        "status": "blocked",
                        "command": command,
                        "output":
                            "❌ Comando bloqueado."
                    })

                    return

                code, output = execute_command(
                    command
                )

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

                self.send_json({
                    "status": status,
                    "command": command,
                    "return_code": code,
                    "output": output
                })

            except Exception as e:

                self.send_json({
                    "status": "error",
                    "message": str(e)
                }, 400)

            return

'''

    s = s.replace(
        marker,
        marker + endpoint,
        1
    )

p.write_text(s)

print("✅ Terminal web adicionado.")
PY

echo
echo "======================================"
echo "✅ CORREÇÃO CONCLUÍDA"
echo "======================================"
echo
echo "Agora reinicie o servidor:"
echo
echo "    python server.py"
echo
