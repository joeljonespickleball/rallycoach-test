const CACHE='rallycoach-test-pwa-v71';
const CACHE_PREFIX='rallycoach-test-pwa-';
const SHELL=['./','./index.html','./supabase-js.min.js','./manifest.webmanifest','./logo-shield.png','./logo-full.png','./icons/icon-192.png','./icons/icon-512.png','./icons/icon-maskable-512.png'];
/* S10: per-asset install — one missing asset must not kill the whole
   service worker install. */
self.addEventListener('install',e=>{e.waitUntil(caches.open(CACHE).then(c=>Promise.allSettled(SHELL.map(u=>c.add(u)))).then(()=>self.skipWaiting()));});
/* S10: delete only this build's own older caches (both PWAs
   share an origin and must not delete each other's). */
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith(CACHE_PREFIX)&&k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim()));});
self.addEventListener('fetch',e=>{
  const url=new URL(e.request.url);
  // Never cache Supabase API/auth: always go to network for live data.
  // (supabase-js itself is vendored same-origin as ./supabase-js.min.js
  // and cached in SHELL, so offline cold start works.)
  if(url.hostname.endsWith('supabase.co')){return;}
  // Connectivity probe: network only, never served from cache.
  if(url.searchParams.has('rcprobe')){return;}
  if(e.request.method!=='GET'){return;}
  if(url.origin!==self.location.origin){return;}
  // App shell: network-first, fall back to cache when offline.
  // S10: cache only successful same-origin responses.
  e.respondWith(fetch(e.request).then(r=>{if(r.ok){const copy=r.clone();caches.open(CACHE).then(c=>c.put(e.request,copy));}return r;}).catch(()=>caches.match(e.request).then(m=>m||caches.match('./index.html'))));
});
