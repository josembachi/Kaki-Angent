import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-kali-agent-key",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: cors });

async function sha256(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function serverKey(): string {
  const named = Deno.env.get("SUPABASE_SECRET_KEYS");
  if (named) {
    try { const keys = JSON.parse(named); if (keys.default) return keys.default; } catch { /* legacy fallback */ }
  }
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!legacy) throw new Error("Supabase server key unavailable");
  return legacy;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const url = new URL(req.url);
  const path = url.pathname.replace(/^\/kali-agent-gateway/, "").replace(/\/$/, "") || "/";
  if (req.method === "GET" && path === "/health") return json({ online: true, service: "kali-agent-gateway", version: 1 });

  const rawKey = req.headers.get("x-kali-agent-key") ?? "";
  if (rawKey.length < 24) return json({ error: "Unauthorized" }, 401);
  let db;
  try {
    db = createClient(Deno.env.get("SUPABASE_URL")!, serverKey(), { auth: { persistSession: false } });
  } catch (error) { return json({ error: "Gateway configuration error", detail: String(error) }, 500); }

  const { data: key, error: keyError } = await db.from("kali_api_keys")
    .select("id,role").eq("key_hash", await sha256(rawKey)).eq("active", true).maybeSingle();
  if (keyError || !key) return json({ error: "Unauthorized" }, 401);
  await db.from("kali_api_keys").update({ last_used_at: new Date().toISOString() }).eq("id", key.id);
  const role = key.role as string;
  const readBody = async () => { try { return await req.json(); } catch { return {}; } };

  if (req.method === "POST" && path === "/tasks" && role === "chatgpt") {
    const input = await readBody();
    const command = String(input.command ?? "").trim();
    if (!command || command.length > 8000) return json({ error: "command must contain 1-8000 characters" }, 400);
    const { data, error } = await db.from("kali_tasks").insert({
      command, trace_id: input.trace_id ?? crypto.randomUUID(), requested_by: "chatgpt",
    }).select("*").single();
    if (error) return json({ error: error.message }, 500);
    await db.from("kali_events").insert({
      task_id: data.id, trace_id: data.trace_id, event_type: "TASK_ACCEPTED_BY_GATEWAY",
      component: "GATEWAY", status: "QUEUED", payload: { command_length: command.length },
    });
    return json({ accepted: true, task: data }, 202);
  }

  if (req.method === "POST" && path === "/claim" && role === "device") {
    const input = await readBody();
    const deviceId = String(input.device_id ?? "termux-runtime").slice(0, 128);
    const { data: next, error } = await db.from("kali_tasks").select("*")
      .eq("status", "queued").order("created_at", { ascending: true }).limit(1).maybeSingle();
    if (error) return json({ error: error.message }, 500);
    if (!next) return json({ task: null, idle: true });
    const now = new Date().toISOString();
    const { data: task, error: claimError } = await db.from("kali_tasks")
      .update({ status: "claimed", device_id: deviceId, claimed_at: now, updated_at: now })
      .eq("id", next.id).eq("status", "queued").select("*").maybeSingle();
    if (claimError) return json({ error: claimError.message }, 500);
    if (!task) return json({ task: null, idle: true, race_lost: true });
    await db.from("kali_events").insert({
      task_id: task.id, trace_id: task.trace_id, event_type: "TASK_CLAIMED_BY_DEVICE",
      component: "TERMUX_RUNTIME", status: "CLAIMED", payload: { device_id: deviceId },
    });
    return json({ task });
  }

  if (req.method === "GET" && path === "/tasks" && role === "chatgpt") {
    const limit = Math.min(100, Math.max(1, Number(url.searchParams.get("limit") ?? 25)));
    const { data, error } = await db.from("kali_tasks").select("*")
      .order("created_at", { ascending: false }).limit(limit);
    return error ? json({ error: error.message }, 500) : json({ tasks: data ?? [] });
  }

  const match = path.match(/^\/tasks\/([0-9a-f-]+)(?:\/(events|cancel))?$/i);
  if (match) {
    const taskId = match[1], sub = match[2] ?? "";
    if (req.method === "GET" && sub === "" && role === "chatgpt") {
      const { data, error } = await db.from("kali_tasks").select("*").eq("id", taskId).maybeSingle();
      if (error) return json({ error: error.message }, 500);
      return data ? json({ task: data }) : json({ error: "Task not found" }, 404);
    }
    if (req.method === "GET" && sub === "events" && role === "chatgpt") {
      const { data, error } = await db.from("kali_events").select("*")
        .eq("task_id", taskId).order("id", { ascending: true }).limit(1000);
      return error ? json({ error: error.message }, 500) : json({ events: data ?? [] });
    }
    if (req.method === "POST" && sub === "events" && role === "device") {
      const input = await readBody();
      const eventType = String(input.event_type ?? "").slice(0, 80);
      const component = String(input.component ?? "TERMUX_RUNTIME").slice(0, 80);
      const status = String(input.status ?? "INFO").slice(0, 40);
      if (!eventType) return json({ error: "event_type required" }, 400);
      const { data: task, error } = await db.from("kali_tasks").select("id,trace_id")
        .eq("id", taskId).maybeSingle();
      if (error || !task) return json({ error: "Task not found" }, 404);
      const payload = input.payload && typeof input.payload === "object" ? input.payload : {};
      const { error: eventError } = await db.from("kali_events").insert({
        task_id: taskId, trace_id: task.trace_id, event_type: eventType, component, status, payload,
      });
      if (eventError) return json({ error: eventError.message }, 500);
      const patch: Record<string, unknown> = { updated_at: new Date().toISOString() };
      if (eventType === "TASK_STARTED") { patch.status = "running"; patch.started_at = new Date().toISOString(); }
      if (eventType === "TASK_COMPLETED") {
        const confirmed = payload.execution_confirmed === true && Number(payload.exit_code) === 0;
        patch.status = confirmed ? "completed" : "failed";
        patch.result = payload;
        patch.error = confirmed ? null : "Runtime did not confirm a successful exit code.";
        patch.finished_at = new Date().toISOString();
      }
      if (eventType === "TASK_FAILED" || eventType === "TASK_INTERRUPTED") {
        patch.status = eventType === "TASK_FAILED" ? "failed" : "interrupted";
        patch.error = String(payload.error ?? eventType);
        patch.finished_at = new Date().toISOString();
      }
      if (Object.keys(patch).length > 1) {
        const { error: updateError } = await db.from("kali_tasks").update(patch).eq("id", taskId);
        if (updateError) return json({ error: updateError.message }, 500);
      }
      return json({ accepted: true, task_id: taskId, trace_id: task.trace_id });
    }
    if (req.method === "POST" && sub === "cancel" && role === "chatgpt") {
      const now = new Date().toISOString();
      const { data, error } = await db.from("kali_tasks")
        .update({ status: "cancelled", updated_at: now, finished_at: now })
        .eq("id", taskId).in("status", ["queued", "claimed", "running"]).select("*").maybeSingle();
      if (error) return json({ error: error.message }, 500);
      return data ? json({ task: data }) : json({ error: "Task is not cancellable or does not exist" }, 409);
    }
  }
  return json({ error: "Not found" }, 404);
});
