// CloudShelf Music web player. Plain JavaScript, no dependencies.
//
// Sections: state, auth and service worker, API, library model, small DOM
// helpers, views, playlist editor, queue model, transport, seek bar,
// loudness, lyrics, offline favorites, persistence, wiring.

const $ = selector => document.querySelector(selector);
const audio = $('#audio'), content = $('#content'), status = $('#status');

// ---------------------------------------------------------------- State

const STORAGE_KEY = 'cloudshelfMusicPlayer';
const OFFLINE_KEY = 'cloudshelfMusicOffline';
const savedState = readSaved();

let token = sessionStorage.getItem('cloudshelfMusicToken') || '';
let tracks = [], trackById = new Map();
let musicState = {favorites: [], playlists: [], history: []};
let view = 'albums', query = '', artistFilter = '', restored = false;

const player = {
  queue: [],            // track ids in queue order
  index: -1,            // queue position of the current track
  order: [],            // queue positions in shuffled play order
  repeat: ['off', 'all', 'one'].includes(savedState.repeat) ? savedState.repeat : 'off',
  shuffle: !!savedState.shuffle,
  normalize: savedState.normalize !== false,
  showRemaining: savedState.showRemaining !== false,
  lyricsOpen: !!savedState.lyricsOpen,
  intent: false,        // the user wants audio to be playing
  buffering: false,     // intent is set but audio is not flowing yet
  switching: false,     // a new source is loading; ignore pause events meanwhile
  seeking: false,       // the seek bar is being dragged
  error: '',
  retried: false,       // one automatic retry per source for network errors
  lastPosition: 0,
};

audio.volume = Number.isFinite(savedState.volume) ? savedState.volume : 1;
$('#volume').value = audio.volume;

function readSaved() {
  try { return JSON.parse(localStorage.getItem(STORAGE_KEY) || '{}') || {}; } catch { return {}; }
}

// ------------------------------------------- Auth and service worker

function sendWorkerToken(worker, requestId) { worker?.postMessage({type: 'token', token, requestId}); }

if ('serviceWorker' in navigator) {
  navigator.serviceWorker.addEventListener('message', event => {
    const data = event.data || {};
    if (data.type === 'token-request') sendWorkerToken(event.source, data.requestId);
    else if (data.type === 'favorites-cache') onOfflineStatus(data);
  });
}

async function installWorker() {
  if (!('serviceWorker' in navigator)) return;
  const registration = await navigator.serviceWorker.register('sw.js');
  await navigator.serviceWorker.ready;
  if (!navigator.serviceWorker.controller) {
    await Promise.race([
      new Promise(resolve => navigator.serviceWorker.addEventListener('controllerchange', resolve, {once: true})),
      new Promise(resolve => setTimeout(resolve, 1500)),
    ]);
  }
  sendWorkerToken(navigator.serviceWorker.controller || registration.active);
}

// ------------------------------------------------------------------ API

function headers() { return token ? {Authorization: `Bearer ${token}`} : {}; }

async function api(path, options = {}) {
  const requestHeaders = {...headers(), ...(options.body ? {'Content-Type': 'application/json'} : {})};
  const response = await fetch(path, {...options, headers: requestHeaders});
  if (response.status === 401) { $('#authDialog').showModal(); throw new Error('An access token is required'); }
  if (!response.ok) {
    const body = await response.json().catch(() => ({data: {}}));
    const error = new Error(body.data?.error || `CloudShelf returned HTTP ${response.status}`);
    error.status = response.status;
    throw error;
  }
  if (response.status === 204) return null;
  return (await response.json()).data;
}

async function load() {
  status.textContent = 'Loading your music library...';
  try {
    // A blocked or stuck worker must not hold the library: it only adds offline favorites.
    await Promise.race([installWorker().catch(() => {}), new Promise(resolve => setTimeout(resolve, 3000))]);
    const libraries = (await api('/api/v1/libraries')).filter(l => l.type === 'music');
    if (!libraries.length) throw new Error('No music library is configured');
    const catalogs = await Promise.all(libraries.map(l => api(`/api/v1/libraries/${encodeURIComponent(l.id)}/items`)));
    tracks = catalogs.flatMap(c => c.items).filter(item => item.media?.music);
    trackById = new Map(tracks.map(item => [item.id, item]));
    musicState = await api('/api/v1/music/state');
    restoreQueue();
    status.textContent = `${tracks.length} tracks in ${albumGroups().length} albums`;
    render();
    syncOfflineFavorites();
  } catch (error) {
    status.textContent = error.message;
    content.innerHTML = '<p class="empty">The music library is unavailable.</p>';
  }
}

async function refreshState() { musicState = await api('/api/v1/music/state'); render(); syncOfflineFavorites(); }

// -------------------------------------------------------- Library model

function music(item) { return item.media.music; }
function art(item) { return item.assets?.cover?.[0] || ''; }
function artistName(item) { const value = music(item); return value.albumArtist || value.artist || 'Unknown Artist'; }
function artistGroupId(item) { return `${item.libraryId}\0${music(item).artistId || artistName(item)}`; }
function albumKey(item) { return `${item.libraryId}\0${music(item).albumId || `${artistName(item)}\0${music(item).album}`}`; }
function trackSource(item) { return item.files?.find(file => file.role === 'primary')?.contentUrl || item.fileUrl || ''; }
function subtitle(item) { return `${music(item).artist || artistName(item)} · ${music(item).album || ''}`; }
function currentItem() { return trackById.get(player.queue[player.index]); }

function albumGroups(values = tracks) {
  const groups = new Map();
  for (const item of values) {
    const key = albumKey(item);
    if (!groups.has(key)) groups.set(key, {id: key, name: music(item).album || 'Unknown Album', artist: artistName(item), art: art(item), tracks: []});
    groups.get(key).tracks.push(item);
  }
  return [...groups.values()].map(group => ({...group, tracks: sortAlbum(group.tracks)}))
    .sort((a, b) => a.artist.localeCompare(b.artist) || a.name.localeCompare(b.name));
}

function artistGroups(values = tracks) {
  const groups = new Map();
  for (const item of values) {
    const key = artistGroupId(item);
    if (!groups.has(key)) groups.set(key, {id: key, name: artistName(item), art: item.assets?.background?.[0] || art(item), tracks: []});
    groups.get(key).tracks.push(item);
  }
  return [...groups.values()].sort((a, b) => a.name.localeCompare(b.name));
}

function sortAlbum(values) {
  return [...values].sort((a, b) => (music(a).discNumber || 1) - (music(b).discNumber || 1) || (music(a).trackNumber || 0) - (music(b).trackNumber || 0) || a.title.localeCompare(b.title));
}

function sortLibrary(values) {
  return [...values].sort((a, b) => artistName(a).localeCompare(artistName(b)) || (music(a).album || '').localeCompare(music(b).album || '') || (music(a).discNumber || 1) - (music(b).discNumber || 1) || (music(a).trackNumber || 0) - (music(b).trackNumber || 0));
}

function filtered() {
  const needle = query.trim().toLowerCase();
  return tracks.filter(item => (!artistFilter || artistGroupId(item) === artistFilter)
    && (!needle || [item.title, music(item).artist, music(item).albumArtist, music(item).album, ...(music(item).genres || [])].join(' ').toLowerCase().includes(needle)));
}

function favoriteItems() { return musicState.favorites.map(id => trackById.get(id)).filter(Boolean); }

// ---------------------------------------------------------- DOM helpers

function node(name, className, text) {
  const value = document.createElement(name);
  if (className) value.className = className;
  if (text !== undefined) value.textContent = text;
  return value;
}

function image(url, className = 'art') {
  if (!url) return node('div', `${className} placeholder`, '♪');
  const value = node('img', className);
  value.src = url; value.alt = ''; value.loading = 'lazy';
  return value;
}

function action(text, handler, className = '', title = '') {
  const button = node('button', className, text);
  button.type = 'button';
  if (title) button.title = title;
  button.onclick = event => { event.stopPropagation(); handler(event); };
  return button;
}

// An inline name form used for creating, renaming and saving playlists.
function inlineForm({value = '', placeholder = 'Playlist name', submitLabel = 'Save', onSubmit, onCancel}) {
  const form = node('form', 'inline');
  const input = node('input');
  input.type = 'text'; input.value = value; input.placeholder = placeholder; input.maxLength = 100; input.required = true;
  input.setAttribute('aria-label', placeholder);
  const error = node('span', 'error');
  const submit = node('button', 'primary', submitLabel); submit.type = 'submit';
  const cancel = action('Cancel', () => onCancel?.(), 'quiet');
  form.append(input, submit, cancel, error);
  form.onclick = event => event.stopPropagation();
  form.onsubmit = async event => {
    event.preventDefault();
    const name = input.value.trim();
    if (!name) { input.focus(); return; }
    submit.disabled = true;
    try { await onSubmit(name); } catch (failure) { error.textContent = failure.message; submit.disabled = false; }
  };
  input.onkeydown = event => { if (event.key === 'Escape') { event.preventDefault(); onCancel?.(); } };
  setTimeout(() => input.focus(), 0);
  return form;
}

// Replaces a container's children with a yes/no confirmation.
function confirmInline(container, text, confirmLabel, onConfirm) {
  const previous = [...container.childNodes];
  const restore = () => container.replaceChildren(...previous);
  const box = node('div', 'confirm');
  box.append(node('span', '', text), action(confirmLabel, async () => {
    try { await onConfirm(); } catch (failure) { box.replaceChildren(node('span', '', failure.message), action('Cancel', restore, 'quiet')); }
  }, 'danger'), action('Cancel', restore, 'quiet'));
  box.onclick = event => event.stopPropagation();
  container.replaceChildren(box);
  box.querySelector('button').focus();
}

// A small floating menu anchored under a button. One is open at a time.
let openPopover = null;

function closePopover() {
  if (!openPopover) return;
  openPopover.box.remove();
  document.removeEventListener('pointerdown', openPopover.outside, true);
  document.removeEventListener('keydown', openPopover.escape, true);
  window.removeEventListener('resize', closePopover);
  openPopover = null;
}

function popover(anchor, build) {
  closePopover();
  const box = node('div', 'popover');
  box.setAttribute('role', 'menu');
  box.onclick = event => event.stopPropagation();
  build(box);
  document.body.append(box);
  const rect = anchor.getBoundingClientRect();
  box.style.left = `${Math.max(8, Math.min(rect.left, innerWidth - box.offsetWidth - 8))}px`;
  box.style.top = `${Math.max(8, Math.min(rect.bottom + 4, innerHeight - box.offsetHeight - 8))}px`;
  const outside = event => { if (!box.contains(event.target) && event.target !== anchor) closePopover(); };
  const escape = event => { if (event.key === 'Escape') { closePopover(); anchor.focus(); } };
  document.addEventListener('pointerdown', outside, true);
  document.addEventListener('keydown', escape, true);
  window.addEventListener('resize', closePopover);
  openPopover = {box, outside, escape};
  box.querySelector('button, input')?.focus();
}

function menuItem(box, text, handler, className = '') {
  const button = action(text, () => { closePopover(); handler(); }, className);
  button.setAttribute('role', 'menuitem');
  box.append(button);
  return button;
}

// Shared HTML5 drag-and-drop reordering for queue and playlist rows.
function makeSortable(list, onMove) {
  let from = -1;
  const clear = () => list.querySelectorAll('.drop-before, .drop-after').forEach(row => row.classList.remove('drop-before', 'drop-after'));
  for (const row of list.querySelectorAll('.track[data-index]')) {
    row.draggable = true;
    row.addEventListener('dragstart', event => {
      from = Number(row.dataset.index);
      row.classList.add('dragging');
      event.dataTransfer.effectAllowed = 'move';
      event.dataTransfer.setData('text/plain', String(from));
    });
    row.addEventListener('dragend', () => { row.classList.remove('dragging'); clear(); from = -1; });
    row.addEventListener('dragover', event => {
      if (from < 0) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = 'move';
      const before = event.clientY < row.getBoundingClientRect().top + row.offsetHeight / 2;
      clear();
      row.classList.add(before ? 'drop-before' : 'drop-after');
    });
    row.addEventListener('drop', event => {
      if (from < 0) return;
      event.preventDefault();
      const before = event.clientY < row.getBoundingClientRect().top + row.offsetHeight / 2;
      let to = Number(row.dataset.index) + (before ? 0 : 1);
      if (to > from) to--;
      clear();
      if (to !== from) onMove(from, to);
    });
  }
}

// ---------------------------------------------------------------- Views

function render() {
  closePopover();
  document.querySelectorAll('nav button').forEach(button => button.classList.toggle('active', button.dataset.view === view));
  content.replaceChildren();
  const values = filtered();
  if (view === 'artists') renderArtists(values);
  else if (view === 'albums') renderAlbums(albumGroups(values));
  else if (view.startsWith('album:')) renderAlbum(albumGroups().find(album => album.id === view.slice(6)));
  else if (view === 'favorites') renderFavorites(sortLibrary(values.filter(item => musicState.favorites.includes(item.id))));
  else if (view === 'playlists') renderPlaylists();
  else if (view.startsWith('playlist:')) renderPlaylist(musicState.playlists.find(value => value.id === view.slice(9)));
  else if (view === 'recent') renderRecent();
  else if (view === 'tracks') renderTracks(sortLibrary(values));
  else renderQueue();
  if (!content.children.length) content.append(node('p', 'empty', 'No music matches the current view.'));
}

function renderArtists(values) {
  const root = node('div', 'grid');
  for (const artist of artistGroups(values)) {
    const card = node('article', 'card');
    card.append(image(artist.art), node('h2', '', artist.name), node('p', '', `${albumGroups(artist.tracks).length} albums · ${artist.tracks.length} tracks`));
    card.tabIndex = 0;
    card.onclick = () => { artistFilter = artist.id; view = 'albums'; render(); };
    card.onkeydown = event => { if (event.key === 'Enter') { event.preventDefault(); card.click(); } };
    root.append(card);
  }
  content.append(root);
}

function renderAlbums(groups) {
  const root = node('div', 'grid');
  for (const album of groups) {
    const card = node('article', 'card jewel');
    card.append(image(album.art), node('h2', '', album.name), node('p', '', `${album.artist} · ${album.tracks.length} tracks`));
    const actions = node('div', 'actions');
    actions.append(
      action('Open', () => { view = `album:${album.id}`; render(); }, 'primary'),
      action('Play', () => playItems(album.tracks, 0)),
      action('Queue', () => appendQueue(album.tracks)),
      action('⋯', event => queueMenu(event.currentTarget, album.tracks), 'more', 'More'),
    );
    card.append(actions);
    card.onclick = () => { view = `album:${album.id}`; render(); };
    root.append(card);
  }
  content.append(root);
}

function collectionToolbar(items, playLabel = 'Play all') {
  const bar = node('div', 'toolbar');
  bar.append(
    action(playLabel, () => playItems(items, 0), 'primary'),
    action('Shuffle', () => playItems(items, 0, true)),
    action('Play next', () => insertNext(items)),
    action('Add to queue', () => appendQueue(items)),
  );
  return bar;
}

function renderAlbum(album) {
  if (!album) return;
  const heading = node('div', 'album-detail');
  heading.append(image(album.art), node('h1', '', album.name), node('p', '', `${album.artist} · ${album.tracks.length} tracks`), collectionToolbar(album.tracks, 'Play album'));
  content.append(heading);
  renderTracks(album.tracks);
}

function renderFavorites(items) {
  const bar = collectionToolbar(items);
  const toggle = node('label', 'toggle');
  const box = node('input'); box.type = 'checkbox'; box.checked = offline.enabled;
  box.onchange = () => setOfflineFavorites(box.checked);
  toggle.append(box, node('span', '', 'Offline favorites'));
  const note = node('span', 'note'); note.id = 'offlineNote';
  bar.append(toggle, note);
  content.append(bar);
  renderOfflineNote();
  renderTracks(items);
}

function renderRecent() {
  const items = musicState.history.map(entry => trackById.get(entry.trackId)).filter(Boolean);
  if (items.length) content.append(collectionToolbar(items));
  renderTracks(items);
}

// Track rows. `values` is the list a row's Play button starts from.
function renderTracks(values, playlist = null) {
  const root = node('div', 'list');
  const current = currentItem();
  values.forEach((item, index) => {
    const row = node('article', 'track');
    row.dataset.index = String(index);
    row.dataset.id = item.id;
    if (item === current) row.classList.add('current');
    const label = node('div');
    label.append(node('strong', '', item.title), node('span', '', subtitle(item)));
    const number = node('span', 'number', music(item).trackNumber ? String(music(item).trackNumber) : '');
    const actions = node('div', 'row-actions');
    const favorite = musicState.favorites.includes(item.id);
    const fav = action(favorite ? '♥' : '♡', () => toggleFavorite(item), 'fav', favorite ? 'Remove from favorites' : 'Add to favorites');
    fav.setAttribute('aria-pressed', String(favorite));
    actions.append(
      action(item === current && player.intent ? 'Pause' : 'Play', () => playRow(values, index), 'primary'),
      fav,
      action('⋯', event => trackMenu(event.currentTarget, item, {playlist, values, index}), 'more', 'More'),
    );
    if (playlist) row.prepend(node('span', 'handle', '⋮⋮'));
    row.append(image(art(item)), label, number, actions);
    root.append(row);
  });
  if (playlist) {
    root.classList.add('sortable');
    makeSortable(root, (from, to) => {
      const trackIds = [...playlist.trackIds];
      trackIds.splice(to, 0, trackIds.splice(from, 1)[0]);
      savePlaylistTracks(playlist, trackIds);
    });
  }
  if (root.children.length) content.append(root);
}

function playRow(values, index) {
  const item = values[index];
  if (item === currentItem()) { togglePlay(); return; }
  const queuePosition = sameList(values) ? index : -1;
  if (queuePosition >= 0) loadTrack(queuePosition);
  else playItems(values, index);
}

function sameList(values) {
  return values.length === player.queue.length && values.every((item, index) => item.id === player.queue[index]);
}

function trackMenu(anchor, item, {playlist, values, index}) {
  popover(anchor, box => {
    box.append(node('div', 'heading', item.title));
    menuItem(box, 'Play next', () => insertNext([item]));
    menuItem(box, 'Add to queue', () => appendQueue([item]));
    menuItem(box, 'Add to playlist...', () => addToPlaylistMenu(anchor, item));
    const albumId = albumKey(item);
    if (!view.startsWith('album:')) menuItem(box, 'Go to album', () => { view = `album:${albumId}`; render(); });
    if (playlist) {
      if (index > 0) menuItem(box, 'Move up', () => movePlaylistTrack(playlist, index, index - 1));
      if (index < values.length - 1) menuItem(box, 'Move down', () => movePlaylistTrack(playlist, index, index + 1));
      menuItem(box, 'Remove from playlist', () => savePlaylistTracks(playlist, playlist.trackIds.filter(id => id !== item.id)));
    }
  });
}

function queueMenu(anchor, items) {
  popover(anchor, box => {
    menuItem(box, 'Play next', () => insertNext(items));
    menuItem(box, 'Add to queue', () => appendQueue(items));
    menuItem(box, 'Shuffle', () => playItems(items, 0, true));
  });
}

// ------------------------------------------------------ Playlist editor

async function createPlaylist(name, trackIds = []) {
  const playlist = await api('/api/v1/music/playlists', {method: 'POST', body: JSON.stringify({name})});
  const unique = [...new Set(trackIds)];
  if (unique.length && playlist?.id) await api(`/api/v1/music/playlists/${encodeURIComponent(playlist.id)}/tracks`, {method: 'PUT', body: JSON.stringify({trackIds: unique})});
  return playlist;
}

async function renamePlaylist(playlist, name) {
  await api(`/api/v1/music/playlists/${encodeURIComponent(playlist.id)}`, {method: 'PUT', body: JSON.stringify({name})});
  await refreshState();
}

async function deletePlaylist(playlist) {
  await api(`/api/v1/music/playlists/${encodeURIComponent(playlist.id)}`, {method: 'DELETE'});
  if (view === `playlist:${playlist.id}`) view = 'playlists';
  await refreshState();
}

async function savePlaylistTracks(playlist, trackIds) {
  if (!trackIds.length) {
    // The API rejects an empty list, so an emptied playlist keeps one call per removal until the last.
    await api(`/api/v1/music/playlists/${encodeURIComponent(playlist.id)}/tracks`, {method: 'PUT', body: JSON.stringify({trackIds: []})}).catch(error => { status.textContent = error.message; });
  } else {
    await api(`/api/v1/music/playlists/${encodeURIComponent(playlist.id)}/tracks`, {method: 'PUT', body: JSON.stringify({trackIds})}).catch(error => { status.textContent = error.message; });
  }
  await refreshState();
}

function movePlaylistTrack(playlist, from, to) {
  const trackIds = [...playlist.trackIds];
  trackIds.splice(to, 0, trackIds.splice(from, 1)[0]);
  savePlaylistTracks(playlist, trackIds);
}

function renderPlaylists() {
  const bar = node('div', 'toolbar');
  const create = action('New playlist', () => {
    bar.replaceChildren(inlineForm({
      placeholder: 'New playlist name', submitLabel: 'Create',
      onSubmit: async name => { await createPlaylist(name); await refreshState(); },
      onCancel: () => bar.replaceChildren(create),
    }));
  }, 'primary');
  bar.append(create);
  content.append(bar);
  const root = node('div', 'list');
  for (const playlist of musicState.playlists) {
    const row = node('article', 'track');
    const label = node('div');
    label.append(node('strong', '', playlist.name), node('span', '', `${playlist.trackIds.length} tracks`));
    const actions = node('div', 'row-actions');
    actions.append(
      action('Open', () => { view = `playlist:${playlist.id}`; render(); }, 'primary'),
      action('Play', () => playItems(playlistItems(playlist), 0)),
      action('⋯', event => playlistMenu(event.currentTarget, playlist, row), 'more', 'More'),
    );
    row.append(image(art(playlistItems(playlist)[0] || {assets: {}})), label, node('span', 'number', ''), actions);
    row.onclick = () => { view = `playlist:${playlist.id}`; render(); };
    root.append(row);
  }
  content.append(root);
}

function playlistItems(playlist) { return playlist.trackIds.map(id => trackById.get(id)).filter(Boolean); }

function playlistMenu(anchor, playlist, container) {
  const items = playlistItems(playlist);
  popover(anchor, box => {
    box.append(node('div', 'heading', playlist.name));
    menuItem(box, 'Shuffle', () => playItems(items, 0, true));
    menuItem(box, 'Play next', () => insertNext(items));
    menuItem(box, 'Add to queue', () => appendQueue(items));
    menuItem(box, 'Rename', () => startRename(playlist, container));
    menuItem(box, 'Delete', () => confirmInline(container, `Delete "${playlist.name}"?`, 'Delete', () => deletePlaylist(playlist)));
  });
}

function startRename(playlist, container) {
  const previous = [...container.childNodes];
  container.replaceChildren(inlineForm({
    value: playlist.name, placeholder: 'Playlist name', submitLabel: 'Rename',
    onSubmit: name => renamePlaylist(playlist, name),
    onCancel: () => container.replaceChildren(...previous),
  }));
}

function renderPlaylist(playlist) {
  if (!playlist) return;
  const items = playlistItems(playlist);
  const heading = node('div', 'album-detail');
  const title = node('div');
  title.append(node('h1', '', playlist.name), node('p', '', `${items.length} tracks · drag rows to reorder`));
  const bar = collectionToolbar(items, 'Play playlist');
  bar.append(
    action('Rename', () => startRename(playlist, title)),
    action('Delete', () => confirmInline(bar, `Delete "${playlist.name}"?`, 'Delete', () => deletePlaylist(playlist))),
  );
  heading.append(image(art(items[0] || {assets: {}})), title, bar);
  content.append(heading);
  renderTracks(items, playlist);
}

function addToPlaylistMenu(anchor, item) {
  popover(anchor, box => {
    box.append(node('div', 'heading', 'Add to playlist'));
    for (const playlist of musicState.playlists) {
      const has = playlist.trackIds.includes(item.id);
      const button = menuItem(box, has ? `${playlist.name} ✓` : playlist.name, async () => {
        if (has) return;
        try { await savePlaylistTracks(playlist, [...playlist.trackIds, item.id]); status.textContent = `Added to ${playlist.name}`; } catch (error) { status.textContent = error.message; }
      }, has ? 'done' : '');
      if (has) button.title = 'Already in this playlist';
    }
    const create = menuItem(box, 'New playlist...', () => {});
    create.onclick = event => {
      event.stopPropagation();
      create.replaceWith(inlineForm({
        placeholder: 'New playlist name', submitLabel: 'Create',
        onSubmit: async name => { await createPlaylist(name, [item.id]); closePopover(); status.textContent = `Added to ${name}`; await refreshState(); },
        onCancel: closePopover,
      }));
    };
  });
}

async function toggleFavorite(item) {
  const favorite = musicState.favorites.includes(item.id);
  try {
    await api(`/api/v1/music/favorites/${encodeURIComponent(item.id)}`, {method: favorite ? 'DELETE' : 'PUT'});
    await refreshState();
  } catch (error) { status.textContent = error.message; }
}

// ---------------------------------------------------------- Queue model
//
// `player.queue` holds track ids. `player.order` holds queue positions in the
// order they play when shuffle is on; it is rebuilt whenever the queue changes
// so that a shuffled pass never repeats a track. Tracks already played in the
// current pass stay in front of the current one.

function shuffled(values) {
  const result = [...values];
  for (let i = result.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [result[i], result[j]] = [result[j], result[i]]; }
  return result;
}

function rebuildOrder(playedIds = []) {
  const positions = player.queue.map((_, index) => index);
  if (player.index < 0) { player.order = shuffled(positions); return; }
  const remaining = new Map();
  for (const id of playedIds) remaining.set(id, (remaining.get(id) || 0) + 1);
  const played = [], rest = [];
  for (const index of positions) {
    if (index === player.index) continue;
    const id = player.queue[index];
    if (remaining.get(id) > 0) { remaining.set(id, remaining.get(id) - 1); played.push(index); } else rest.push(index);
  }
  player.order = [...played, player.index, ...shuffled(rest)];
}

function playedIds() {
  const position = player.order.indexOf(player.index);
  return position > 0 ? player.order.slice(0, position).map(index => player.queue[index]) : [];
}

// Applies a structural change to the queue and keeps index and order consistent.
function mutateQueue(change) {
  const played = playedIds();
  change();
  if (player.index >= player.queue.length) player.index = player.queue.length - 1;
  rebuildOrder(played);
  save();
  if (view === 'queue') render();
}

function playItems(items, index, shuffle = false) {
  if (!items.length) return;
  if (shuffle && !player.shuffle) setShuffle(true);
  player.queue = items.map(item => item.id);
  // The chosen track plays first; with shuffle on, the rest follow in random order.
  player.index = shuffle ? Math.floor(Math.random() * items.length) : index;
  rebuildOrder();
  loadTrack(player.index);
}

// Moves queue positions right behind the current track in the shuffled order.
function placeNextInOrder(indices) {
  if (!player.shuffle || player.index < 0) return;
  player.order = player.order.filter(index => !indices.includes(index));
  player.order.splice(player.order.indexOf(player.index) + 1, 0, ...indices);
  save();
  if (view === 'queue') render();
}

function appendQueue(items) {
  if (!items.length) return;
  mutateQueue(() => { player.queue.push(...items.map(item => item.id)); });
  if (player.index < 0) loadTrack(0, 0, false);
  status.textContent = items.length === 1 ? `Added "${items[0].title}" to the queue` : `Added ${items.length} tracks to the queue`;
}

function insertNext(items) {
  if (!items.length) return;
  mutateQueue(() => { player.queue.splice(player.index + 1, 0, ...items.map(item => item.id)); });
  // Play next means next even when shuffling.
  placeNextInOrder(items.map((_, offset) => player.index + 1 + offset));
  if (player.index < 0) loadTrack(0, 0, false);
  status.textContent = items.length === 1 ? `"${items[0].title}" plays next` : `${items.length} tracks play next`;
}

function removeQueueItem(index) {
  const removingCurrent = index === player.index;
  const wasPlaying = player.intent;
  mutateQueue(() => {
    player.queue.splice(index, 1);
    if (index < player.index) player.index--;
  });
  if (!removingCurrent) return;
  if (!player.queue.length) { clearQueue(); return; }
  // mutateQueue left the index on the item that followed the removed one, or on the new last item.
  loadTrack(player.index, 0, wasPlaying);
}

function playNextInQueue(index) {
  const to = index < player.index ? player.index : player.index + 1;
  moveQueueItem(index, to);
  placeNextInOrder([to]);
}

function moveQueueItem(from, to) {
  mutateQueue(() => {
    const [id] = player.queue.splice(from, 1);
    player.queue.splice(to, 0, id);
    if (player.index === from) player.index = to;
    else if (from < player.index && to >= player.index) player.index--;
    else if (from > player.index && to <= player.index) player.index++;
  });
}

function clearQueue() {
  player.queue = []; player.index = -1; player.order = [];
  player.intent = false; player.buffering = false; player.error = ''; player.lastPosition = 0;
  audio.pause();
  audio.removeAttribute('src');
  audio.load();
  updateNow(null);
  applyGain(null);
  loadLyrics(null);
  hideMessage();
  renderTransport();
  updateProgress();
  save();
  if (view === 'queue') render();
}

function setShuffle(value) {
  player.shuffle = value;
  if (value) rebuildOrder();
  $('#shuffle').classList.toggle('active', value);
  $('#shuffle').setAttribute('aria-pressed', String(value));
  save();
}

function setRepeat(value) {
  player.repeat = value;
  $('#repeat').textContent = `Repeat: ${value}`;
  $('#repeat').classList.toggle('active', value !== 'off');
  save();
}

// Next queue position after `delta` steps, or -1 at the end with repeat off.
function stepIndex(delta, wrap) {
  if (!player.queue.length) return -1;
  if (player.shuffle) {
    const position = player.order.indexOf(player.index) + delta;
    if (position >= 0 && position < player.order.length) return player.order[position];
    if (!wrap) return -1;
    if (delta > 0) {
      // A new shuffled pass that does not start with the track that just finished.
      player.order = shuffled(player.queue.map((_, index) => index));
      if (player.order.length > 1 && player.order[0] === player.index) [player.order[0], player.order[player.order.length - 1]] = [player.order[player.order.length - 1], player.order[0]];
      return player.order[0];
    }
    return player.order[player.order.length - 1];
  }
  const index = player.index + delta;
  if (index >= 0 && index < player.queue.length) return index;
  return wrap ? (index + player.queue.length) % player.queue.length : -1;
}

function next() { const index = stepIndex(1, true); if (index >= 0) loadTrack(index); }

function previous() {
  if (audio.currentTime > 3) { seekTo(0); return; }
  const index = stepIndex(-1, true);
  if (index >= 0) loadTrack(index);
}

function renderQueue() {
  const bar = node('div', 'toolbar');
  const saveButton = action('Save as playlist', () => {
    bar.replaceChildren(inlineForm({
      placeholder: 'Playlist name', submitLabel: 'Save',
      onSubmit: async name => { await createPlaylist(name, player.queue); status.textContent = `Saved the queue as ${name}`; await refreshState(); },
      onCancel: render,
    }));
  });
  bar.append(saveButton, action('Clear queue', () => confirmInline(bar, 'Clear the queue?', 'Clear', clearQueue)));
  bar.append(node('span', 'note', player.queue.length ? `${player.queue.length} tracks · drag rows to reorder` : 'The queue is empty'));
  if (player.queue.length) content.append(bar);
  const root = node('div', 'list sortable');
  const playing = player.shuffle ? player.order : player.queue.map((_, index) => index);
  const upcoming = new Set(playing.slice(playing.indexOf(player.index) + 1));
  player.queue.forEach((id, index) => {
    const item = trackById.get(id);
    if (!item) return;
    const row = node('article', 'track');
    row.dataset.index = String(index);
    if (index === player.index) row.classList.add('current');
    const label = node('div');
    label.append(node('strong', '', item.title), node('span', '', subtitle(item)));
    const actions = node('div', 'row-actions');
    actions.append(
      action(index === player.index && player.intent ? 'Pause' : 'Play', () => index === player.index ? togglePlay() : loadTrack(index), 'primary'),
      action('Remove', () => removeQueueItem(index)),
      action('⋯', event => popover(event.currentTarget, box => {
        if (index > 0) menuItem(box, 'Move up', () => moveQueueItem(index, index - 1));
        if (index < player.queue.length - 1) menuItem(box, 'Move down', () => moveQueueItem(index, index + 1));
        if (index !== player.index) menuItem(box, 'Play next', () => playNextInQueue(index));
        menuItem(box, 'Add to playlist...', () => addToPlaylistMenu(event.currentTarget, item));
      }), 'more', 'More'),
    );
    const state = index === player.index ? (player.intent ? 'Playing' : 'Current') : (player.shuffle && !upcoming.has(index) ? 'Played' : '');
    row.append(node('span', 'handle', '⋮⋮'), image(art(item)), label, node('span', 'number', state), actions);
    root.append(row);
  });
  makeSortable(root, moveQueueItem);
  if (root.children.length) content.append(root);
}

// ------------------------------------------------------------ Transport
//
// The play button follows `player.intent`, not `audio.paused`, so it shows
// Pause as soon as the user asks for playback and a buffering ring until audio
// flows. Ended means restart the current item. An error shows a Retry.

function loadTrack(index, position = 0, play = true) {
  if (!player.queue.length) return;
  if (index < 0 || index >= player.queue.length) return;
  const item = trackById.get(player.queue[index]);
  const source = item && trackSource(item);
  if (!source) {
    // Skip entries that disappeared from the catalog.
    mutateQueue(() => { player.queue.splice(index, 1); });
    if (player.queue.length) loadTrack(Math.min(index, player.queue.length - 1), 0, play);
    else clearQueue();
    return;
  }
  player.index = index;
  if (!player.order.includes(index) || player.order.length !== player.queue.length) rebuildOrder(playedIds());
  player.error = ''; player.retried = false; player.switching = true;
  player.intent = play; player.buffering = play; player.lastPosition = position;
  hideMessage();
  audio.dataset.recorded = '';
  audio.src = source;
  audio.load();
  if (position > 0) {
    audio.addEventListener('loadedmetadata', () => {
      if (Number.isFinite(audio.duration)) audio.currentTime = Math.min(position, Math.max(0, audio.duration - 0.1));
    }, {once: true});
  }
  if (play) requestPlay();
  updateNow(item);
  applyGain(item);
  loadLyrics(item);
  renderTransport();
  updateProgress();
  save();
  if (view === 'queue') render(); else markCurrentRows();
}

// Updates the highlighted row and its Play/Pause label without re-rendering the view.
function markCurrentRows() {
  const current = currentItem();
  for (const row of content.querySelectorAll('.track[data-id]')) {
    const isCurrent = !!current && row.dataset.id === current.id;
    row.classList.toggle('current', isCurrent);
    const button = row.querySelector('.row-actions .primary');
    if (button) button.textContent = isCurrent && player.intent ? 'Pause' : 'Play';
  }
}

function requestPlay() {
  ensureAudioGraph();
  sound.context?.resume().catch(() => {});
  player.intent = true;
  if (audio.readyState < 3) player.buffering = true;
  renderTransport();
  const promise = audio.play();
  if (promise) promise.catch(error => {
    if (error.name === 'AbortError') return; // a newer load replaced this play
    player.intent = false; player.buffering = false;
    if (error.name === 'NotAllowedError') showMessage('Press Play to start listening', false, true);
    else showMessage(error.message || 'Playback could not start', true);
    renderTransport();
  });
}

function pausePlayback() {
  player.intent = false; player.buffering = false;
  audio.pause();
  renderTransport();
  save();
}

function togglePlay() {
  if (player.error) { retry(); return; }
  if (!player.queue.length) return;
  if (player.index < 0 || !audio.getAttribute('src')) { loadTrack(Math.max(player.index, 0)); return; }
  if (audio.ended) { seekTo(0); requestPlay(); return; }
  if (player.intent) pausePlayback(); else requestPlay();
}

function retry() {
  if (player.index < 0) return;
  const position = player.lastPosition;
  loadTrack(player.index, position, true);
}

function onEnded() {
  player.buffering = false;
  if (player.repeat === 'one') { seekTo(0); requestPlay(); return; }
  const index = stepIndex(1, player.repeat === 'all');
  if (index < 0) { player.intent = false; renderTransport(); save(); return; }
  loadTrack(index);
}

function onError() {
  const code = audio.error?.code;
  player.switching = false; player.buffering = false;
  if (!audio.getAttribute('src')) return; // cleared on purpose
  const reason = {1: 'Loading was interrupted', 2: 'A network error interrupted the stream', 3: 'This track could not be decoded', 4: 'This format is not supported or the server refused the request'}[code] || 'This track could not be streamed';
  if (code === 2 && player.intent && !player.retried) {
    showMessage('Reconnecting...', false, true);
    const position = player.lastPosition, index = player.index;
    setTimeout(() => { if (player.index === index) { loadTrack(index, position, true); player.retried = true; } }, 1000);
    return;
  }
  player.intent = false; player.error = reason;
  showMessage(reason, true);
  renderTransport();
}

function renderTransport() {
  const button = $('#play');
  const label = player.error ? 'Retry' : player.intent ? 'Pause' : 'Play';
  button.textContent = label;
  button.setAttribute('aria-label', label);
  button.classList.toggle('buffering', player.intent && player.buffering && !player.error);
  button.classList.toggle('error', !!player.error);
  button.disabled = !player.queue.length;
  if ('mediaSession' in navigator) navigator.mediaSession.playbackState = player.intent ? 'playing' : 'paused';
  for (const current of content.querySelectorAll('.track.current .row-actions .primary')) current.textContent = player.intent ? 'Pause' : 'Play';
}

function showMessage(text, retry = false, info = false) {
  const box = $('#playerMessage');
  $('#playerMessageText').textContent = text;
  $('#retry').hidden = !retry;
  box.classList.toggle('info', info);
  box.hidden = false;
}

function hideMessage() { $('#playerMessage').hidden = true; }

function updateNow(item) {
  $('#nowTitle').textContent = item ? item.title : 'Nothing playing';
  $('#nowArtist').textContent = item ? subtitle(item) : 'Choose an album or track';
  const cover = item ? art(item) : '';
  $('#nowArt').hidden = !cover;
  if (cover) $('#nowArt').src = cover;
  document.title = item ? `${item.title} · CloudShelf Music` : 'CloudShelf Music';
  if ('mediaSession' in navigator) {
    navigator.mediaSession.metadata = item ? new MediaMetadata({title: item.title, artist: music(item).artist || artistName(item), album: music(item).album, artwork: cover ? [{src: cover}] : []}) : null;
  }
}

function recordHistory(item) {
  api('/api/v1/music/history', {method: 'POST', body: JSON.stringify({trackId: item.id})})
    .then(() => api('/api/v1/music/state')).then(state => { musicState = state; }).catch(() => {});
}

audio.addEventListener('play', () => {
  player.intent = true;
  renderTransport();
  const item = currentItem();
  if (item && audio.dataset.recorded !== item.id) { audio.dataset.recorded = item.id; recordHistory(item); }
});
audio.addEventListener('playing', () => { player.buffering = false; player.switching = false; hideMessageIfInfo(); renderTransport(); });
audio.addEventListener('pause', () => {
  if (player.switching || audio.ended) return;
  player.intent = false; player.buffering = false;
  renderTransport();
  save();
});
audio.addEventListener('waiting', () => { if (player.intent) { player.buffering = true; renderTransport(); } });
audio.addEventListener('stalled', () => { if (player.intent && audio.readyState < 3) { player.buffering = true; renderTransport(); } });
audio.addEventListener('canplaythrough', () => { if (!player.intent) { player.buffering = false; renderTransport(); } });
audio.addEventListener('loadedmetadata', () => { player.switching = false; updateProgress(); });
audio.addEventListener('durationchange', updateProgress);
audio.addEventListener('timeupdate', () => { if (!player.seeking) player.lastPosition = audio.currentTime; updateProgress(); updateLyricsPosition(); });
audio.addEventListener('progress', updateBuffered);
audio.addEventListener('ended', onEnded);
audio.addEventListener('error', onError);

function hideMessageIfInfo() { if ($('#playerMessage').classList.contains('info')) hideMessage(); }

// ------------------------------------------------------------- Seek bar

const progress = $('#progress');

function formatTime(seconds) {
  if (!Number.isFinite(seconds)) return '0:00';
  seconds = Math.max(0, Math.floor(seconds));
  const hours = Math.floor(seconds / 3600), minutes = Math.floor(seconds / 60) % 60, rest = String(seconds % 60).padStart(2, '0');
  return hours ? `${hours}:${String(minutes).padStart(2, '0')}:${rest}` : `${minutes}:${rest}`;
}

function renderTimes(position, duration) {
  $('#elapsed').textContent = formatTime(position);
  $('#duration').textContent = player.showRemaining && duration ? `-${formatTime(duration - position)}` : formatTime(duration);
  progress.style.setProperty('--played', duration ? `${Math.min(100, position / duration * 100)}%` : '0%');
}

function updateProgress() {
  const duration = Number.isFinite(audio.duration) ? audio.duration : 0;
  progress.max = duration || 1;
  if (!player.seeking) progress.value = audio.currentTime || 0;
  renderTimes(player.seeking ? Number(progress.value) : audio.currentTime || 0, duration);
  if ('mediaSession' in navigator && duration > 0) {
    try { navigator.mediaSession.setPositionState({duration, playbackRate: audio.playbackRate, position: Math.min(audio.currentTime, duration)}); } catch {}
  }
}

function updateBuffered() {
  const duration = audio.duration;
  let end = 0;
  if (Number.isFinite(duration)) {
    for (let i = 0; i < audio.buffered.length; i++) {
      if (audio.buffered.start(i) <= audio.currentTime + 0.5) end = Math.max(end, audio.buffered.end(i));
    }
  }
  progress.style.setProperty('--buffered', Number.isFinite(duration) && duration ? `${Math.min(100, end / duration * 100)}%` : '0%');
}

function seekTo(seconds) {
  if (!Number.isFinite(audio.duration)) return;
  audio.currentTime = Math.max(0, Math.min(seconds, audio.duration));
  player.lastPosition = audio.currentTime;
  updateProgress();
  updateLyricsPosition(true);
  save();
}

progress.addEventListener('input', () => { player.seeking = true; renderTimes(Number(progress.value), Number.isFinite(audio.duration) ? audio.duration : 0); });
progress.addEventListener('change', () => { player.seeking = false; seekTo(Number(progress.value)); });
$('#duration').onclick = () => { player.showRemaining = !player.showRemaining; updateProgress(); save(); };

// ------------------------------------------------------------- Loudness
//
// A GainNode on a MediaElementSource applies the server's R128 gain. Album
// gain is used when the whole queue is one album, track gain otherwise, and
// the gain is limited so the true peak stays at or below -1 dBTP. The graph
// is created only inside a user gesture, because a suspended AudioContext
// would silence an element routed through it.

const sound = {context: null, gain: null, gainDb: 0};

function ensureAudioGraph() {
  if (sound.context || !player.normalize || !('AudioContext' in window)) return;
  if (navigator.userActivation && !navigator.userActivation.isActive) return;
  try {
    const context = new AudioContext();
    const source = context.createMediaElementSource(audio);
    const gain = context.createGain();
    source.connect(gain).connect(context.destination);
    sound.context = context; sound.gain = gain;
  } catch { sound.context = null; sound.gain = null; }
  applyGain(currentItem());
}

function queueIsSingleAlbum() {
  const keys = new Set(player.queue.map(id => { const item = trackById.get(id); return item ? albumKey(item) : ''; }));
  return keys.size === 1 && !keys.has('');
}

function gainFor(item) {
  const loudness = item && music(item).loudness;
  if (!loudness || !player.normalize) return 0;
  let gain = loudness.trackGainDb, peak = loudness.trackPeakDbtp;
  if (queueIsSingleAlbum() && Number.isFinite(loudness.albumGainDb)) {
    gain = loudness.albumGainDb;
    if (Number.isFinite(loudness.albumPeakDbtp)) peak = loudness.albumPeakDbtp;
  }
  if (!Number.isFinite(gain)) return 0;
  if (Number.isFinite(peak)) gain = Math.min(gain, -1 - peak);
  return gain;
}

function applyGain(item) {
  const db = gainFor(item);
  sound.gainDb = db;
  if (sound.gain) sound.gain.gain.setTargetAtTime(Math.pow(10, db / 20), sound.context.currentTime, 0.02);
  const button = $('#normalize');
  button.setAttribute('aria-pressed', String(player.normalize));
  const applied = sound.gain && player.normalize && item && music(item).loudness;
  button.title = !player.normalize ? 'Loudness normalization is off'
    : !item || !music(item).loudness ? 'No loudness data for this track'
    : !sound.gain ? 'Gain is applied once playback starts'
    : `Gain ${db >= 0 ? '+' : ''}${db.toFixed(1)} dB (${queueIsSingleAlbum() ? 'album' : 'track'})`;
  button.textContent = applied ? `Normalize ${db >= 0 ? '+' : ''}${db.toFixed(1)} dB` : 'Normalize';
}

$('#normalize').onclick = () => {
  player.normalize = !player.normalize;
  if (player.normalize) ensureAudioGraph();
  applyGain(currentItem());
  save();
};

// --------------------------------------------------------------- Lyrics

const lyrics = {cache: new Map(), itemId: '', kind: '', lines: [], current: -1, userScrolledAt: 0, request: 0};
const lyricsPanel = $('#lyrics'), lyricsBody = $('#lyricsBody');

function setLyricsOpen(open) {
  player.lyricsOpen = open;
  $('#lyricsButton').setAttribute('aria-pressed', String(open));
  lyricsPanel.hidden = !open || $('#lyricsButton').hidden;
  if (open) loadLyrics(currentItem());
  save();
}

async function loadLyrics(item) {
  const button = $('#lyricsButton');
  const available = !!item && !!music(item).lyrics;
  button.hidden = !available;
  lyricsPanel.hidden = !available || !player.lyricsOpen;
  if (!available) { lyrics.itemId = ''; lyrics.lines = []; lyrics.kind = ''; lyrics.current = -1; lyricsBody.replaceChildren(); return; }
  if (!player.lyricsOpen) return;
  $('#lyricsTitle').textContent = item.title;
  if (lyrics.itemId === item.id) return;
  lyrics.itemId = item.id; lyrics.lines = []; lyrics.kind = ''; lyrics.current = -1;
  const request = ++lyrics.request;
  let data = lyrics.cache.get(item.id);
  if (!data) {
    lyricsBody.replaceChildren(node('p', 'empty', 'Loading lyrics...'));
    try { data = await api(`/api/v1/items/${encodeURIComponent(item.id)}/lyrics`); }
    catch (error) { data = {kind: 'none', lines: [], error: error.status === 404 ? 'No lyrics for this track' : error.message}; }
    if (lyrics.cache.size >= 20) lyrics.cache.delete(lyrics.cache.keys().next().value);
    lyrics.cache.set(item.id, data);
  }
  if (request !== lyrics.request) return;
  renderLyrics(data);
}

function renderLyrics(data) {
  lyricsBody.replaceChildren();
  lyrics.kind = data.kind; lyrics.lines = data.lines || []; lyrics.current = -1;
  if (data.error || !lyrics.lines.length) { lyricsBody.append(node('p', 'empty', data.error || 'No lyrics for this track')); return; }
  lyrics.lines.forEach((line, index) => {
    const synced = data.kind === 'synced' && Number.isFinite(line.timeMs);
    const paragraph = node('p', synced ? 'synced' : '', line.text || ' ');
    if (synced) {
      paragraph.dataset.index = String(index);
      paragraph.onclick = () => { seekTo(line.timeMs / 1000); if (!player.intent) requestPlay(); };
    }
    lyricsBody.append(paragraph);
  });
  updateLyricsPosition(true);
}

function updateLyricsPosition(force = false) {
  if (lyricsPanel.hidden || lyrics.kind !== 'synced' || !lyrics.lines.length) return;
  const now = audio.currentTime * 1000;
  let index = -1;
  for (let i = 0; i < lyrics.lines.length; i++) { if (lyrics.lines[i].timeMs <= now) index = i; else break; }
  if (index === lyrics.current && !force) return;
  lyricsBody.querySelector('p.current')?.classList.remove('current');
  lyrics.current = index;
  if (index < 0) return;
  const paragraph = lyricsBody.children[index];
  paragraph.classList.add('current');
  if (force || Date.now() - lyrics.userScrolledAt > 4000) {
    const target = paragraph.offsetTop - lyricsBody.clientHeight / 2 + paragraph.offsetHeight / 2;
    lyricsBody.scrollTo({top: Math.max(0, target), behavior: force ? 'auto' : 'smooth'});
  }
}

for (const type of ['wheel', 'touchmove', 'pointerdown']) lyricsBody.addEventListener(type, () => { lyrics.userScrolledAt = Date.now(); }, {passive: true});
$('#lyricsButton').onclick = () => setLyricsOpen(!player.lyricsOpen);
$('#lyricsClose').onclick = () => setLyricsOpen(false);

// ---------------------------------------------------- Offline favorites
//
// When the toggle is on, the service worker downloads the favorites' audio,
// covers and lyrics into Cache Storage and serves them when the network
// fails. Turning it off clears that cache.

const offline = {enabled: localStorage.getItem(OFFLINE_KEY) === 'on', cached: 0, total: 0, running: false};

function setOfflineFavorites(enabled) {
  offline.enabled = enabled;
  localStorage.setItem(OFFLINE_KEY, enabled ? 'on' : 'off');
  if (enabled) syncOfflineFavorites();
  else { navigator.serviceWorker?.controller?.postMessage({type: 'clear-favorites'}); offline.cached = 0; offline.total = 0; offline.running = false; }
  renderOfflineNote();
}

// Asks the worker to store the current favorites. Called after every state load.
function syncOfflineFavorites() {
  const worker = navigator.serviceWorker?.controller;
  if (!worker || !offline.enabled) return;
  const items = favoriteItems();
  const audioUrls = items.map(trackSource).filter(Boolean);
  const extras = items.flatMap(item => [art(item), music(item).lyrics ? `/api/v1/items/${encodeURIComponent(item.id)}/lyrics` : '']).filter(Boolean);
  offline.total = audioUrls.length; offline.running = true;
  worker.postMessage({type: 'cache-favorites', audio: audioUrls, extras, token});
  renderOfflineNote();
}

function onOfflineStatus(data) {
  offline.cached = data.cached; offline.total = data.total; offline.running = data.running;
  renderOfflineNote();
}

function renderOfflineNote() {
  const note = $('#offlineNote');
  if (!note) return;
  if (!offline.enabled) note.textContent = 'Favorites stream from the server';
  else if (!navigator.serviceWorker?.controller) note.textContent = 'Offline storage needs the service worker';
  else if (offline.running) note.textContent = `Saving ${offline.cached} of ${offline.total} tracks for offline listening...`;
  else note.textContent = `${offline.cached} of ${offline.total} favorite tracks saved for offline listening`;
}

// ---------------------------------------------------------- Persistence

function save() {
  localStorage.setItem(STORAGE_KEY, JSON.stringify({
    queue: player.queue, queueIndex: player.index, order: player.order, itemId: player.queue[player.index],
    position: audio.currentTime || 0, volume: audio.volume, repeat: player.repeat, shuffle: player.shuffle,
    normalize: player.normalize, showRemaining: player.showRemaining, lyricsOpen: player.lyricsOpen,
  }));
}

function restoreQueue() {
  if (restored) return;
  restored = true;
  player.queue = (savedState.queue || []).filter(id => trackById.has(id));
  if (!player.queue.length) { player.index = -1; player.order = []; renderTransport(); return; }
  const savedIndex = player.queue.indexOf(savedState.itemId);
  player.index = savedIndex >= 0 ? savedIndex : Math.max(0, Math.min(Number(savedState.queueIndex) || 0, player.queue.length - 1));
  const order = Array.isArray(savedState.order) ? savedState.order : [];
  const validOrder = order.length === player.queue.length && new Set(order).size === order.length && order.every(index => Number.isInteger(index) && index >= 0 && index < order.length);
  if (validOrder) player.order = order; else rebuildOrder();
  loadTrack(player.index, Number(savedState.position) || 0, false);
}

// --------------------------------------------------------------- Wiring

document.querySelectorAll('nav button').forEach(button => button.onclick = () => { view = button.dataset.view; artistFilter = ''; render(); });
$('#search').oninput = event => { query = event.target.value; render(); };
$('#play').onclick = togglePlay;
$('#retry').onclick = retry;
$('#next').onclick = next;
$('#previous').onclick = previous;
$('#shuffle').onclick = () => { setShuffle(!player.shuffle); if (view === 'queue') render(); };
$('#repeat').onclick = () => { setRepeat({off: 'all', all: 'one', one: 'off'}[player.repeat]); };
$('#volume').oninput = event => { audio.volume = Number(event.target.value); save(); };
setInterval(() => { if (player.intent) save(); }, 2000);

$('#authButton').onclick = () => { $('#token').value = token; $('#authDialog').showModal(); };
$('#saveToken').onclick = () => {
  token = $('#token').value.trim();
  sessionStorage.setItem('cloudshelfMusicToken', token);
  sendWorkerToken(navigator.serviceWorker?.controller);
  setTimeout(load, 0);
};

addEventListener('keydown', event => {
  if (event.target.matches('input, textarea') || event.target.closest('dialog, .popover, form.inline')) return;
  if (event.code === 'Space') { event.preventDefault(); togglePlay(); }
  else if (event.code === 'ArrowRight' && event.altKey) next();
  else if (event.code === 'ArrowLeft' && event.altKey) previous();
  else if (event.code === 'ArrowRight' && !event.ctrlKey && !event.metaKey) seekTo(audio.currentTime + 10);
  else if (event.code === 'ArrowLeft' && !event.ctrlKey && !event.metaKey) seekTo(audio.currentTime - 10);
  else if (event.key === 'l' && !event.ctrlKey && !event.metaKey && !$('#lyricsButton').hidden) setLyricsOpen(!player.lyricsOpen);
});

if ('mediaSession' in navigator) {
  navigator.mediaSession.setActionHandler('play', () => { if (audio.ended) seekTo(0); requestPlay(); });
  navigator.mediaSession.setActionHandler('pause', pausePlayback);
  navigator.mediaSession.setActionHandler('previoustrack', previous);
  navigator.mediaSession.setActionHandler('nexttrack', next);
  navigator.mediaSession.setActionHandler('seekto', details => { if (details.seekTime != null) seekTo(details.seekTime); });
  navigator.mediaSession.setActionHandler('seekbackward', details => seekTo(audio.currentTime - (details.seekOffset || 10)));
  navigator.mediaSession.setActionHandler('seekforward', details => seekTo(audio.currentTime + (details.seekOffset || 10)));
}

setShuffle(player.shuffle);
setRepeat(player.repeat);
$('#lyricsButton').setAttribute('aria-pressed', String(player.lyricsOpen));
applyGain(null);
renderTransport();
load();
