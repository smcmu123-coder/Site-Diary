// SiteHUB — send-push
// Phone notifications.
//   { type:"briefing", job_id, record_id, job_name, people?:[labour ids] }
//       a Daily Activities Briefing is ready to sign (or a reminder) — to the people
//       on it who haven't signed; only a site manager or above on the job can send
//   { type:"defects", job_id, job_name, ids:[defect ids] }
//       new plant defects — to the project and site managers on the job
//   { type:"havs", job_id, job_name, item_id }
//       a HAVs entry — if it took that person over the action value (100 points)
//       today, the project and site managers on the job are told
//   { type:"diary", job_id, job_name, record_id }
//       a site diary has been submitted — to the contracts managers and QSs
//   { type:"tick", secret }
//       every 5 minutes from the database timer — sends scheduled notifications that are due
//   { type:"rule-test", rule_id, to_user? }
//       a scheduled notification from the console, sent as a test to the person
//       testing it, or to someone they pick who has notifications on
// Nothing is sent twice (push_sent).
// Replies { targets, sent, people, without:[names with no phone set up] }.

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
    const { data: v } = await admin.rpc("push_vapid");
    const vapid = Array.isArray(v) ? v[0] : v;
    if (!vapid) return reply({ error: "Notifications aren't set up yet (no keys)." }, 500);
    const job = String(b.job_name || "your job").slice(0, 60);

    // send one message to a set of people; returns who it reached
    async function deliver(list: { user_id: string; name: string }[], message: Record<string, unknown>) {
      const ids = [...new Set(list.map((t) => t.user_id))];
      if (!ids.length) return { targets: 0, sent: 0, people: 0, without: [] as string[] };
      const { data: subs, error: se } = await admin.from("push_subscriptions")
        .select("endpoint, user_id, p256dh, auth").in("user_id", ids);
      if (se) throw se;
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
          } else console.log("push failed", status, s.endpoint.slice(0, 60));
        } catch (e) { console.log("push error", String(e)); }
      }));
      const without = [...new Set(list.filter((t) => !reached.has(t.user_id)).map((t) => t.name || "Someone"))];
      return { targets: ids.length, sent, people: reached.size, without };
    }
    // claim a notification so it only ever goes once
    async function once(key: string) {
      const { data, error } = await admin.from("push_sent").insert({ key }).select("key");
      return !error && !!(data && data.length);
    }
    async function managers(jobId: string) {
      const { data, error } = await asUser.rpc("push_job_managers", { p_job: jobId });
      if (error) throw Object.assign(new Error(error.message), { code: error.code });
      return (data ?? []) as { user_id: string; name: string }[];
    }

    if (b.type === "briefing") {
      if (!b.job_id || !b.record_id) return reply({ error: "Nothing to send" }, 400);
      const people = Array.isArray(b.people) && b.people.length ? b.people.map(String) : null;
      const { data: targets, error: te } = await asUser.rpc("push_briefing_targets",
        { p_job: b.job_id, p_record: String(b.record_id), p_people: people });
      if (te) return reply({ error: te.message }, /42501/.test(te.code ?? "") ? 403 : 400);
      return reply(await deliver((targets ?? []) as { user_id: string; name: string }[], {
        title: people ? "Reminder: briefing to sign" : "Briefing ready to sign",
        body: `Today's Daily Activities Briefing for ${job} is ready. Tap to read and sign it.`,
        tag: "briefing-" + b.record_id, url: "./?open=sign",
      }));
    }

    if (b.type === "defects") {
      if (!b.job_id || !Array.isArray(b.ids) || !b.ids.length) return reply({ error: "Nothing to send" }, 400);
      const to = await managers(b.job_id);
      const { data: rows } = await admin.from("job_items").select("item_id, data")
        .eq("job_id", b.job_id).eq("kind", "defects").eq("deleted", false).in("item_id", b.ids.slice(0, 30).map(String));
      const { data: plant } = await admin.from("job_items").select("item_id, data").eq("job_id", b.job_id).eq("kind", "plant");
      const fresh: Record<string, unknown>[] = [];
      for (const r of rows ?? []) {
        const d = r.data as Record<string, any>;
        if (d.status !== "open") continue;
        if (await once("defect:" + b.job_id + ":" + r.item_id)) fresh.push(d);
      }
      if (!fresh.length) return reply({ targets: 0, sent: 0, people: 0, without: [] });
      const name = (d: Record<string, any>) => {
        const m = (plant ?? []).find((p) => String((p.data as any)?.id ?? p.item_id) === String(d.plantId));
        const md = (m?.data ?? {}) as Record<string, any>;
        return [md.item, md.fleetNo].filter(Boolean).join(" ").trim() || "a machine";
      };
      const first = fresh[0] as Record<string, any>;
      const unsafe = fresh.some((d: any) => d.unsafe);
      return reply(await deliver(to, {
        title: (unsafe ? "Not fit for use — " : "") + (fresh.length === 1 ? "Plant defect reported" : fresh.length + " plant defects reported"),
        body: fresh.length === 1
          ? `${name(first)} on ${job}: ${String(first.description || first.item || "defect").slice(0, 120)}${first.reportedBy ? " (" + first.reportedBy + ")" : ""}`
          : `${name(first)} on ${job}${first.reportedBy ? ", reported by " + first.reportedBy : ""}. Tap to see them.`,
        tag: "defect-" + b.job_id + "-" + (first.plantId || ""), url: "./",
      }));
    }

    if (b.type === "havs") {
      if (!b.job_id || !b.item_id) return reply({ error: "Nothing to send" }, 400);
      const { data: row } = await admin.from("job_items").select("data")
        .eq("job_id", b.job_id).eq("kind", "havslog").eq("item_id", String(b.item_id)).eq("deleted", false).maybeSingle();
      const e = (row?.data ?? null) as Record<string, any> | null;
      if (!e || !e.date) return reply({ targets: 0, sent: 0, people: 0, without: [] });
      const who = (x: Record<string, any>) => x.userId || x.personId || x.operative;
      const { data: day } = await admin.from("job_items").select("data")
        .eq("kind", "havslog").eq("deleted", false).eq("data->>date", e.date);
      const pts = (day ?? []).map((d) => d.data as Record<string, any>).filter((x) => who(x) === who(e))
        .reduce((n, x) => n + 2 * Math.pow(Number(x.magnitude) || 0, 2) * (Number(x.minutes) || 0) / 60, 0);
      if (pts < 100) return reply({ targets: 0, sent: 0, people: 0, without: [], points: Math.round(pts) });
      if (!(await once("havs:" + who(e) + ":" + e.date))) return reply({ targets: 0, sent: 0, people: 0, without: [], already: true });
      const to = await managers(b.job_id);
      return reply(await deliver(to, {
        title: "Over the HAVs action value",
        body: `${e.operative || "Someone"} on ${job} is at ${Math.round(pts)} points today (action value 100, limit 400).`,
        tag: "havs-" + who(e) + "-" + e.date, url: "./",
      }));
    }

    if (b.type === "diary") {
      if (!b.job_id || !b.record_id) return reply({ error: "Nothing to send" }, 400);
      const { data: rec } = await admin.from("job_items").select("data")
        .eq("job_id", b.job_id).eq("kind", "records").eq("item_id", String(b.record_id)).eq("deleted", false).maybeSingle();
      const r = (rec?.data ?? null) as Record<string, any> | null;
      if (!r || (r.form && r.form !== "diary") || r.status !== "submitted") return reply({ targets: 0, sent: 0, people: 0, without: [] });
      const { data: to, error: de } = await asUser.rpc("push_diary_targets", { p_job: b.job_id });
      if (de) return reply({ error: de.message }, /42501/.test(de.code ?? "") ? 403 : 400);
      if (!(await once("diary:" + b.job_id + ":" + b.record_id + ":" + (r.version || 1)))) return reply({ targets: 0, sent: 0, people: 0, without: [], already: true });
      const day = r.date ? new Date(r.date + "T12:00:00Z").toLocaleDateString("en-GB", { weekday: "long", day: "numeric", month: "short", timeZone: "Europe/London" }) : "today";
      return reply(await deliver((to ?? []) as { user_id: string; name: string }[], {
        title: "Site diary submitted",
        body: `${job} — ${day}${r.by ? ", by " + r.by : ""}${(r.version || 1) > 1 ? " (amended)" : ""}.`,
        tag: "diary-" + b.job_id + "-" + (r.date || ""), url: "./",
      }));
    }

    // every 5 minutes from the database timer: send any scheduled notification that's due
    if (b.type === "tick") {
      const { data: secret } = await admin.rpc("push_cron_secret");
      if (!secret || b.secret !== secret) return reply({ error: "Not allowed" }, 403);
      const parts = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "Europe/London", year: "numeric", month: "2-digit",
        day: "2-digit", hour: "2-digit", minute: "2-digit", weekday: "short", hour12: false }).formatToParts(new Date()).map((x) => [x.type, x.value]));
      const today = `${parts.year}-${parts.month}-${parts.day}`;
      const nowMins = (Number(parts.hour) % 24) * 60 + Number(parts.minute);
      const dow = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].indexOf(parts.weekday) + 1;
      const { data: rules } = await admin.from("push_rules").select("*").eq("active", true);
      const done: unknown[] = [];
      for (const r of rules ?? []) {
        const [h, m] = String(r.at_time).split(":").map(Number);
        const at = h * 60 + m;
        // due within the last 30 minutes, on one of its days, and not already sent today
        if (!(r.days || []).includes(dow) || nowMins < at || nowMins > at + 30 || r.last_run_date === today) continue;
        await admin.from("push_rules").update({ last_run_date: today }).eq("id", r.id);
        const { data: to } = await admin.rpc("push_rule_targets", { p_rule: r.id });
        const res = await deliver((to ?? []) as { user_id: string; name: string }[], {
          title: r.title, body: r.body || "", tag: "rule-" + r.id, url: "./" });
        done.push({ rule: r.title, ...res });
      }
      return reply({ ok: true, at: today + " " + parts.hour + ":" + parts.minute, sent: done });
    }

    if (b.type === "rule-test") {
      const { data: rule, error: re } = await asUser.from("push_rules").select("title, body").eq("id", String(b.rule_id)).maybeSingle();
      if (re || !rule) return reply({ error: "That notification can't be found" }, 404);
      const { data: me } = await asUser.auth.getUser(auth.replace(/^Bearer\s+/i, ""));
      if (!me?.user) return reply({ error: "Sign in first" }, 401);
      // to someone else with notifications on (they must be in the caller's own list)
      let to = { user_id: me.user.id, name: "You" };
      if (b.to_user && b.to_user !== me.user.id) {
        const { data: ppl, error: pe } = await asUser.rpc("push_people_with_phones");
        if (pe) return reply({ error: pe.message }, 403);
        const hit = (ppl ?? []).find((x: any) => x.user_id === b.to_user);
        if (!hit) return reply({ error: "That person hasn't turned notifications on" }, 400);
        to = { user_id: hit.user_id, name: hit.name };
      }
      return reply(await deliver([to], {
        title: rule.title, body: rule.body || "", tag: "rule-test", url: "./" }));
    }

    return reply({ error: "Nothing to send" }, 400);
  } catch (e) {
    return reply({ error: String((e as Error)?.message ?? e) }, 500);
  }
});
