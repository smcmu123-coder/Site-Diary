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
