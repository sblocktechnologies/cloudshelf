const {spawn}=require('node:child_process');
const fs=require('node:fs/promises');
const path=require('node:path');
const [chrome,fixture,url,pin,output]=process.argv.slice(2);
const delay=ms=>new Promise(r=>setTimeout(r,ms));
(async()=>{
 const child=spawn(chrome,['--headless','--no-first-run','--no-default-browser-check','--disable-background-networking',`--user-data-dir=${fixture}/chrome`,`--ignore-certificate-errors-spki-list=${pin}`,'--remote-debugging-port=0','about:blank'],{stdio:['ignore','ignore','ignore']});
 let socket;
 try {
  let port;
  for(let i=0;i<200;i++){try{port=Number((await fs.readFile(path.join(fixture,'chrome','DevToolsActivePort'),'utf8')).split('\n')[0]);break}catch{await delay(50)}}
  if(!port)throw Error('Isolated test Chrome did not start.');
  const tabs=await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const target=tabs.find(t=>t.type==='page'&&t.url==='about:blank');if(!target)throw Error('Test tab missing.');
  socket=new WebSocket(target.webSocketDebuggerUrl);await new Promise((resolve,reject)=>{socket.onopen=resolve;socket.onerror=reject});
  let next=0;const pending=new Map();socket.onmessage=event=>{const value=JSON.parse(event.data);if(value.id){const p=pending.get(value.id);pending.delete(value.id);if(value.error)p.reject(Error(value.error.message));else p.resolve(value.result)}};
  const send=(method,params={})=>new Promise((resolve,reject)=>{const id=++next;pending.set(id,{resolve,reject});socket.send(JSON.stringify({id,method,params}))});
  await send('Page.enable');await send('Runtime.enable');await send('Page.navigate',{url});
  let result;
  for(let i=0;i<400;i++){
   const response=await send('Runtime.evaluate',{expression:'document.querySelector("#result")?.textContent',returnByValue:true});
   const text=response.result?.value;
   if(text?.startsWith('{')){result=JSON.parse(text);break}await delay(50);
  }
  if(!result)throw Error('Browser fixture did not finish.');
  const html=await send('Runtime.evaluate',{expression:'document.documentElement.outerHTML',returnByValue:true});await fs.writeFile(path.join(output,'browser-dom.html'),html.result.value);
  const shot=await send('Page.captureScreenshot',{format:'png'});await fs.writeFile(path.join(output,'browser-progress.png'),Buffer.from(shot.data,'base64'));
  // Give the page's final POST time to reach the independently checked server.
  for(let i=0;i<100;i++){try{await fs.access(path.join(fixture,'browser-result.json'));break}catch{await delay(50)}}
  if(!result.ok)throw Error(result.error);
 }finally{socket?.close();child.kill('SIGTERM');await Promise.race([new Promise(r=>child.once('exit',r)),delay(5000)])}
})().catch(error=>{console.error(error.message);process.exitCode=1});
