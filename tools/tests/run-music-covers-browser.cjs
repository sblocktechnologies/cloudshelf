// Loads the real /music/ page twice in a fresh profile (worker installing,
// then controlling) and requires every album cover to load with no 401.
const {spawn}=require('node:child_process');
const fs=require('node:fs/promises');
const path=require('node:path');
const [chrome,fixture,origin,pin]=process.argv.slice(2);
const delay=ms=>new Promise(r=>setTimeout(r,ms));
const COVER=/\/api\/v1\/items\/[^/]+\/assets\/cover\//;
(async()=>{
 const child=spawn(chrome,['--headless','--no-first-run','--no-default-browser-check','--disable-background-networking',`--user-data-dir=${fixture}/chrome`,`--ignore-certificate-errors-spki-list=${pin}`,'--remote-debugging-port=0','about:blank'],{stdio:'ignore'});
 const checks=[];let result={ok:false,checks},run;
 try{
  let port;for(let i=0;i<200&&!port;i++){try{port=Number((await fs.readFile(path.join(fixture,'chrome','DevToolsActivePort'),'utf8')).split('\n')[0])}catch{await delay(50)}}
  if(!port)throw Error('Fixture Chrome did not start');
  const tab=(await(await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find(t=>t.type==='page');if(!tab)throw Error('Fixture tab missing');
  const socket=new WebSocket(tab.webSocketDebuggerUrl);await new Promise((r,j)=>{socket.onopen=r;socket.onerror=j});
  let next=0,statuses=[];const pending=new Map();
  socket.onmessage=e=>{const m=JSON.parse(e.data);if(m.id){const p=pending.get(m.id);pending.delete(m.id);if(m.error)p.reject(Error(m.error.message));else p.resolve(m.result)}else if(m.method==='Network.responseReceived'&&COVER.test(m.params.response.url))statuses.push(m.params.response.status)};
  const send=(method,params={})=>new Promise((resolve,reject)=>{const id=++next;pending.set(id,{resolve,reject});socket.send(JSON.stringify({id,method,params}))});
  run=async expression=>{const r=await send('Runtime.evaluate',{expression:`(async()=>{${expression}})()`,awaitPromise:true,returnByValue:true});if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description||r.exceptionDetails.text);return r.result.value};
  const covers=`const imgs=[...document.querySelectorAll('img')].filter(i=>${COVER}.test(i.src));return {total:imgs.length,loaded:imgs.filter(i=>i.complete&&i.naturalWidth>0).length,pending:imgs.filter(i=>!i.complete).length}`;
  await send('Page.enable');await send('Runtime.enable');await send('Network.enable');
  await send('Page.navigate',{url:origin+'/cover-fixture/boot'});await delay(500);
  await run("sessionStorage.setItem('cloudshelfMusicToken','test-only')");
  for(const label of ['first visit','controlled reload']){
   statuses=[];await send('Page.navigate',{url:origin+'/music/'});
   let r;for(let i=0;i<100;i++){await delay(100);try{r=await run(covers)}catch{continue}if(r.total>0&&r.pending===0&&statuses.length>=r.total)break}
   if(!r?.total)throw Error(`${label}: no album covers rendered`);
   if(statuses.includes(401)||r.loaded<r.total)throw Error(`${label}: ${r.loaded} of ${r.total} covers loaded, statuses ${statuses}`);
   checks.push(`${label}: ${r.loaded} of ${r.total} covers loaded, ${statuses.length} cover responses, none 401`);
  }
  result.ok=true;
 }catch(error){result.error=String(error.message||error);console.error(error)}
 finally{
  // The page posts the result: Node does not trust the fixture certificate.
  await run?.(`await fetch('/cover-fixture/done',{method:'POST',body:${JSON.stringify(JSON.stringify(result))}})`).catch(()=>{});
  child.kill();
 }
 process.exit(result.ok?0:1);
})();
