#!/usr/bin/env python3
"""Persistent Termux/Kali Agent runtime: SQLite jobs, REST API and WebSocket events.

Install: python -m pip install aiohttp
Run: KALI_SERVER_TOKEN='your-long-random-token' python agent_runtime.py
The server binds to loopback by default. Set AGENT_BIND_HOST only when remote
access is intentional and protected by a trusted network/TLS tunnel.
"""
from __future__ import annotations

import asyncio
import hmac
from contextlib import contextmanager
import json
import os
import signal
import sqlite3
import time
import uuid
from pathlib import Path
from typing import Any

from aiohttp import web, WSMsgType

ROOT = Path(os.environ.get("AGENT_HOME", str(Path.home() / ".kali-agent")))
ROOT.mkdir(parents=True, exist_ok=True)
DB_PATH = ROOT / "runtime.sqlite3"
TOKEN = os.environ.get("KALI_SERVER_TOKEN", "")
HOST = os.environ.get("AGENT_BIND_HOST", "127.0.0.1")
PORT = int(os.environ.get("AGENT_PORT", "8765"))
COMMAND_TIMEOUT = int(os.environ.get("AGENT_COMMAND_TIMEOUT", "1800"))
MAX_OUTPUT = int(os.environ.get("AGENT_MAX_OUTPUT", "200000"))
WORKERS = max(1, min(int(os.environ.get("AGENT_WORKERS", "2")), 8))

def connect_db() -> sqlite3.Connection:
    db = sqlite3.connect(DB_PATH, timeout=15)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA busy_timeout=15000")
    return db

@contextmanager
def db_session():
    db = connect_db()
    try:
        yield db
        db.commit()
    except Exception:
        db.rollback()
        raise
    finally:
        db.close()

def init_db() -> None:
    with db_session() as db:
        db.executescript("""
        CREATE TABLE IF NOT EXISTS jobs (
          id TEXT PRIMARY KEY, command TEXT NOT NULL, status TEXT NOT NULL,
          trace_id TEXT,
          created_at REAL NOT NULL, updated_at REAL NOT NULL,
          started_at REAL, finished_at REAL, exit_code INTEGER,
          stdout TEXT NOT NULL DEFAULT '', stderr TEXT NOT NULL DEFAULT '',
          error TEXT, cancel_requested INTEGER NOT NULL DEFAULT 0,
          attempt INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status);
        CREATE TABLE IF NOT EXISTS events (
          id INTEGER PRIMARY KEY AUTOINCREMENT, job_id TEXT NOT NULL,
          event_type TEXT NOT NULL, message TEXT NOT NULL,
          payload TEXT NOT NULL DEFAULT '{}', created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_events_job ON events(job_id, id);
        """)
        columns = {row[1] for row in db.execute("PRAGMA table_info(jobs)").fetchall()}
        if "trace_id" not in columns:
            db.execute("ALTER TABLE jobs ADD COLUMN trace_id TEXT")
        db.execute("""UPDATE jobs SET status='interrupted', updated_at=?,
          error='Runtime terminou antes de confirmar a conclusão.'
          WHERE status IN ('running','waiting')""", (time.time(),))

def record_event(job_id: str, kind: str, message: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
    event = {"job_id": job_id, "type": kind, "message": message,
             "payload": payload or {}, "timestamp": time.time()}
    with db_session() as db:
        row = db.execute("SELECT trace_id FROM jobs WHERE id=?", (job_id,)).fetchone()
    if row and row["trace_id"]:
        event["trace_id"] = row["trace_id"]
        event["payload"]["trace_id"] = row["trace_id"]
    with db_session() as db:
        db.execute("INSERT INTO events(job_id,event_type,message,payload,created_at) VALUES(?,?,?,?,?)",
                   (job_id, kind, message, json.dumps(event["payload"]), event["timestamp"]))
    return event

async def broadcast(app: web.Application, event: dict[str, Any]) -> None:
    dead = []
    for ws in app["sockets"]:
        try:
            await ws.send_json(event)
        except Exception:
            dead.append(ws)
    for ws in dead:
        app["sockets"].discard(ws)

def terminate_process_group(process: asyncio.subprocess.Process, sig: int) -> None:
    if process.returncode is not None:
        return
    try:
        os.killpg(process.pid, sig)
    except (ProcessLookupError, PermissionError):
        try:
            process.send_signal(sig)
        except ProcessLookupError:
            pass

def row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
    data = dict(row)
    data["cancel_requested"] = bool(data["cancel_requested"])
    return data

@web.middleware
async def auth_middleware(request: web.Request, handler):
    if request.path == "/health":
        return await handler(request)
    supplied = request.headers.get("X-Auth-Token", "")
    if not TOKEN or not hmac.compare_digest(supplied, TOKEN):
        raise web.HTTPUnauthorized(text="Token ausente ou inválido.")
    return await handler(request)

async def emit(app: web.Application, job_id: str, kind: str, message: str, payload=None):
    await broadcast(app, record_event(job_id, kind, message, payload))

async def consume_output(stream: asyncio.StreamReader, app: web.Application,
                        job_id: str, channel: str) -> bytes:
    output = bytearray()
    while True:
        chunk = await stream.read(4096)
        if not chunk:
            break
        output.extend(chunk)
        if len(output) > MAX_OUTPUT:
            del output[:-MAX_OUTPUT]
        message = chunk.decode(errors="replace").rstrip()
        if message:
            await emit(app, job_id, "output", message, {"stream": channel})
    return bytes(output)

async def run_job(app: web.Application, job_id: str) -> None:
    with db_session() as db:
        row = db.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        if row is None or row["status"] != "queued":
            return
        command = row["command"]
        db.execute("""UPDATE jobs SET status='running', started_at=?, updated_at=?,
          attempt=attempt+1 WHERE id=?""", (time.time(), time.time(), job_id))
    await emit(app, job_id, "started", "Execução iniciada.")
    process = None
    stdout_task = stderr_task = None
    try:
        process = await asyncio.create_subprocess_shell(
            command, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            cwd=str(ROOT), start_new_session=True, limit=1024 * 1024)
        app["processes"][job_id] = process
        stdout_task = asyncio.create_task(consume_output(process.stdout, app, job_id, "stdout"))
        stderr_task = asyncio.create_task(consume_output(process.stderr, app, job_id, "stderr"))
        await asyncio.wait_for(process.wait(), timeout=COMMAND_TIMEOUT)
        stdout_b, stderr_b = await asyncio.gather(stdout_task, stderr_task)
        stdout = stdout_b.decode(errors="replace")
        stderr = stderr_b.decode(errors="replace")
        code = process.returncode
        with db_session() as db:
            current = db.execute("SELECT cancel_requested FROM jobs WHERE id=?", (job_id,)).fetchone()
            cancelled = bool(current and current["cancel_requested"])
            status = "cancelled" if cancelled else ("completed" if code == 0 else "failed")
            db.execute("""UPDATE jobs SET status=?, updated_at=?, finished_at=?,
              exit_code=?, stdout=?, stderr=? WHERE id=?""",
              (status, time.time(), time.time(), code, stdout, stderr, job_id))
        await emit(app, job_id, status, "Comando terminado.", {"exit_code": code})
    except asyncio.TimeoutError:
        if process and process.returncode is None:
            terminate_process_group(process, signal.SIGKILL)
            await process.wait()
        if stdout_task or stderr_task:
            await asyncio.gather(*(t for t in (stdout_task, stderr_task) if t), return_exceptions=True)
        with db_session() as db:
            db.execute("UPDATE jobs SET status='failed',error=?,updated_at=?,finished_at=? WHERE id=?",
                       ("Timeout após " + str(COMMAND_TIMEOUT) + " segundos.", time.time(), time.time(), job_id))
        await emit(app, job_id, "failed", "Tempo limite excedido.")
    except Exception as exc:
        if process and process.returncode is None:
            terminate_process_group(process, signal.SIGTERM)
            await process.wait()
        if stdout_task or stderr_task:
            await asyncio.gather(*(t for t in (stdout_task, stderr_task) if t), return_exceptions=True)
        with db_session() as db:
            db.execute("UPDATE jobs SET status='failed',error=?,updated_at=?,finished_at=? WHERE id=?",
                       (str(exc), time.time(), time.time(), job_id))
        await emit(app, job_id, "failed", "Falha na execução.", {"error": str(exc)})
    finally:
        app["processes"].pop(job_id, None)

async def worker(app: web.Application, queue: asyncio.Queue):
    while True:
        job_id = await queue.get()
        try:
            await run_job(app, job_id)
        finally:
            queue.task_done()

async def create_job(request: web.Request):
    body = await request.json()
    command = str(body.get("command", "")).strip()
    if not command:
        raise web.HTTPBadRequest(text="Campo command obrigatório.")
    job_id = uuid.uuid4().hex
    trace_id = str(body.get("trace_id", "")).strip()[:128] or None
    now = time.time()
    with db_session() as db:
        db.execute("INSERT INTO jobs(id,command,status,created_at,updated_at,trace_id) VALUES(?,?,?,?,?,?)",
                   (job_id, command, "queued", now, now, trace_id))
    await request.app["queue"].put(job_id)
    await emit(request.app, job_id, "queued", "Tarefa adicionada à fila.")
    return web.json_response({"id": job_id, "status": "queued", "trace_id": trace_id}, status=202)

async def list_jobs(request: web.Request):
    with db_session() as db:
        rows = db.execute("SELECT * FROM jobs ORDER BY created_at DESC LIMIT 100").fetchall()
    return web.json_response([row_to_dict(r) for r in rows])

async def get_job(request: web.Request):
    with db_session() as db:
        row = db.execute("SELECT * FROM jobs WHERE id=?", (request.match_info["job_id"],)).fetchone()
    if row is None:
        raise web.HTTPNotFound(text="Tarefa não encontrada.")
    return web.json_response(row_to_dict(row))

async def cancel_job(request: web.Request):
    job_id = request.match_info["job_id"]
    with db_session() as db:
        row = db.execute("SELECT status FROM jobs WHERE id=?", (job_id,)).fetchone()
        if row is None:
            raise web.HTTPNotFound(text="Tarefa não encontrada.")
        if row["status"] in ("queued", "running"):
            db.execute("UPDATE jobs SET cancel_requested=1,updated_at=? WHERE id=?", (time.time(), job_id))
            process = request.app["processes"].get(job_id)
            if process and process.returncode is None:
                terminate_process_group(process, signal.SIGTERM)
            elif row["status"] == "queued":
                db.execute("UPDATE jobs SET status='cancelled',finished_at=? WHERE id=?", (time.time(), job_id))
    await emit(request.app, job_id, "cancel_requested", "Cancelamento solicitado.")
    return web.json_response({"id": job_id, "status": "cancel_requested"})

async def job_events(request: web.Request):
    job_id = request.match_info["job_id"]
    with db_session() as db:
        rows = db.execute("SELECT * FROM events WHERE job_id=? ORDER BY id ASC LIMIT 500", (job_id,)).fetchall()
    return web.json_response([{"id": r["id"], "type": r["event_type"], "message": r["message"],
        "payload": json.loads(r["payload"]), "timestamp": r["created_at"]} for r in rows])

async def websocket_events(request: web.Request):
    ws = web.WebSocketResponse(heartbeat=25)
    await ws.prepare(request)
    request.app["sockets"].add(ws)
    await ws.send_json({"type": "connected", "message": "Canal de eventos ligado."})
    async for msg in ws:
        if msg.type == WSMsgType.TEXT:
            if msg.data == "ping":
                await ws.send_json({"type": "pong", "timestamp": time.time()})
        elif msg.type in (WSMsgType.ERROR, WSMsgType.CLOSE):
            break
    request.app["sockets"].discard(ws)
    return ws

async def health(_request: web.Request):
    return web.json_response({"online": True, "runtime": "Kali Agent", "database": str(DB_PATH)})

async def api_status(_request: web.Request):
    with db_session() as db:
        total = db.execute("SELECT COUNT(*) FROM jobs").fetchone()[0]
        success = db.execute("SELECT COUNT(*) FROM jobs WHERE status='completed'").fetchone()[0]
        failed = db.execute("SELECT COUNT(*) FROM jobs WHERE status='failed'").fetchone()[0]
        running = db.execute("SELECT COUNT(*) FROM jobs WHERE status='running'").fetchone()[0]
    import platform
    return web.json_response({"online": True, "os": platform.system(),
        "stats": {"total": total, "success": success, "failed": failed, "running": running}})

async def api_history(request: web.Request):
    with db_session() as db:
        rows = db.execute("SELECT * FROM jobs ORDER BY created_at DESC LIMIT 100").fetchall()
    return web.json_response([{"command": r["command"], "status": r["status"],
        "output": r["stdout"], "error": r["stderr"] or r["error"] or "",
        "return_code": r["exit_code"], "timestamp": r["created_at"]} for r in rows])

async def clear_api_history(_request: web.Request):
    with db_session() as db:
        db.execute("DELETE FROM events")
        db.execute("DELETE FROM jobs WHERE status NOT IN ('running','queued')")
    return web.json_response({"success": True})

async def api_run(request: web.Request):
    created = await create_job(request)
    job_id = json.loads(created.text)["id"]
    deadline = time.monotonic() + COMMAND_TIMEOUT + 10
    while time.monotonic() < deadline:
        with db_session() as db:
            row = db.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        if row and row["status"] in ("completed", "failed", "cancelled", "interrupted"):
            return web.json_response({
                "status": "SUCCESS" if row["status"] == "completed" else "ERROR",
                "output": (row["stdout"] or "") + (("\\n" + row["stderr"]) if row["stderr"] else ""),
                "return_code": row["exit_code"] if row["exit_code"] is not None else -1,
                "job_id": job_id,
            })
        await asyncio.sleep(0.5)
    return web.json_response({"status": "running", "output": "Tarefa continua em background.",
        "return_code": -1, "job_id": job_id}, status=202)


async def on_startup(app: web.Application):
    init_db()
    # Restore queued jobs left in SQLite before the previous process stopped.
    with db_session() as db:
        pending = db.execute("SELECT id FROM jobs WHERE status='queued' ORDER BY created_at").fetchall()
    for row in pending:
        await app["queue"].put(row["id"])
    app["workers"] = [asyncio.create_task(worker(app, app["queue"])) for _ in range(WORKERS)]

async def on_cleanup(app: web.Application):
    for task in app["workers"]:
        task.cancel()
    await asyncio.gather(*app["workers"], return_exceptions=True)
    for process in app["processes"].values():
        if process.returncode is None:
            terminate_process_group(process, signal.SIGTERM)

def create_app():
    app = web.Application(middlewares=[auth_middleware], client_max_size=1024 * 1024)
    app["queue"] = asyncio.Queue()
    app["sockets"] = set()
    app["processes"] = {}
    app.on_startup.append(on_startup)
    app.on_cleanup.append(on_cleanup)
    app.router.add_get("/health", health)
    app.router.add_get("/api/status", api_status)
    app.router.add_get("/api/history", api_history)
    app.router.add_delete("/api/history", clear_api_history)
    app.router.add_post("/api/run", api_run)
    app.router.add_post("/api/jobs", create_job)
    app.router.add_post("/api/tasks", create_job)
    app.router.add_get("/api/jobs", list_jobs)
    app.router.add_get("/api/tasks", list_jobs)
    app.router.add_get("/api/jobs/{job_id}", get_job)
    app.router.add_get("/api/tasks/{job_id}", get_job)
    app.router.add_post("/api/jobs/{job_id}/cancel", cancel_job)
    app.router.add_post("/api/tasks/{job_id}/cancel", cancel_job)
    app.router.add_get("/api/jobs/{job_id}/events", job_events)
    app.router.add_get("/api/tasks/{job_id}/events", job_events)
    app.router.add_get("/ws/events", websocket_events)
    return app

if __name__ == "__main__":
    if not TOKEN:
        raise SystemExit("Defina KALI_SERVER_TOKEN com um token longo antes de iniciar.")
    web.run_app(create_app(), host=HOST, port=PORT)
