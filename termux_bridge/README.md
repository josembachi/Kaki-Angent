# Termux Bridge for PrivateAgent

Esta pasta contém um conjunto mínimo e funcional para ligar a app ao Termux e registrar todas as ações em segundo plano.

## Objetivo

- a app ou o agente envia comandos para uma fila
- o Termux executa esses comandos em background
- cada comando é registrado com timestamp, saída, código de erro e estado
- o resultado pode ser lido depois por outra parte da app ou por um script de inspeção

## Estrutura

- `termux_agent_service.py` — serviço principal em background
- `termux_queue.py` — envia comandos para a fila
- `termux_log_viewer.py` — lê os logs e imprime o histórico
- `start_service.sh` — launcher para iniciar o serviço

## Como usar no Termux

1. Abra o Termux
2. Cole o conteúdo desta pasta no diretório do Termux, por exemplo:

```bash
mkdir -p ~/.agent
cd ~/.agent
# copie os ficheiros aqui
```

3. Inicie o serviço:

```bash
bash start_service.sh
```

4. Envie um comando para a fila:

```bash
python termux_queue.py "echo 'hello from agent'"
```

5. Verifique o registo:

```bash
python termux_log_viewer.py
```

## Formato dos logs

Os logs são guardados em:

- `~/.agent/logs/commands.jsonl`
- `~/.agent/logs/activity.log`
- `~/.agent/results/`

Cada entrada contém:

- timestamp
- comando executado
- PID
- estado (success/failure)
- stdout
- stderr
- exit_code

## Como a app pode acionar o Termux

A forma mais simples e segura sem root é usar um diretório partilhado por armazenamento externo e a app escrever na fila via ADB ou via um ficheiro de troca.

Exemplo de filas:

- `/sdcard/PrivateAgent/termux_queue`
- ou `/sdcard/Android/data/com.termux/files/home/.agent/queue`

Se a app estiver em execução no mesmo dispositivo, a forma melhor é:

- a app escreve o comando em um ficheiro de fila acessível
- o serviço Termux lê esse ficheiro em loop
- o resultado é guardado em ficheiros de log para leitura posterior

## Exemplo de ADB

```bash
adb shell "mkdir -p /sdcard/PrivateAgent/termux_queue && echo 'echo hello from adb' > /sdcard/PrivateAgent/termux_queue/cmd_1.txt"
```

A partir do serviço Termux, a fila pode ser sincronizada com o diretório local.

## Agent Runtime no Termux

O servidor compatível em `~/termux-comand-center/server.py` expõe também:

- `POST /api/tasks` - cria e inicia uma tarefa controlada
- `GET /api/tasks` e `GET /api/tasks/<id>` - consulta tarefas
- `POST /api/tasks/<id>/cancel` - cancela a tarefa e os jobs associados
- `POST /api/tasks/<id>/approve` - aprova ou rejeita uma operação sensível
- `POST /api/jobs` - inicia uma operação em background
- `GET /api/jobs/<id>` - consulta um job
- `POST /api/jobs/<id>/cancel` - cancela um job e o seu grupo de processos
- `GET /api/events` - recebe eventos por SSE
- `POST /api/execute` - executa uma operação compatível e estruturada

## Importante

- esta integração foi desenhada para execução em background em Termux
- o comando é executado no ambiente do Termux e não fora dele
- os logs ficam persistentes e ficam disponíveis para análise

---

Se quiser, mais tarde posso transformar isto num bridge completo com a app Flutter, enviando comandos pela app e lendo o resultado via canal nativo ou ADB.
