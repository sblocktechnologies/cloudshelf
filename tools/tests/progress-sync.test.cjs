const {test}=require('node:test');
const assert=require('node:assert/strict');
const {createHash}=require('node:crypto');
const {ProgressQueue,fresh,stream}=require('../../internal/server/web/progress-sync.js');
const copy=v=>JSON.parse(JSON.stringify(v));
const hash=v=>createHash('sha256').update(v).digest('hex');
class Store {
  constructor(){this.data=fresh();this.tail=Promise.resolve();this.max=10000}
  change(fn){const p=this.tail.catch(()=>{}).then(()=>{const next=copy(this.data),result=fn(next);if(next.ops.length>this.max)throw Error('full');this.data=next;return result});this.tail=p;return p}
  async read(){await this.tail.catch(()=>{});return copy(this.data)}
}
class Server {
  constructor(){this.rows=[];this.receipts=new Map();this.wires=[];this.lose=false;this.corrupt=false}
  heads(key){const rows=this.rows.filter(r=>stream(JSON.parse(r.manifest))===key),removed=new Set();for(const row of rows){const r=JSON.parse(row.manifest);removed.add(r.baseRevision);for(const rev of r.resolves||[])removed.add(rev)}return rows.map(r=>r.revision).filter(r=>!removed.has(r))}
  async send(method,path,body){
    if(method==='GET')return this.rows.filter(r=>r.revision>Number(path.split('=')[1])).map(r=>({...r,manifestSha256:this.corrupt?'0'.repeat(64):r.manifestSha256,heads:this.heads(stream(JSON.parse(r.manifest)))}));
    const r=JSON.parse(body);this.wires.push(body);
    if(this.receipts.has(r.operation)){const prior=this.receipts.get(r.operation);assert.equal(prior.body,body);const heads=this.heads(stream(r));return {...prior.ack,heads,needsAttention:heads.length>1}}
    const revision=this.rows.length+1;this.rows.push({revision,manifest:body,manifestSha256:hash(body)});
    const heads=this.heads(stream(r)),ack={revision,heads,needsAttention:heads.length>1};this.receipts.set(r.operation,{body,ack});
    if(this.lose){this.lose=false;throw Error('lost acknowledgment')}return ack;
  }
}
const record=(position,kind='video')=>({itemId:'fixture',content:'a'.repeat(64),kind,slot:'progress',locator:kind==='comic'?{page:position,fraction:0}:{position,duration:100,completed:false}});
const client=(store,server,device='device')=>new ProgressQueue({store,device,send:server.send.bind(server),verify:async(s,h)=>hash(s)===h});
test('offline backward checkpoints survive restart and keep causal parents',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(90));await a.capture(record(10));
  const b=client(db,s);assert.equal((await b.open(record(0))).record.locator.position,10);await b.sync();
  assert.equal(s.rows.length,2);assert.equal(JSON.parse(s.rows[1].manifest).baseRevision,1);assert.equal(await b.status(record(0)),'Synced');
});
test('lost committed acknowledgment retries the exact frozen bytes',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(4));s.lose=true;await assert.rejects(a.sync(),/lost/);
  await client(db,s).sync();assert.equal(s.rows.length,1);assert.equal(s.wires[0],s.wires[1]);
});
for(const resolution of [false,true])test(`lost ack accepts current heads after another client's ${resolution?'resolution':'child'}`,async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(4));s.lose=true;await assert.rejects(a.sync(),/lost/);
  const rival=client(new Store(),s,'rival');await rival.sync();
  if(resolution){const third=client(new Store(),s,'third');await third.capture(record(8));await third.sync();await rival.sync()}
  const review=await rival.review(record(0));await rival.choose(review.remote[0],review);await rival.sync();
  const restarted=client(db,s);await restarted.sync();assert.equal((await db.read()).ops[0].ack.revision,1);
  assert.equal(await restarted.status(record(0)),'Available');assert.equal(s.wires[0],s.wires.at(-1));
  await restarted.open(record(0));await restarted.capture(record(6));await restarted.sync();
  assert.equal(await restarted.status(record(0)),'Needs attention');assert.ok((await db.read()).ops.every(op=>op.ack));
});
test('malformed committed receipts cannot clear frozen work',async()=>{
  for(const ack of [null,{revision:1,heads:[],needsAttention:false},{revision:1,heads:[0],needsAttention:false},{revision:1,heads:[2,2],needsAttention:true},{revision:1,heads:[2],needsAttention:true}]){
    const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(4));a.send=async()=>ack;
    await assert.rejects(a.sync(),/Invalid server acknowledgment/);assert.equal((await db.read()).ops[0].ack,undefined);assert.ok((await db.read()).ops[0].wire);
  }
});
test('two tabs retain competing writes rather than making the later one a child',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s,'tab-a');await a.capture(record(30));await a.sync();
  const b=client(db,s,'tab-b');await a.open(record(0));await b.open(record(0));
  await Promise.all([a.capture(record(90)),b.capture(record(10))]);await Promise.all([a.sync(),b.sync()]);
  assert.equal(s.rows.length,3);assert.equal(JSON.parse(s.rows[1].manifest).baseRevision,1);assert.equal(JSON.parse(s.rows[2].manifest).baseRevision,1);
  assert.deepEqual(s.heads(stream(record(0))),[2,3]);assert.equal(await a.status(record(0)),'Needs attention');
});
test('late acknowledgment does not mark a newer checkpoint synced',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(90));let release,started;
  const ready=new Promise(r=>started=r),gate=new Promise(r=>release=r),send=a.send;
  a.send=async(...args)=>{if(args[0]==='POST'){started();await gate}return send(...args)};
  const pending=a.sync();await ready;await a.capture(record(10));release();await pending;
  assert.equal(await a.status(record(0)),'Queued');assert.equal((await a.open(record(0))).record.locator.position,10);
});
test('a sync request during an upload drains the newly captured checkpoint too',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(90));let release,started;
  const ready=new Promise(r=>started=r),gate=new Promise(r=>release=r),send=a.send;
  a.send=async(...args)=>{if(args[0]==='POST'){started();await gate}return send(...args)};
  const first=a.sync();await ready;await a.capture(record(10));const requested=a.sync();release();await Promise.all([first,requested]);
  assert.equal(s.rows.length,2);assert.equal(await a.status(record(0)),'Synced');assert.equal(a.running,null);
});
test('explicit server choice resolves only reviewed heads and retains all records',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);await a.capture(record(30));await a.sync();
  const rival=client(new Store(),s,'rival');await rival.capture(record(90));await rival.sync();await a.sync();
  const review=await a.review(record(0));assert.equal(review.remote.length,2);
  await a.choose(review.remote[0],review);await a.sync();
  assert.equal(s.rows.length,3);assert.deepEqual(s.heads(stream(record(0))),[3]);
  assert.equal(JSON.parse(s.rows[2].manifest).locator.position,30);
  await assert.rejects(a.choose(review.remote[0],review),/changed/);
});
test('failed verification cannot advance the download cursor',async()=>{
  const s=new Server(),a=client(new Store(),s);await a.capture(record(2,'comic'));await a.sync();
  const db=new Store(),b=client(db,s);s.corrupt=true;await assert.rejects(b.sync(),/verification/);assert.equal((await db.read()).cursor,0);
  s.corrupt=false;await b.sync();assert.equal((await db.read()).remote[0].record.locator.page,2);
});
test('storage failure retains older progress and prevents a false queue result',async()=>{
  const db=new Store(),s=new Server(),a=client(db,s);db.max=1;await a.capture(record(9,'comic'));await assert.rejects(a.capture(record(2,'comic')),/full/);
  assert.equal((await a.open(record(0,'comic'))).record.locator.page,9);assert.equal((await db.read()).ops.length,1);
});
test('separate profiles cannot upload each other\'s queue',async()=>{
  const one=new Store(),two=new Store(),s=new Server();await client(one,s).capture(record(9));await client(two,s).sync();assert.equal(s.rows.length,0);
});
