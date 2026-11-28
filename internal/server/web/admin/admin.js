let csrf = "";
let libraries = [];
const $ = (s) => document.querySelector(s);
const notice = (message = "") => { const el = $("#notice"); el.textContent = message; el.hidden = !message; };
const notebookError = (message = "") => { const el = $("#notebook-error"); el.textContent = message; el.hidden = !message; if (message) el.focus(); };
async function api(path, options = {}) {
  options.headers ||= {};
  if (options.method && options.method !== "GET") options.headers["X-CSRF-Token"] = csrf;
  if (options.body && !(options.body instanceof FormData)) options.headers["Content-Type"] = "application/json";
  const response = await fetch(`/admin/api/${path}`, options);
  const payload = response.status === 204 ? null : await response.json().catch(() => null);
  if (!response.ok) throw new Error(payload?.data?.error || `Request failed (${response.status})`);
  return payload?.data;
}
function element(name, text, className) { const el = document.createElement(name); if (text) el.textContent = text; if (className) el.className = className; return el; }
function button(text, action, className = "") { const el = element("button", text, className); el.type = "button"; el.addEventListener("click", action); return el; }
async function load() {
  const session = await api("session");
  $("#login").hidden = session.authenticated;
  $("#workspace").hidden = !session.authenticated;
  $("#logout").hidden = !session.authenticated;
  const video = session.video || {}; $("#video-status").textContent = `Video probe: ${video.ffprobeConfigured ? "ready" : "not configured"} · HLS: ${video.hlsEnabled ? `ready, ${video.maxConcurrent} concurrent, ${Math.round(video.cacheMaxBytes / 1073741824)} GiB cache` : "not configured"}`;
  if (!session.configured) notice("Admin login is not configured. Set adminPasswordFile to an owner-only password file and restart CloudShelf.");
  if (session.authenticated) { csrf = session.csrfToken; await refresh(); }
}
async function refresh() {
  [libraries] = await Promise.all([api("libraries")]);
  const notebooks = await api("notebooks");
  renderLibraries(libraries); renderNotebooks(notebooks);
  const select = $("#notebook-form [name=libraryId]"); select.replaceChildren();
  libraries.filter(l => l.type === "notebook").forEach(l => { const o = element("option", l.name); o.value = l.id; select.append(o); });
}
function renderLibraries(values) {
  const root = $("#libraries"); root.replaceChildren();
  values.forEach(lib => {
    const card = element("article", "", "card"); card.append(element("span", lib.type, "eyebrow"), element("h3", lib.name), element("p", lib.type === "notebook" ? "Authored in CloudShelf" : lib.path));
    const actions = element("div", "", "card-actions"); actions.append(button("Edit", () => editLibrary(lib)));
    if (lib.type !== "notebook") actions.append(button("Scan", () => run(() => api(`libraries/${lib.id}/scan`, {method:"POST"}), "Scan complete")));
    actions.append(button("Delete", () => remove(`libraries/${lib.id}`, `Delete ${lib.name}?`, "Library deleted"), "quiet danger")); card.append(actions); root.append(card);
  });
}
function renderNotebooks(values) {
  const root = $("#notebooks"); root.replaceChildren();
  values.forEach(n => {
    const card = element("article", "", "card"); const swatch = element("input", "", "swatch"); swatch.type = "color"; swatch.disabled = true; swatch.value = n.coverColor; card.append(swatch, element("span", `${n.pageCount} pages · ${n.paperStyle}`, "eyebrow"), element("h3", n.title), element("p", n.description || "No description"));
    const actions = element("div", "", "card-actions"); actions.append(button("Edit", () => editNotebook(n))); if (n.hasCoverImage) actions.append(button("Remove cover", () => remove(`notebooks/${n.id}/cover`, `Remove the uploaded cover from ${n.title}?`, "Cover removed"), "quiet")); actions.append(button("Delete", () => remove(`notebooks/${n.id}`, `Delete ${n.title}? Ink pages will also be removed.`, "Notebook deleted"), "quiet danger")); card.append(actions); root.append(card);
  });
}
async function run(action, success) { try { notice(""); await action(); if (success) notice(success); await refresh(); } catch (e) { notice(e.message); } }
async function remove(path, prompt, success) { if (confirm(prompt)) await run(() => api(path, {method:"DELETE"}), success); }
$("#login-form").addEventListener("submit", async e => { e.preventDefault(); try { notice(""); const data = await api("login", {method:"POST", body:JSON.stringify({password:new FormData(e.target).get("password")})}); csrf = data.csrfToken; e.target.reset(); await load(); } catch (err) { notice(err.message); } });
$("#logout").addEventListener("click", async () => { await api("logout", {method:"POST"}); csrf = ""; await load(); });
$("#new-library").addEventListener("click", () => { $("#library-form").reset(); $("#library-form [name=originalId]").value=""; $("#library-form [name=id]").readOnly=false; $("#library-form [name=type]").disabled=false; togglePath(); $("#library-dialog").showModal(); });
function editLibrary(lib) { const f=$("#library-form"); f.reset(); ["id","name","type","path"].forEach(k => f.elements[k].value=lib[k]||""); f.elements.originalId.value=lib.id; f.elements.id.readOnly=true; f.elements.type.disabled=true; togglePath(); $("#library-dialog").showModal(); }
function togglePath(){ const type=$("#library-form [name=type]").value; $(".path-field").hidden=type==="notebook"; $("#library-form [name=path]").required=type!=="notebook"; }
$("#library-form [name=type]").addEventListener("change", togglePath);
$("#library-form").addEventListener("submit", async e => { e.preventDefault(); const f=e.target, d=new FormData(f), old=d.get("originalId"), type=f.elements.type.value; const value={id:d.get("id"),name:d.get("name"),type,path:type==="notebook"?"":d.get("path")}; await run(() => api(old?`libraries/${old}`:"libraries", {method:old?"PUT":"POST",body:JSON.stringify(value)}), "Library saved"); $("#library-dialog").close(); f.elements.id.readOnly=false; f.elements.type.disabled=false; });
$("#new-notebook").addEventListener("click", () => { if (!libraries.some(l=>l.type==="notebook")) { notice("Add a notebook library first."); return; } const f=$("#notebook-form"); f.reset(); notebookError(); f.elements.id.value=""; f.elements.originalPageCount.value=""; f.elements.coverColor.value="#31546f"; f.elements.pageWidthMm.value=148; f.elements.pageHeightMm.value=210; f.elements.lineSpacingMm.value=7; f.elements.pageCount.value=40; $("#notebook-dialog").showModal(); });
function editNotebook(n) { const f=$("#notebook-form"); f.reset(); notebookError(); Object.keys(n).forEach(k => { if(f.elements[k] && k!=="hasCoverImage") f.elements[k].value=n[k]??""; }); f.elements.id.value=n.id; f.elements.originalPageCount.value=n.pageCount; $("#notebook-dialog").showModal(); }
$("#notebook-form").addEventListener("submit", async e => { e.preventDefault(); const f=e.target,d=new FormData(f),id=d.get("id"),count=Number(d.get("pageCount")),originalCount=Number(d.get("originalPageCount")); if(id && count < originalCount && !confirm(`Reduce this notebook from ${originalCount} to ${count} pages? Pages ${count + 1}–${originalCount} and all ink on them will be permanently deleted.`)) return; const value={libraryId:d.get("libraryId"),title:d.get("title"),description:d.get("description"),coverColor:d.get("coverColor"),coverStyle:d.get("coverStyle"),bindingStyle:d.get("bindingStyle"),pageWidthMm:Number(d.get("pageWidthMm")),pageHeightMm:Number(d.get("pageHeightMm")),paperStyle:d.get("paperStyle"),lineSpacingMm:Number(d.get("lineSpacingMm")),initialPageCount:count}; if(id)value.pageCount=count; try { notebookError(); const saved=await api(id?`notebooks/${id}`:"notebooks",{method:id?"PUT":"POST",body:JSON.stringify(value)}); const cover=f.elements.cover.files[0]; if(cover){const form=new FormData();form.append("cover",cover);await api(`notebooks/${saved.id}/cover`,{method:"POST",body:form});} notice("Notebook saved"); $("#notebook-dialog").close(); f.reset(); await refresh(); } catch(err){notebookError(err.message);} });
document.querySelectorAll("[data-close]").forEach(b=>b.addEventListener("click",()=>b.closest("dialog").close()));
load().catch(e=>notice(e.message));
