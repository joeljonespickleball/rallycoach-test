const CACHE='rallycoach-test-pwa-v49-1';
const SHELL=['./','./index.html','./manifest.webmanifest','./logo-shield.png','./logo-full.png','./icons/icon-192.png','./icons/icon-512.png','./icons/icon-maskable-512.png'];
self.addEventListener('install',e=>{e.waitUntil(caches.open(CACHE).then(c=>c.addAll(SHELL)).then(()=>self.skipWaiting()));});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim()));});
self.addEventListener('fetch',e=>{
  const url=new URL(e.request.url);
  // Never cache Supabase API/auth or the Supabase CDN script: always go to network for live data.
  if(url.hostname.endsWith('supabase.co')||url.hostname.includes('jsdelivr')){return;}
  // Connectivity probe: network only, never served from cache.
  if(url.searchParams.has('rcprobe')){return;}
  if(e.request.method!=='GET'){return;}
  // App shell: network-first, fall back to cache when offline.
  e.respondWith(fetch(e.request).then(r=>{const copy=r.clone();caches.open(CACHE).then(c=>c.put(e.request,copy));return r;}).catch(()=>caches.match(e.request).then(m=>m||caches.match('./index.html'))));
});
