// SiteHUB — invite-user
// Lets an admin invite someone from the Team screen in the app.
// Runs inside Supabase, so the master key never goes near the app.
//
//   invite  { email, full_name, role_key, job_ids[], redirect_to }
//           add send_email:false and app_url to make the invite without emailing:
//           the sign-up link comes back as { url } to send by WhatsApp / text
//   resend  { email, redirect_to }      — for someone who hasn't joined yet
//   link    { email, app_url }          — same, but returns the link to send by WhatsApp / text instead of emailing it
//   cancel  { email }                   — withdraw an invite nobody has used
//   remove  { user_id }                 — someone leaves: login deleted, taken off
//                                         every job; everything they recorded stays

import { createClient } from "npm:@supabase/supabase-js@2";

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

// a short link: the token is kept against an 8-letter code (27_short_invite_links.sql);
// if that table isn't there yet, the long link is used instead
const CODE_CHARS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
async function shortLink(admin: ReturnType<typeof createClient>, appUrl: string, tokenHash: string, email: string) {
  const long = appUrl + "?token_hash=" + encodeURIComponent(tokenHash) + "&type=invite";
  for (let tries = 0; tries < 3; tries++) {
    const bytes = crypto.getRandomValues(new Uint8Array(8));
    const code = Array.from(bytes, (b) => CODE_CHARS[b % CODE_CHARS.length]).join("");
    const { error } = await admin.from("invite_links").insert({ code, token_hash: tokenHash, email });
    if (!error) return appUrl + "?i=" + code;
    if (!/duplicate/i.test(error.message)) return long;
  }
  return long;
}

const JOB_ROLES = ["admin", "director", "qs", "contracts_manager", "project_manager", "site_manager", "operative"];
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const url = Deno.env.get("SUPABASE_URL");
    const key = masterKey();
    if (!url || !key) return reply({ error: "The invite helper isn't set up properly (missing keys)." }, 500);
    const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });

    // who is asking — must be signed in, active, and allowed to invite
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: who, error: whoErr } = await admin.auth.getUser(token);
    if (whoErr || !who?.user) return reply({ error: "Please sign in again." }, 401);
    const { data: me, error: meErr } = await admin.from("profiles")
      .select("id, company_id, active").eq("id", who.user.id).maybeSingle();
    if (meErr) return reply({ error: "Invite check failed reading your account: " + meErr.message }, 500);
    const allowed = async (module: string, action: string) => {
      const { data, error } = await admin.rpc("user_can", { p_user: who.user!.id, p_module: module, p_action: action });
      if (error) throw new Error("Couldn't check your permissions: " + error.message);
      return data === true;
    };
    // nobody hands out, changes or removes a role above their own (an Admin can do anything)
    const roleOk = async (roleId: string | null, target: string | null) => {
      const { data, error } = await admin.rpc("user_role_ok", { p_user: who.user!.id, p_role: roleId, p_target: target });
      if (error) throw new Error("Couldn't check your permissions: " + error.message);
      return data === true;
    };
    const RANK_MSG = "You can only invite, change or remove people at or below your own level.";
    if (!me) return reply({ error: "Invite check failed: the helper couldn't find your account (step 1). Send this message to Claude." }, 403);
    if (!me.active) return reply({ error: "Your access is switched off." }, 403);
    if (!me.company_id) return reply({ error: "Invite check failed: your account isn't linked to a company (step 2)." }, 403);
    if (!(await allowed("invites", "manage"))) {
      return reply({ error: "You don't have permission to invite people (step 3)." }, 403);
    }
    const company = me.company_id as string;

    const body = await req.json().catch(() => ({}));
    const action = String(body.action ?? "invite");

    // ---------------------------------------------------------------- remove
    if (action === "remove") {
      if (!(await allowed("team", "manage"))) {
        return reply({ error: "You don't have permission to remove people." }, 403);
      }
      const userId = String(body.user_id ?? "");
      if (userId === me.id) return reply({ error: "You can't remove yourself." }, 400);
      const { data: them } = await admin.from("profiles")
        .select("id, company_id, email, full_name, role:roles(key)").eq("id", userId).maybeSingle();
      if (!them || them.company_id !== company) return reply({ error: "That person isn't in your company." }, 404);
      if (!(await roleOk(null, userId))) return reply({ error: RANK_MSG }, 403);

      const { data: jobs } = await admin.from("job_members").select("job_id").eq("user_id", userId);
      await admin.from("audit_log").insert({
        company_id: company, actor: me.id, action: "remove", entity: "profiles", entity_id: userId,
        detail: { email: them.email, full_name: them.full_name, role: (them.role as { key?: string } | null)?.key ?? null,
                  jobs: (jobs ?? []).map((j) => j.job_id), note: "removed from SiteHUB; records kept" },
      });
      const { error: delErr } = await admin.auth.admin.deleteUser(userId);
      if (delErr) return reply({ error: "Couldn't remove them: " + delErr.message }, 500);
      if (them.email) await admin.from("invitations").delete().eq("email", String(them.email).toLowerCase());
      return reply({ ok: true, message: `${them.full_name || them.email} removed. Their records are kept.` });
    }
    const email = String(body.email ?? "").trim().toLowerCase();
    if (!EMAIL.test(email)) return reply({ error: "That email address doesn't look right." }, 400);
    const redirectTo = typeof body.redirect_to === "string" ? body.redirect_to : undefined;

    const { data: existing } = await admin.from("profiles")
      .select("id, company_id").eq("email", email).maybeSingle();

    // ---------------------------------------------------------------- invite
    if (action === "invite") {
      const fullName = String(body.full_name ?? "").trim();
      if (!fullName) return reply({ error: "Add their name." }, 400);
      if (existing) return reply({ error: "Someone with that email already has an account." }, 409);

      const { data: role } = await admin.from("roles").select("id, key")
        .eq("key", String(body.role_key ?? ""))
        .or(`company_id.is.null,company_id.eq.${company}`).limit(1).maybeSingle();
      if (!role) return reply({ error: "Pick a role." }, 400);
      if (!(await roleOk(role.id, null))) return reply({ error: RANK_MSG }, 403);

      const { error: invErr } = await admin.from("invitations").upsert({
        email, company_id: company, role_id: role.id, full_name: fullName,
        invited_by: me.id, accepted_at: null,
      }, { onConflict: "email" });
      if (invErr) return reply({ error: invErr.message }, 500);

      // link only: nothing is emailed, the sign-up link comes back to be sent by hand
      const noEmail = body.send_email === false || body.no_email === true;
      let newUser: { id: string } | null = null;
      let linkUrl: string | undefined;
      if (noEmail) {
        const appUrl = typeof body.app_url === "string" ? body.app_url : "";
        if (!/^https:\/\/[^\s"'<>]+\/$/.test(appUrl)) {
          await admin.from("invitations").delete().eq("email", email);
          return reply({ error: "Couldn't work out the app's address." }, 400);
        }
        const { data: made, error: linkErr } = await admin.auth.admin.generateLink({ type: "invite", email, options: { redirectTo } });
        if (linkErr || !made?.properties?.hashed_token) {
          await admin.from("invitations").delete().eq("email", email);
          const m = linkErr?.message ?? "Couldn't make a link.";
          return reply({ error: /already been registered|already exists/i.test(m) ? "Someone with that email already has an account." : m }, 400);
        }
        newUser = made.user ?? null;
        linkUrl = await shortLink(admin, appUrl, made.properties.hashed_token, email);
      } else {
        const { data: sent, error: sendErr } = await admin.auth.admin.inviteUserByEmail(email, { redirectTo });
        if (sendErr) {
          await admin.from("invitations").delete().eq("email", email);
          const msg = /already been registered|already exists/i.test(sendErr.message)
            ? "Someone with that email already has an account." : sendErr.message;
          return reply({ error: msg }, 400);
        }
        newUser = sent?.user ?? null;
      }

      const jobIds: string[] = Array.isArray(body.job_ids) ? body.job_ids.map(String) : [];
      if (newUser && jobIds.length && (await allowed("labour", "allocate"))) {
        const { data: jobs } = await admin.from("jobs").select("id").eq("company_id", company).in("id", jobIds);
        const jobRole = JOB_ROLES.includes(role.key) ? role.key : "viewer";
        const rows = (jobs ?? []).map((j) => ({ job_id: j.id, user_id: newUser!.id, job_role: jobRole }));
        if (rows.length) await admin.from("job_members").insert(rows);
      }
      return noEmail
        ? reply({ ok: true, url: linkUrl, message: `Invite link made for ${email}` })
        : reply({ ok: true, message: `Invite sent to ${email}` });
    }

    // resend and cancel only apply to someone in this company who hasn't joined
    if (!existing || existing.company_id !== company) return reply({ error: "No invite found for that email." }, 404);
    // joined = has set a password (Supabase marks invited emails confirmed straight away)
    const { data: joinedData, error: joinedErr } = await admin.rpc("member_joined", { p_user: existing.id });
    if (joinedErr) return reply({ error: "Couldn't check whether they've joined: " + joinedErr.message }, 500);
    const joined = joinedData === true;
    if (joined) return reply({ error: "They've already joined, so there's no invite to " + action + "." }, 409);
    if (!(await roleOk(null, existing.id))) return reply({ error: RANK_MSG }, 403);

    // ---------------------------------------------------------------- resend
    if (action === "resend") {
      const { data: keepJobs } = await admin.from("job_members").select("job_id, job_role").eq("user_id", existing.id);
      const { error: delErr } = await admin.auth.admin.deleteUser(existing.id);
      if (delErr) return reply({ error: delErr.message }, 500);
      await admin.from("invitations").update({ accepted_at: null }).eq("email", email);
      const { data: sent, error: sendErr } = await admin.auth.admin.inviteUserByEmail(email, { redirectTo });
      if (sendErr) return reply({ error: sendErr.message }, 400);
      if (sent?.user && keepJobs?.length) {
        await admin.from("job_members").insert(keepJobs.map((j) => ({ ...j, user_id: sent.user!.id })));
      }
      return reply({ ok: true, message: `Invite sent again to ${email}` });
    }

    // ------------------------------------------------------------------ link
    // a fresh invite link to send by WhatsApp or text, for someone whose email
    // isn't getting through. Nothing is emailed. Any earlier link stops working.
    if (action === "link") {
      const appUrl = typeof body.app_url === "string" ? body.app_url : "";
      if (!/^https:\/\/[^\s"'<>]+\/$/.test(appUrl)) return reply({ error: "Couldn't work out the app's address." }, 400);
      const { data: keepJobs } = await admin.from("job_members").select("job_id, job_role").eq("user_id", existing.id);
      const { error: delErr } = await admin.auth.admin.deleteUser(existing.id);
      if (delErr) return reply({ error: delErr.message }, 500);
      await admin.from("invitations").update({ accepted_at: null }).eq("email", email);
      const { data: made, error: linkErr } = await admin.auth.admin.generateLink({ type: "invite", email, options: { redirectTo } });
      if (linkErr || !made?.properties?.hashed_token) return reply({ error: linkErr?.message ?? "Couldn't make a link." }, 400);
      if (made.user && keepJobs?.length) {
        await admin.from("job_members").insert(keepJobs.map((j) => ({ ...j, user_id: made.user!.id })));
      }
      const url = await shortLink(admin, appUrl, made.properties.hashed_token, email);
      return reply({ ok: true, url, message: `Invite link made for ${email}` });
    }

    // ---------------------------------------------------------------- cancel
    if (action === "cancel") {
      const { error: delErr } = await admin.auth.admin.deleteUser(existing.id);
      if (delErr) return reply({ error: delErr.message }, 500);
      await admin.from("invitations").delete().eq("email", email);
      return reply({ ok: true, message: `Invite to ${email} cancelled` });
    }

    return reply({ error: "Unknown action." }, 400);
  } catch (e) {
    return reply({ error: (e as Error)?.message ?? String(e) }, 500);
  }
});
