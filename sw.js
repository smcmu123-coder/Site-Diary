/* SiteHUB service worker.
   It's here so Android lets SiteHUB install as a proper app (full screen, no
   browser bar). It deliberately keeps nothing: every request goes straight to
   the network, exactly as if it weren't here, so updates always come through. */
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));
self.addEventListener("fetch", e => {
  const r = e.request;
  if(r.method !== "GET" || new URL(r.url).origin !== self.location.origin) return;
  e.respondWith(fetch(r));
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
