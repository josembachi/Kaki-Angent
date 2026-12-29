#!/usr/bin/env python3
"""Cloud bridge: claims ChatGPT tasks, runs them through the local Termux runtime,
and streams execution events/results back to the authenticated gateway.

Required environment:
  KALI_CLOUD_URL   e.g. https://<project>.supabase.co/functions/v1/kali-agent-gateway
  KALI_CLOUD_TOKEN device-role key (never the ChatGPT key)
  KALI_SERVER_TOKEN same local token used by the app's Termux bridge
"""
from __future__ import annotations

import asyncio
import os
import re
import socket
from typing import Any

import aiohttp

CLOUD_URL = os.environ.get("KALI_CLOUD_URL", "").rstrip("/")
CLOUD_TOKEN = os.environ.get("KALI_CLOUD_TOKEN", "")
LOCAL_URL = os.environ.get("KALI_LOCAL_URL", "http://127.0.0.1:8765").rstrip("/")
LOCAL_TOKEN = os.environ.get("KALI_SERVER_TOKEN", "")
DEVICE_ID = os.environ.get("KALI_DEVICE_ID", socket.gethostname())[:128]
POLL_SECONDS = max(1, int(os.environ.get("KALI_CLOUD_POLL_SECONDS", "2")))

def redact(value: Any) -> str:
    text = str(value or "")
    text = re.sub(r"(?i)(authorization\s*[:=]\s*bearer\s+)\S+", r"\1[REDACTED]", text)
    text = re.sub(r"(?i)(api[_-]?key|access[_-]?token|refresh[_-]?token|password|secret)(\s*[:=]\s*)[^\s,;]+", r"\1\2[REDACTED]", text)
    text = re.sub(r"\b(kali_(?:chatgpt|device)_[A-Za-z0-9_-]{20,})\b", "[REDACTED_TOKEN]", text)
    return text[:12000]

class CloudBridge:
    def __init__(self) -> None:
        self.cloud_headers = {"x-kali-agent-key": CLOUD_TOKEN, "content-type": "application/json"}
        self.local_headers = {"X-Auth-Token": LOCAL_TOKEN, "content-type": "application/json"}

    async def request(self, session: aiohttp.ClientSession, base: str, path: str,
                      headers: dict[str, str], method: str = "GET",
                      payload: dict[str, Any] | None = None) -> tuple[int, Any]:
        async with session.request(method, base + path, headers=headers, json=payload) as response:
            try:
                data = await response.json()
            except Exception:
                data = {"raw": (await response.text())[:2000]}
            return response.status, data

    async def cloud_event(self, session: aiohttp.ClientSession, task_id: str,
                          event_type: str, status: str, payload: dict[str, Any]) -> None:
        clean = dict(payload)
        for key in ("stdout", "stderr", "output", "message", "error"):
            if key in clean:
                clean[key] = redact(clean[key])
        code, data = await self.request(session, CLOUD_URL, f"/tasks/{task_id}/events",
            self.cloud_headers, "POST", {
                "event_type": event_type, "component": "TERMUX_RUNTIME",
                "status": status, "payload": clean,
            })
        if code >= 300:
            raise RuntimeError(f"Gateway event rejected (HTTP {code}): {data}")

    async def execute_claimed(self, session: aiohttp.ClientSession, task: dict[str, Any]) -> None:
        cloud_id = str(task["id"])
        command = str(task["command"])
        trace_id = str(task.get("trace_id") or "")
        await self.cloud_event(session, cloud_id, "TASK_RECEIVED_BY_RUNTIME", "RECEIVED",
                               {"trace_id": trace_id, "device_id": DEVICE_ID})
        code, created = await self.request(session, LOCAL_URL, "/api/jobs",
            self.local_headers, "POST", {"command": command, "trace_id": trace_id})
        if code != 202 or not created.get("id"):
            await self.cloud_event(session, cloud_id, "TASK_FAILED", "FAILED",
                {"error": f"Local runtime rejected task (HTTP {code}): {created}"})
            return

        local_id = str(created["id"])
        await self.cloud_event(session, cloud_id, "TASK_FORWARDED_TO_LOCAL_QUEUE", "QUEUED",
                               {"local_job_id": local_id})
        last_event_id = 0
        started_reported = False
        while True:
            # Check whether ChatGPT requested cancellation in the cloud queue.
            cloud_status_code, cloud_status = await self.request(
                session, CLOUD_URL, f"/tasks/{cloud_id}", self.cloud_headers)
            cloud_task = cloud_status.get("task") if isinstance(cloud_status, dict) else None
            if cloud_status_code == 200 and cloud_task and cloud_task.get("status") == "cancelled":
                await self.request(session, LOCAL_URL, f"/api/jobs/{local_id}/cancel",
                    self.local_headers, "POST", {})
                await self.cloud_event(session, cloud_id, "TASK_INTERRUPTED", "CANCELLED",
                    {"local_job_id": local_id, "reason": "Cancelamento solicitado através do ChatGPT."})
                return

            code, job = await self.request(session, LOCAL_URL, f"/api/jobs/{local_id}",
                self.local_headers)
            if code != 200:
                await self.cloud_event(session, cloud_id, "TASK_FAILED", "FAILED",
                    {"error": f"Could not read local job (HTTP {code}): {job}"})
                return
            state = str(job.get("status", "unknown")).lower()
            if state == "running" and not started_reported:
                await self.cloud_event(session, cloud_id, "TASK_STARTED", "RUNNING",
                                       {"local_job_id": local_id})
                started_reported = True

            ev_code, events = await self.request(session, LOCAL_URL,
                f"/api/jobs/{local_id}/events", self.local_headers)
            if ev_code == 200 and isinstance(events, list):
                for event in events:
                    event_id = int(event.get("id", 0))
                    if event_id <= last_event_id:
                        continue
                    last_event_id = max(last_event_id, event_id)
                    kind = str(event.get("type", ""))
                    if kind == "output":
                        payload = event.get("payload") if isinstance(event.get("payload"), dict) else {}
                        await self.cloud_event(session, cloud_id, "TASK_OUTPUT", "STREAMING", {
                            "stream": payload.get("stream", "stdout"),
                            "output": redact(event.get("message", "")),
                            "local_event_id": event_id,
                        })
            if state in ("completed", "failed", "cancelled", "interrupted"):
                exit_code = job.get("exit_code")
                stdout = redact(job.get("stdout", ""))
                stderr = redact(job.get("stderr", ""))
                if state == "completed" and exit_code == 0:
                    await self.cloud_event(session, cloud_id, "TASK_COMPLETED", "SUCCESS", {
                        "execution_confirmed": True, "exit_code": 0,
                        "stdout": stdout, "stderr": stderr, "local_job_id": local_id,
                    })
                else:
                    await self.cloud_event(session, cloud_id,
                        "TASK_INTERRUPTED" if state in ("cancelled", "interrupted") else "TASK_FAILED",
                        state.upper(), {"execution_confirmed": state == "completed",
                        "exit_code": exit_code, "stdout": stdout, "stderr": stderr,
                        "error": job.get("error") or f"Local task ended with status={state}",
                        "local_job_id": local_id})
                return
            await asyncio.sleep(POLL_SECONDS)

    async def run(self) -> None:
        timeout = aiohttp.ClientTimeout(total=35, connect=10, sock_read=30)
        async with aiohttp.ClientSession(timeout=timeout) as session:
            while True:
                try:
                    code, result = await self.request(session, CLOUD_URL, "/claim",
                        self.cloud_headers, "POST", {"device_id": DEVICE_ID})
                    task = result.get("task") if isinstance(result, dict) else None
                    if code == 200 and task:
                        await self.execute_claimed(session, task)
                    elif code >= 300:
                        print(f"[cloud-bridge] claim HTTP {code}: {result}", flush=True)
                        await asyncio.sleep(5)
                    else:
                        await asyncio.sleep(POLL_SECONDS)
                except asyncio.CancelledError:
                    raise
                except Exception as error:
                    print(f"[cloud-bridge] {type(error).__name__}: {redact(error)}", flush=True)
                    await asyncio.sleep(5)

async def main() -> None:
    missing = [name for name, value in (
        ("KALI_CLOUD_URL", CLOUD_URL), ("KALI_CLOUD_TOKEN", CLOUD_TOKEN),
        ("KALI_SERVER_TOKEN", LOCAL_TOKEN)) if not value]
    if missing:
        raise SystemExit("Missing required environment: " + ", ".join(missing))
    await CloudBridge().run()

if __name__ == "__main__":
    asyncio.run(main())
