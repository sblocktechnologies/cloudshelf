const STATIC='cloudshelf-static-v8',COMICS='cloudshelf-comics-v1';
const tokens=new Map(),pending=new Map();
self.addEventListener('install',e=>e.waitUntil(caches.open(STATIC).then(c=>c.addAll(['./','app.css','reader-progress-bridge.js','progress-sync.js','progress-ui.js','app.js','manifest.webmanifest']))));
self.addEventListener('activate',e=>e.waitUntil(Promise.all([self.clients.claim(),caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith('cloudshelf-static-')&&k!==STATIC).map(k=>caches.delete(k))))])));
self.addEventListener('message',event=>{if(event.data?.type!=='token')return;const id=event.source?.id;if(!id)return;const token=event.data.token||'';tokens.set(id,token);const waiting=pending.get(event.data.requestId);if(waiting&&waiting.id===id){clearTimeout(waiting.timer);pending.delete(event.data.requestId);waiting.resolve(token)}});
async function tokenFor(event){const id=event.clientId||event.resultingClientId;if(!id)return'';if(tokens.has(id))return tokens.get(id);const client=await self.clients.get(id);if(!client)return'';const requestId=crypto.randomUUID();return new Promise(resolve=>{const timer=setTimeout(()=>{pending.delete(requestId);resolve('')},1500);pending.set(requestId,{id,resolve,timer});client.postMessage({type:'token-request',requestId})})}
self.addEventListener('fetch',event=>{
 const url=new URL(event.request.url);
 if(url.origin===location.origin&&url.pathname.startsWith('/api/v1/')){
  event.respondWith((async()=>{
   const pages=event.request.method==='GET'&&url.pathname.includes('/pages/');
   const cache=pages?await caches.open(COMICS):null;
   const hit=cache&&await cache.match(event.request);if(hit)return hit;
   const headers=new Headers(event.request.headers),token=await tokenFor(event);
   if(token&&!headers.has('Authorization'))headers.set('Authorization',`Bearer ${token}`);
   // Image requests start as no-cors. Upgrade same-origin requests so the
   // browser does not strip the authorization header. Never forward it.
   const response=await fetch(new Request(event.request,{headers,mode:'same-origin',redirect:'error'}));
   if(cache&&response.ok)await cache.put(event.request,response.clone());
   return response;
  })());
 }else if(event.request.method==='GET')event.respondWith(fetch(event.request).catch(async()=>(await caches.open(STATIC)).match(event.request)));
});
