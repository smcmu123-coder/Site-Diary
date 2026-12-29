/* SiteHUB service worker.
   Lets Android install SiteHUB as a proper app, and lets it open with no signal.
   The network always comes first, so updates come through exactly as before. A
   copy of the app itself is kept only for when there's no signal, or the signal
   is too weak to answer in a few seconds. No records or photos are kept here. */
const CACHE = "sitehub-app-1";
const SHELL = ["./", "supabase.js", "logo.png", "icon-192.png", "icon-512.png", "manifest.webmanifest"];
const SLOW = 6000;

self.addEventListener("install", e => {
  self.skipWaiting();
  e.waitUntil(caches.open(CACHE).then(c => Promise.all(SHELL.map(u => c.add(new Request(u, { cache:"reload" })).catch(() => {})))));
});
self.addEventListener("activate", e => e.waitUntil((async () => {
  for(const k of await caches.keys()) if(k.startsWith("sitehub-") && k !== CACHE) await caches.delete(k);
  await self.clients.claim();
})()));

/* which kept file answers this request, or "" if it's nothing to do with the app itself */
function shellKey(r){
  const u = new URL(r.url), root = new URL(self.registration.scope);
  if(u.origin !== root.origin || !u.pathname.startsWith(root.pathname)) return "";
  const p = u.pathname.slice(root.pathname.length);
  if(r.mode === "navigate") return p === "" || p === "index.html" ? "./" : "";
  return SHELL.includes(p) ? p : "";
}
self.addEventListener("fetch", e => {
  const r = e.request;
  if(r.method !== "GET") return;
  const key = shellKey(r);
  if(!key) return;                                 /* everything else: straight to the network */
  e.respondWith((async () => {
    const cache = await caches.open(CACHE), kept = await cache.match(key);
    const net = fetch(r).then(async res => {
      if(res.ok && res.type === "basic" && !res.redirected) await cache.put(key, res.clone()).catch(() => {});
      return res;
    });
    if(!kept) return net;
    net.catch(() => {});
    return Promise.race([net.catch(() => kept), new Promise(ok => setTimeout(() => ok(kept), SLOW))]);
  })());
});

/* Phone notifications (e.g. "Briefing ready to sign"). The message arrives
   encrypted from SiteHUB's sending service; tapping it opens SiteHUB. */
self.addEventListener("push", e => {
  let m = {};
  try{ m = e.data ? e.data.json() : {}; }catch(x){ m = { title:"SiteHUB", body: e.data ? e.data.text() : "" }; }
  e.waitUntil(self.registration.showNotification(m.title || "SiteHUB", {
    body: m.body || "", tag: m.tag || "sitehub", renotify: true,
    icon: "icon-192.png", badge: "icon-192.png",
    data: { url: m.url || "./" }
  }));
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const target = new URL((e.notification.data && e.notification.data.url) || "./", self.registration.scope).href;
  e.waitUntil((async () => {
    const all = await self.clients.matchAll({ type:"window", includeUncontrolled:true });
    for(const c of all){
      if(c.url.startsWith(self.registration.scope)){
        try{ c.postMessage({ type:"sitehub-open", url:target }); }catch(x){}
        return c.focus();
      }
    }
    return self.clients.openWindow(target);
  })());
});
