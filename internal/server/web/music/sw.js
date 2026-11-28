// CloudShelf Music service worker.
//
// 1. Adds the tab's bearer token to same-origin /api/v1/ requests. The token
//    lives only in the page's session storage; the worker asks the page for
//    it when it has none for that client.
// 2. Caches the static shell for offline starts.
// 3. Offline favorites: on request from the page it downloads the favorite
//    tracks' audio, covers and lyrics into Cache Storage and serves them when
//    the network fails. Catalog GETs are also kept so the library opens offline.

const STATIC_CACHE = 'cloudshelf-music-static-v5';
const API_CACHE = 'cloudshelf-music-api-v1';
const AUDIO_CACHE = 'cloudshelf-music-audio-v1';
const STATIC_ASSETS = ['./', 'music.css', 'music.js', 'manifest.webmanifest', 'icon-192.png', 'icon-512.png'];
const MAX_OFFLINE_TRACKS = 200;
const AUDIO_PATH = /^\/api\/v1\/items\/[^/]+\/files\/[^/]+\/content$/;
const CATALOG_PATH = /^\/api\/v1\/(libraries(\/[^/]+\/items)?|music\/state|items\/[^/]+\/(lyrics|assets\/.+))$/;

const tokens = new Map(), pendingTokens = new Map();

self.addEventListener('install', event => {
  event.waitUntil(caches.open(STATIC_CACHE).then(cache => cache.addAll(STATIC_ASSETS)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', event => {
  event.waitUntil(Promise.all([
    self.clients.claim(),
    caches.keys().then(keys => Promise.all(keys.filter(key => key.startsWith('cloudshelf-music-static-') && key !== STATIC_CACHE).map(key => caches.delete(key)))),
  ]));
});

self.addEventListener('message', event => {
  const data = event.data || {};
  const clientId = event.source?.id;
  if (data.type === 'token') {
    if (!clientId) return;
    const token = data.token || '';
    tokens.set(clientId, token);
    const pending = pendingTokens.get(data.requestId);
    if (pending && pending.clientId === clientId) { clearTimeout(pending.timer); pendingTokens.delete(data.requestId); pending.resolve(token); }
  } else if (data.type === 'cache-favorites') {
    const token = data.token || tokens.get(clientId) || '';
    event.waitUntil(cacheFavorites(event.source, data.audio || [], data.extras || [], token));
  } else if (data.type === 'clear-favorites') {
    event.waitUntil(caches.delete(AUDIO_CACHE));
  }
});

async function tokenFor(event) {
  const clientId = event.clientId || event.resultingClientId;
  if (!clientId) return '';
  if (tokens.has(clientId)) return tokens.get(clientId);
  const client = await self.clients.get(clientId);
  if (!client) return '';
  const requestId = crypto.randomUUID();
  return new Promise(resolve => {
    const timer = setTimeout(() => { pendingTokens.delete(requestId); resolve(''); }, 1500);
    pendingTokens.set(requestId, {clientId, resolve, timer});
    client.postMessage({type: 'token-request', requestId});
  });
}

self.addEventListener('fetch', event => {
  const url = new URL(event.request.url);
  if (url.origin === self.location.origin && url.pathname.startsWith('/api/v1/')) {
    event.respondWith(apiRequest(event, url));
    return;
  }
  if (event.request.method === 'GET') event.respondWith(fetch(event.request).catch(() => caches.match(event.request)));
});

async function apiRequest(event, url) {
  const request = event.request;
  const headers = new Headers(request.headers);
  const token = await tokenFor(event);
  if (token) headers.set('Authorization', `Bearer ${token}`);
  const isAudio = AUDIO_PATH.test(url.pathname);
  const isCatalog = request.method === 'GET' && CATALOG_PATH.test(url.pathname);
  try {
    // Image and audio requests start as no-cors, which drops the
    // Authorization header. Same-origin mode keeps it; never follow a redirect
    // with it.
    const response = await fetch(new Request(request, {headers, mode: 'same-origin', redirect: 'error'}));
    if (isCatalog && response.status === 200) {
      const cache = await caches.open(API_CACHE);
      cache.put(url.href, response.clone()).catch(() => {});
    }
    return response;
  } catch (error) {
    if (request.method !== 'GET') throw error;
    const cached = await caches.match(url.href, {cacheName: isAudio ? AUDIO_CACHE : API_CACHE});
    if (!cached) throw error;
    return isAudio ? rangeResponse(cached, request) : cached;
  }
}

// Media elements ask for byte ranges, so a cached full file is sliced to
// answer the request with a 206 like the server would.
async function rangeResponse(cached, request) {
  const blob = await cached.blob();
  const type = cached.headers.get('Content-Type') || 'application/octet-stream';
  const range = /bytes=(\d*)-(\d*)/.exec(request.headers.get('Range') || '');
  if (!range) return new Response(blob, {status: 200, headers: {'Content-Type': type, 'Content-Length': String(blob.size), 'Accept-Ranges': 'bytes'}});
  let start = range[1] ? Number(range[1]) : NaN, end = range[2] ? Number(range[2]) : NaN;
  if (Number.isNaN(start)) { start = Math.max(0, blob.size - end); end = blob.size - 1; }
  else if (Number.isNaN(end) || end >= blob.size) end = blob.size - 1;
  if (start > end || start >= blob.size) return new Response(null, {status: 416, headers: {'Content-Range': `bytes */${blob.size}`}});
  const part = blob.slice(start, end + 1);
  return new Response(part, {status: 206, headers: {'Content-Type': type, 'Content-Length': String(part.size), 'Content-Range': `bytes ${start}-${end}/${blob.size}`, 'Accept-Ranges': 'bytes'}});
}

// Downloads up to MAX_OFFLINE_TRACKS favorite tracks, keeps covers and lyrics
// beside the catalog, and drops cached audio that is no longer a favorite.
// Already cached files are skipped, so an interrupted run resumes next time.
async function cacheFavorites(client, audioUrls, extraUrls, token) {
  const wanted = [...new Set(audioUrls.map(absolute))].slice(0, MAX_OFFLINE_TRACKS);
  const headers = token ? {Authorization: `Bearer ${token}`} : {};
  const audioCache = await caches.open(AUDIO_CACHE);
  const apiCache = await caches.open(API_CACHE);
  for (const key of await audioCache.keys()) if (!wanted.includes(key.url)) await audioCache.delete(key);
  let cached = 0;
  const report = running => client?.postMessage({type: 'favorites-cache', cached, total: wanted.length, running});
  report(true);
  for (const url of wanted) {
    if (await audioCache.match(url)) { cached++; continue; }
    try {
      const response = await fetch(url, {headers});
      if (response.status === 200) { await audioCache.put(url, response); cached++; report(true); }
    } catch {}
  }
  for (const url of new Set(extraUrls.map(absolute))) {
    if (await apiCache.match(url)) continue;
    try {
      const response = await fetch(url, {headers});
      if (response.status === 200) await apiCache.put(url, response);
    } catch {}
  }
  report(false);
}

function absolute(url) { return new URL(url, self.location.origin).href; }
