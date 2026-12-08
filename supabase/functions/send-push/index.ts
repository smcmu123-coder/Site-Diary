// SiteHUB — send-push
// Phone notifications. For now: a Daily Activities Briefing is ready to sign.
//   { type:"briefing", job_id, record_id, job_name, people?:[labour ids] }
// Who gets it is worked out in the database (push_briefing_targets): people on
// that briefing who haven't signed and have a SiteHUB login — and only when the
// person asking is a site manager or above on the job.
// Replies { targets, sent, without:[names with no phone set up] }.

import { createClient } from "npm:@supabase/supabase-js@2";
import { sendPush } from "./webpush.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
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
function anonKey(): string | undefined {
  const legacy = Deno.env.get("SUPABASE_ANON_KEY");
  if (legacy) return legacy;
  try {
    const all = JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ?? "{}");
    return all.default ?? Object.values(all)[0] as string | undefined;
  } catch { return undefined; }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const url = Deno.env.get("SUPABASE_URL"), master = masterKey(), anon = anonKey();
    if (!url || !master || !anon) return reply({ error: "Notifications aren't set up properly (missing keys)." }, 500);
    const auth = req.headers.get("Authorization") ?? "";
    if (!/^Bearer\s+\S+/i.test(auth)) return reply({ error: "Sign in first" }, 401);
    const asUser = createClient(url, anon, { global: { headers: { Authorization: auth } },
      auth: { persistSession: false, autoRefreshToken: false } });
    const admin = createClient(url, master, { auth: { persistSession: false, autoRefreshToken: false } });

    const b = await req.json().catch(() => ({}));
    if (b.type !== "briefing" || !b.job_id || !b.record_id) return reply({ error: "Nothing to send" }, 400);
    const people = Array.isArray(b.people) && b.people.length ? b.people.map(String) : null;

    const { data: targets, error: te } = await asUser.rpc("push_briefing_targets",
      { p_job: b.job_id, p_record: String(b.record_id), p_people: people });
    if (te) return reply({ error: te.message }, /42501/.test(te.code ?? "") ? 403 : 400);
    const list = (targets ?? []) as { user_id: string; person: string; name: string }[];
    if (!list.length) return reply({ targets: 0, sent: 0, without: [] });

    const { data: v } = await admin.rpc("push_vapid");
    const vapid = Array.isArray(v) ? v[0] : v;
    if (!vapid) return reply({ error: "Notifications aren't set up yet (no keys)." }, 500);

    const ids = [...new Set(list.map((t) => t.user_id))];
    const { data: subs, error: se } = await admin.from("push_subscriptions")
      .select("endpoint, user_id, p256dh, auth").in("user_id", ids);
    if (se) return reply({ error: se.message }, 500);

    const job = String(b.job_name || "your job").slice(0, 60);
    const message = {
      title: people ? "Reminder: briefing to sign" : "Briefing ready to sign",
      body: `Today's Daily Activities Briefing for ${job} is ready. Tap to read and sign it.`,
      tag: "briefing-" + b.record_id,
      url: "./?open=sign",
    };
    let sent = 0;
    const reached = new Set<string>();
    await Promise.all((subs ?? []).map(async (s) => {
      try {
        const status = await sendPush(s, message, { pub: vapid.vapid_public, priv: vapid.vapid_private, subject: vapid.subject });
        if (status >= 200 && status < 300) {
          sent++; reached.add(s.user_id);
          await admin.from("push_subscriptions").update({ last_ok_at: new Date().toISOString() }).eq("endpoint", s.endpoint);
        } else if (status === 404 || status === 410) {
          await admin.from("push_subscriptions").delete().eq("endpoint", s.endpoint);   // that phone has gone
        } else {
          console.log("push failed", status, s.endpoint.slice(0, 60));
        }
      } catch (e) { console.log("push error", String(e)); }
    }));
    const without = [...new Set(list.filter((t) => !reached.has(t.user_id)).map((t) => t.name || "Someone"))];
    return reply({ targets: ids.length, sent, people: reached.size, without });
  } catch (e) {
    return reply({ error: String((e as Error)?.message ?? e) }, 500);
  }
});
