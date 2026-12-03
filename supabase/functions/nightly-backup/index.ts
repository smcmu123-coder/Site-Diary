// SiteHUB — nightly-backup
// Copies everything to the company's SharePoint every night, so a full copy sits
// somewhere the company owns, outside Supabase.
//
//   SiteHUB backups/Database/<date>/<table>.json   every table, each night
//   SiteHUB backups/Files/<bucket>/<path>          each photo and certificate, copied once
//   SiteHUB backups/Database/<date>/_summary.json  what was copied and when
//
// Started by the nightly schedule (pg_cron, with the vault token) or by an Admin
// from the website ("Back up now"). Needs these Edge Function secrets, set in
// Supabase › Edge Functions › Secrets (from the Microsoft app registration):
//   MS_TENANT_ID, MS_CLIENT_ID, MS_CLIENT_SECRET, SHAREPOINT_SITE (e.g. https://cgcivils.sharepoint.com/sites/SiteHUB)
// Optional: SHAREPOINT_LIBRARY (default "Documents"), BACKUP_FOLDER (default "SiteHUB backups").

import { createClient } from "npm:@supabase/supabase-js@2";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-backup-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

function masterKey(): string | undefined {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  try {
    const all = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    return all.default ?? Object.values(all)[0] as string | undefined;
  } catch { return undefined; }
}

// every table worth keeping; invite_links holds sign-up tokens, so it stays out
const TABLES = ["companies", "roles", "permission_modules", "role_permissions", "user_permission_overrides",
  "profiles", "invitations", "platform_admins", "jobs", "job_members", "job_items", "item_kind_modules",
  "workers", "fleet_items", "havs_tools", "tbt_library", "record_versions", "audit_log", "backup_runs"];
const BUCKETS = ["company-plant", "company-library", "job-photos"];
const TIME_BUDGET_MS = 110_000;   // leave room under the function's time limit; the rest goes next night

const enc = (p: string) => p.split("/").map(encodeURIComponent).join("/");

async function graphToken(): Promise<string> {
  const tenant = Deno.env.get("MS_TENANT_ID"), id = Deno.env.get("MS_CLIENT_ID"), secret = Deno.env.get("MS_CLIENT_SECRET");
  if (!tenant || !id || !secret) throw new Error("not set up: the Microsoft app details (MS_TENANT_ID, MS_CLIENT_ID, MS_CLIENT_SECRET) aren't in Supabase yet");
  const r = await fetch(`https://login.microsoftonline.com/${encodeURIComponent(tenant)}/oauth2/v2.0/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: id, client_secret: secret, grant_type: "client_credentials", scope: "https://graph.microsoft.com/.default" }),
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.access_token) throw new Error("Microsoft sign-in failed: " + (j.error_description || j.error || r.status));
  return j.access_token;
}

async function graph(token: string, method: string, path: string, body?: BodyInit, type = "application/json") {
  const r = await fetch("https://graph.microsoft.com/v1.0" + path, {
    method, body, headers: { Authorization: "Bearer " + token, ...(body ? { "Content-Type": type } : {}) },
  });
  if (!r.ok) {
    const t = await r.text().catch(() => "");
    throw new Error(`SharePoint ${method} ${path.split("?")[0]} → ${r.status} ${t.slice(0, 300)}`);
  }
  return r.status === 204 ? null : r.json();
}

async function driveId(token: string): Promise<string> {
  const site = (Deno.env.get("SHAREPOINT_SITE") ?? "").trim();
  const m = site.match(/^https:\/\/([^/]+)(\/.*)?$/i);
  if (!m) throw new Error("not set up: SHAREPOINT_SITE should look like https://yourcompany.sharepoint.com/sites/SiteHUB");
  const host = m[1], sitePath = (m[2] ?? "").replace(/\/+$/, "");
  const s = await graph(token, "GET", `/sites/${host}${sitePath ? ":" + sitePath : ""}?$select=id`);
  const lib = (Deno.env.get("SHAREPOINT_LIBRARY") ?? "Documents").trim().toLowerCase();
  const d = await graph(token, "GET", `/sites/${s.id}/drives?$select=id,name`);
  const drive = (d.value ?? []).find((x: { name: string }) => x.name.toLowerCase() === lib) ?? (d.value ?? [])[0];
  if (!drive) throw new Error("couldn't find the document library on that SharePoint site");
  return drive.id;
}

async function put(token: string, drive: string, path: string, data: Uint8Array | string, type: string) {
  const bytes = typeof data === "string" ? new TextEncoder().encode(data) : data;
  if (bytes.byteLength <= 4 * 1024 * 1024) {
    await graph(token, "PUT", `/drives/${drive}/root:/${enc(path)}:/content`, bytes, type);
    return bytes.byteLength;
  }
  // bigger than 4 MB: an upload session, sent in 5 MB pieces
  const s = await graph(token, "POST", `/drives/${drive}/root:/${enc(path)}:/createUploadSession`,
    JSON.stringify({ item: { "@microsoft.graph.conflictBehavior": "replace" } }));
  const CH = 5 * 1024 * 1024;
  for (let at = 0; at < bytes.byteLength; at += CH) {
    const end = Math.min(at + CH, bytes.byteLength);
    const r = await fetch(s.uploadUrl, { method: "PUT", body: bytes.slice(at, end),
      headers: { "Content-Length": String(end - at), "Content-Range": `bytes ${at}-${end - 1}/${bytes.byteLength}` } });
    if (!r.ok && r.status !== 202) throw new Error(`SharePoint upload of ${path} failed at ${at}: ${r.status}`);
  }
  return bytes.byteLength;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const t0 = Date.now();
  const url = Deno.env.get("SUPABASE_URL"), key = masterKey();
  if (!url || !key) return reply({ error: "The backup isn't set up properly (missing keys)." }, 500);
  const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

  // who is starting it: the nightly schedule (vault token) or a signed-in Admin
  const body = await req.json().catch(() => ({}));
  let source = "schedule";
  const tok = req.headers.get("x-backup-token") ?? "";
  if (tok) {
    const { data } = await db.rpc("backup_token_ok", { p_token: tok });
    if (data !== true) return reply({ error: "Not allowed." }, 401);
  } else {
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: who } = await db.auth.getUser(jwt);
    if (!who?.user) return reply({ error: "Please sign in again." }, 401);
    const { data: ok } = await db.rpc("user_can", { p_user: who.user.id, p_module: "permissions", p_action: "manage" });
    if (ok !== true) return reply({ error: "Only an Admin can start a backup." }, 403);
    source = "admin";
  }
  if (body?.check === true) {
    // just say whether it's set up, without copying anything
    const missing = ["MS_TENANT_ID", "MS_CLIENT_ID", "MS_CLIENT_SECRET", "SHAREPOINT_SITE"].filter((k) => !Deno.env.get(k));
    return reply({ ok: true, ready: missing.length === 0, missing });
  }

  const day = new Date().toISOString().slice(0, 10);
  const base = (Deno.env.get("BACKUP_FOLDER") ?? "SiteHUB backups").replace(/^\/+|\/+$/g, "");
  const folder = `${base}/Database/${day}`;
  const { data: run } = await db.from("backup_runs").insert({ source, folder }).select("id").single();
  const finish = async (patch: Record<string, unknown>) => {
    if (run?.id) await db.from("backup_runs").update({ finished_at: new Date().toISOString(), ...patch }).eq("id", run.id);
  };

  let tables = 0, rows = 0, bytes = 0, copied = 0, left = 0;
  const notes: string[] = [];
  try {
    const token = await graphToken();
    const drive = await driveId(token);

    // 1. every table, as it stands tonight
    for (const t of TABLES) {
      const all: unknown[] = [];
      for (let from = 0; ; from += 1000) {
        const { data, error } = await db.from(t).select("*").range(from, from + 999);
        if (error) { notes.push(`${t}: ${error.message}`); break; }
        all.push(...(data ?? []));
        if (!data || data.length < 1000) break;
      }
      bytes += await put(token, drive, `${folder}/${t}.json`, JSON.stringify(all), "application/json");
      tables++; rows += all.length;
    }

    // 2. photos and certificates: each copied once, the oldest first
    const { data: done } = await db.from("backup_files").select("bucket, path");
    const have = new Set((done ?? []).map((x) => x.bucket + "/" + x.path));
    const todo: { bucket: string; path: string; size: number }[] = [];
    const walk = async (bucket: string, prefix: string) => {
      for (let off = 0; ; off += 1000) {
        const { data, error } = await db.storage.from(bucket).list(prefix, { limit: 1000, offset: off, sortBy: { column: "name", order: "asc" } });
        if (error) { notes.push(`${bucket}/${prefix}: ${error.message}`); return; }
        for (const o of data ?? []) {
          const p = prefix ? `${prefix}/${o.name}` : o.name;
          if (o.id === null) await walk(bucket, p);                        // a folder
          else if (!have.has(bucket + "/" + p)) todo.push({ bucket, path: p, size: Number(o.metadata?.size ?? 0) });
        }
        if (!data || data.length < 1000) return;
      }
    };
    for (const b of BUCKETS) await walk(b, "");
    for (const f of todo) {
      if (Date.now() - t0 > TIME_BUDGET_MS) { left = todo.length - copied; break; }
      const { data: blob, error } = await db.storage.from(f.bucket).download(f.path);
      if (error || !blob) { notes.push(`${f.bucket}/${f.path}: ${error?.message ?? "not found"}`); continue; }
      const n = await put(token, drive, `${base}/Files/${f.bucket}/${f.path}`, new Uint8Array(await blob.arrayBuffer()), blob.type || "application/octet-stream");
      await db.from("backup_files").upsert({ bucket: f.bucket, path: f.path, size: n });
      bytes += n; copied++;
    }

    await put(token, drive, `${folder}/_summary.json`, JSON.stringify({
      finished: new Date().toISOString(), source, tables, rows, filesCopiedTonight: copied, filesStillToCopy: left,
      filesBackedUpInAll: have.size + copied, problems: notes,
    }, null, 2), "application/json");

    await finish({ ok: notes.length === 0, tables, rows, files_copied: copied, files_left: left, bytes,
      detail: notes.length ? notes.slice(0, 20).join("\n") : (left ? `${left} files will be copied on the next run` : "") });
    return reply({ ok: true, tables, rows, filesCopied: copied, filesLeft: left, problems: notes });
  } catch (e) {
    const m = (e as Error)?.message ?? String(e);
    await finish({ ok: false, tables, rows, files_copied: copied, bytes, detail: m });
    return reply({ ok: false, error: m }, /^not set up/.test(m) ? 200 : 500);
  }
});
