# Kali Agent Runtime (Termux / Kali Linux)

Runtime persistente para tarefas em background, com SQLite, API HTTP e eventos WebSocket.

## Requisitos

- Python 3.10+
- `aiohttp` (`python -m pip install aiohttp`)
- Token de autenticação definido por variável de ambiente.

## Instalação no Termux

A partir da raiz do repositório:

```bash
mkdir -p "$HOME/.kali-agent"
cp termux_bridge/agent_runtime.py "$HOME/.kali-agent/"
export KALI_SERVER_TOKEN="$(python -c 'import secrets; print(secrets.token_urlsafe(32))')"
bash termux_bridge/start_service.sh
bash termux_bridge/install_boot.sh
```

O token deve ser configurado também no cliente, no campo **Termux Agent Runtime** das definições. Não o coloques no repositório nem em logs. O script guarda-o em `~/.kali-agent/runtime.env` com permissões restritas para permitir o arranque automático.

Por omissão, o serviço escuta apenas em `127.0.0.1:8765`. Para acesso remoto, configura explicitamente `AGENT_BIND_HOST` numa rede de confiança e usa um túnel TLS. Não exponhas directamente a porta à Internet.

## API

Todas as rotas, excepto `GET /health`, exigem o cabeçalho `X-Auth-Token`.

| Método | Rota | Função |
|---|---|---|
| `POST` | `/api/jobs` | Criar tarefa em background |
| `GET` | `/api/jobs` | Listar tarefas |
| `GET` | `/api/jobs/{id}` | Consultar tarefa |
| `POST` | `/api/jobs/{id}/cancel` | Pedir cancelamento |
| `GET` | `/api/jobs/{id}/events` | Consultar histórico de eventos |
| `GET` | `/ws/events` | Eventos em tempo real por WebSocket |
| `GET` | `/health` | Estado básico do runtime |

Exemplo de criação:

```bash
curl -X POST http://127.0.0.1:8765/api/jobs \
  -H "X-Auth-Token: $KALI_SERVER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"command":"python --version"}'
```

A resposta contém um `id`. Consulta o estado com `GET /api/jobs/{id}` ou acompanha os eventos em `/ws/events`.

## Persistência e recuperação

- A fila e os resultados ficam em `~/.kali-agent/runtime.sqlite3`.
- WAL e `busy_timeout` estão activos.
- Tarefas ainda na fila são recuperadas e retomadas quando o servidor reinicia.
- Tarefas que estavam a executar são marcadas como `interrupted`. Não são repetidas automaticamente, porque um comando pode ter produzido efeitos antes da interrupção.
- Os eventos ficam persistidos e podem ser consultados depois de uma reconexão WebSocket.

## Limites configuráveis

- `AGENT_BIND_HOST`: por omissão `127.0.0.1`.
- `AGENT_PORT`: por omissão `8765`.
- `AGENT_COMMAND_TIMEOUT`: por omissão 1800 segundos.
- `AGENT_MAX_OUTPUT`: limite de saída guardada.
- `AGENT_WORKERS`: 1 a 8 trabalhadores.

## Nota de integração

Este runtime fornece a infraestrutura do servidor. A integração dos serviços Flutter (`AgentJobManager`, `AgentTaskDatabase` e `AgentRealtimeChannel`) com os ecrãs e com os bridges existentes é uma etapa separada e tem de ser validada no Android real.
