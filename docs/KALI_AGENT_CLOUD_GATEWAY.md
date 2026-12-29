# Kali Agent cloud gateway

This gateway is isolated from PACA identity. It uses the existing Supabase project only as transport and durable task/event storage.

## Data model
- `kali_tasks`: one row per ChatGPT request, status and final result.
- `kali_events`: append-only ordered trace events with task and trace IDs.
- `kali_api_keys`: SHA-256 hashes only; separate ChatGPT and device roles.
- RLS is enabled and direct anon/authenticated access is revoked. Only the Edge Function's server key accesses these tables.

## Flow
1. ChatGPT Action calls `POST /tasks` with a command.
2. Termux runtime authenticates as `device` and calls `POST /claim`.
3. Runtime posts `TASK_STARTED`, progress/output events and a final `TASK_COMPLETED` or `TASK_FAILED` to `POST /tasks/{id}/events`.
4. ChatGPT reads `GET /tasks/{id}` and `GET /tasks/{id}/events`.
5. A task is only marked completed when the device reports `execution_confirmed: true` and `exit_code: 0`.

## API contract
Import `docs/kali-agent-openapi.yaml` as the Actions schema for a Custom GPT. Configure its API-key authentication using the `x-kali-agent-key` header. The ChatGPT key is distinct from the Termux device key.

## Important integration boundary
The gateway API and schema do not automatically connect this standard ChatGPT conversation to the device. The Edge Function must be deployed, the Termux runtime must run the cloud poller using the device key, and the OpenAPI Action must be added to the ChatGPT GPT that will control the agent. Never put a Supabase secret/service-role key in Android or Termux.
