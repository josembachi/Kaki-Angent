# Kali Agent — ChatGPT MCP connection

## MCP endpoint

`https://dwspsebcawhlzefulzco.supabase.co/functions/v1/kali-agent-gateway/mcp`

Transport: MCP Streamable HTTP (JSON-RPC POST).

Authentication: custom HTTP header `x-kali-agent-key` using the ChatGPT-role key. Do not use the device key here.

The gateway validates the key hash against `public.kali_api_keys`; it does not expose the Supabase service-role key to the client. The function's platform JWT check is disabled because the gateway performs its own API-key authentication.

## Tools exposed

- `inspect_agent`
- `execute_task`
- `list_recent_tasks`
- `get_task_status`
- `get_execution_trace`
- `get_live_output`
- `cancel_task`

Destructive commands are rejected unless the tool call explicitly carries `confirmed_by_user=true`. The runtime remains the execution authority. A task is marked completed only after the device reports a confirmed exit code of zero.

## Termux cloud bridge

The local runtime remains on loopback and keeps its existing `KALI_SERVER_TOKEN`. The cloud bridge uses a separate device-role key.

Download the poller to `~/.kali-agent/cloud_poller.py`, then add these variables to `~/.kali-agent/runtime.env`:

- `KALI_CLOUD_URL=https://dwspsebcawhlzefulzco.supabase.co/functions/v1/kali-agent-gateway`
- `KALI_CLOUD_TOKEN=<device-role key>`
- `KALI_DEVICE_ID=redmi-a5`

Start the poller with Python in the background. Do not replace or print the existing local runtime token.

## Limitations

The MCP endpoint is deployed, but end-to-end device execution is not confirmed until the Termux poller is running and a test task returns its events and exit code. Custom MCP app availability is controlled by the ChatGPT account plan and is configured from ChatGPT on the web, not from the Android app.
