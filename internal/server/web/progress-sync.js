/* Shared browser progress. IndexedDB transactions serialize tab writes.
 * Network requests never hold a database transaction. History is never pruned. */
(function(root) {
  'use strict';
  const fresh = () => ({version:1,next:1,ops:[],remote:[],cursor:0});
  const clone = value => JSON.parse(JSON.stringify(value));
  const stream = r => [r.kind,r.itemId,r.content,r.slot].join('/');
  const id = () => Array.from(crypto.getRandomValues(new Uint8Array(16)),b=>b.toString(16).padStart(2,'0')).join('');
  function valid(r) {
    if (!r || !['comic','video','audio','notebook'].includes(r.kind) || !/^[A-Za-z0-9_-]{1,128}$/.test(r.itemId) || !/^[a-f0-9]{64}$/.test(r.content) || r.slot !== 'progress') throw Error('Unsupported progress identity.');
    const p=r.locator;
    if (!p || (['comic','notebook'].includes(r.kind) ? !Number.isInteger(p.page) || p.page<0 || p.page>1000000 || !Number.isFinite(p.fraction) || p.fraction<0 || p.fraction>1 : !Number.isFinite(p.position) || !Number.isFinite(p.duration) || p.duration<=0 || p.duration>7*24*3600 || p.position<0 || p.position>p.duration || typeof p.completed!=='boolean')) throw Error('Invalid progress position.');
  }
  class IndexedState {
    constructor(scope, indexed=root.indexedDB) {
      this.scope=scope;
      this.open=new Promise((resolve,reject)=>{
        const request=indexed.open('cloudshelf-progress-v1',1);
        request.onupgradeneeded=()=>request.result.createObjectStore('profiles');
        request.onsuccess=()=>{request.result.onversionchange=()=>request.result.close();resolve(request.result)};
        request.onerror=()=>reject(request.error);
        request.onblocked=()=>reject(Error('Close other CloudShelf tabs to open progress storage.'));
      });
    }
    async change(fn, write=true) {
      const db=await this.open;
      return new Promise((resolve,reject)=>{
        const tx=db.transaction('profiles',write?'readwrite':'readonly'), store=tx.objectStore('profiles');
        let result,error;
        tx.oncomplete=()=>resolve(result); tx.onabort=()=>reject(error||tx.error||Error('Progress transaction failed.'));
        tx.onerror=()=>{};
        const request=store.get(this.scope);
        request.onsuccess=()=>{
          try {
            const data=request.result||fresh();
            if(data.version!==1 || !Array.isArray(data.ops) || !Array.isArray(data.remote) || !Number.isSafeInteger(data.next) || !Number.isSafeInteger(data.cursor)) throw Error('Progress storage needs recovery. Existing records were retained.');
            result=fn(data);
            if(write) {
              if(data.ops.length+data.remote.length>10000 || JSON.stringify(data).length>20*1024*1024) throw Error('Progress storage is full. Existing versions were retained.');
              store.put(data,this.scope);
            }
          } catch(e) {error=e;tx.abort()}
        };
      });
    }
    read() {return this.change(clone,false)}
  }
  function localHeads(data,key) {
    const ops=data.ops.filter(op=>stream(op.record)===key), consumed=new Set();
    for(const op of ops) {if(op.previous) consumed.add(op.previous); for(const parent of op.resolveOps||[]) consumed.add(parent)}
    return ops.filter(op=>!consumed.has(op.record.operation));
  }
  function remoteHeads(data,key) {
    const rows=data.remote.filter(row=>stream(row.record)===key);
    const heads=rows.at(-1)?.heads||[];
    return rows.filter(row=>heads.includes(row.revision));
  }
  class ProgressQueue {
    constructor({store,device,send,verify}) {this.store=store;this.device=device;this.send=send;this.verify=verify;this.views=new Map();this.captureTail=Promise.resolve();this.running=null}
    async review(record) {
      const data=await this.store.read(),key=stream(record),local=localHeads(data,key),remote=remoteHeads(data,key);
      const known=data.remote.filter(row=>stream(row.record)===key).at(-1)?.heads||[];
      return {local,remote,known,complete:remote.length===known.length};
    }
    async open(record) {
      const review=await this.review(record), own=review.local.length===1?review.local[0]:null;
      this.views.set(stream(record),own?.record.operation||null);
      return {record:own?.record||null,review};
    }
    capture(record,choice=null) {
      valid(record); const copy=clone({kind:record.kind,itemId:record.itemId,content:record.content,slot:record.slot,locator:record.locator});
      const pending=this.captureTail.catch(()=>{}).then(async()=>{
        const key=stream(copy), previous=this.views.get(key)||null;
        const operation=await this.store.change(data=>{
          const parent=data.ops.find(op=>op.record.operation===previous);
          if(!choice && parent && JSON.stringify(parent.record.locator)===JSON.stringify(copy.locator)) return parent.record.operation;
          let base=0,resolveOps=[],resolves=[];
          if(choice) {
            const current=remoteHeads(data,key).map(row=>row.revision), known=data.remote.filter(row=>stream(row.record)===key).at(-1)?.heads||[];
            if(JSON.stringify(known)!==JSON.stringify(choice.known) || current.length!==known.length) throw Error('Server checkpoints changed. Refresh and review again.');
            if(choice.revision && !current.includes(choice.revision)) throw Error('This server checkpoint is no longer a head.');
            if(choice.operation && !data.ops.some(op=>op.record.operation===choice.operation&&stream(op.record)===key)) throw Error('Local checkpoint is missing.');
            base=choice.revision||0; resolves=known.filter(revision=>revision!==base);
            resolveOps=choice.local.filter(operation=>operation!==choice.operation);
          }
          const operation=`${this.device}-${data.next++}`;
          data.ops.push({record:{...copy,version:1,operation,device:this.device},previous:choice?choice.operation||null:previous,base,resolveOps,resolves});
          return operation;
        });
        this.views.set(key,operation);return operation;
      });
      this.captureTail=pending;return pending;
    }
    choose(candidate,review) {
      const r=candidate.record;valid(r);
      return this.capture(r,{operation:candidate.revision?null:r.operation,revision:candidate.revision||0,local:review.local.map(op=>op.record.operation),known:review.known});
    }
    async status(record) {
      const review=await this.review(record);
      if(review.local.length>1||review.known.length>1||!review.complete)return 'Needs attention';
      const op=review.local[0]; if(!op)return review.remote.length?'Available':'Local';
      if(!op.ack)return 'Queued';
      if(review.known.length&&!review.known.includes(op.ack.revision))return 'Available';
      return op.ack.needsAttention&&!review.known.length?'Needs attention':'Synced';
    }
    sync() {
      if(this.running){this.drainAgain=true;return this.running}
      this.running=this.drainRequested();return this.running;
    }
    async drainRequested() {
      try {
        do {this.drainAgain=false;await this.drain()} while(this.drainAgain);
        // Clear ownership in the same job as the last request check. A later
        // capture cannot be attached to an already completed drain.
        this.running=null;
      } catch(error) {this.running=null;throw error}
    }
    async drain() {
      const pending=(await this.store.read()).ops.filter(op=>!op.ack).map(op=>op.record.operation);
      for(const operation of pending) {
        const wire=await this.store.change(data=>{
          const op=data.ops.find(op=>op.record.operation===operation);if(op.ack)return null;
          if(!op.wire) {
            const revision=id=>{const ack=data.ops.find(v=>v.record.operation===id)?.ack;if(!ack)throw Error('A preceding checkpoint remains queued.');return ack.revision};
            const base=op.previous?revision(op.previous):op.base;
            const resolves=[...new Set([...op.resolves,...op.resolveOps.map(revision)])].filter(value=>value!==base);
            op.wire=JSON.stringify({...op.record,baseRevision:base,...(resolves.length?{resolves}:{})});
          }
          return op.wire;
        });
        if(!wire)continue;
        const ack=await this.send('POST','records',wire);
        // Exact retries return the committed revision with current heads. A
        // descendant or resolution can already have consumed that revision.
        if(!ack||!Number.isSafeInteger(ack.revision)||ack.revision<=0||!Array.isArray(ack.heads)||!ack.heads.length||ack.heads.some(r=>!Number.isSafeInteger(r)||r<=0)||new Set(ack.heads).size!==ack.heads.length||typeof ack.needsAttention!=='boolean'||ack.needsAttention!==(ack.heads.length>1))throw Error('Invalid server acknowledgment.');
        await this.store.change(data=>{data.ops.find(op=>op.record.operation===operation).ack=ack});
      }
      for(let pass=0;pass<10;pass++) {
        const cursor=(await this.store.read()).cursor, rows=await this.send('GET',`records?after=${cursor}`);
        if(!Array.isArray(rows)||rows.length>100)throw Error('Invalid server progress page.');
        if(!rows.length)break;
        let last=cursor;
        for(const row of rows) {
          if(!Number.isSafeInteger(row.revision)||row.revision<=last||!Array.isArray(row.heads)||!await this.verify(row.manifest,row.manifestSha256))throw Error('Downloaded progress failed verification.');
          row.record=JSON.parse(row.manifest);last=row.revision;
        }
        await this.store.change(data=>{
          // Another tab can have committed this page while this request ran.
          for(const row of rows)if(row.revision>data.cursor){data.remote.push(row);data.cursor=row.revision}
        });
      }
    }
  }
  async function boundedJSON(response) {
    if(!response.ok)throw Error(`Progress remains queued (HTTP ${response.status}).`);
    const reader=response.body.getReader(), chunks=[];let size=0;
    try {for(;;){const {value,done}=await reader.read();if(done)break;size+=value.length;if(size>32*1024*1024)throw Error('Server progress response is too large.');chunks.push(value)}}finally{await reader.cancel()}
    const bytes=new Uint8Array(size);let offset=0;for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length}
    return JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));
  }
  function browserQueue(token,allowed=()=>true) {
    const scope=location.origin;
    return new ProgressQueue({store:new IndexedState(scope),device:`browser-${id()}`,
      send:async(method,path,body)=>{
        if(!allowed())throw Error('Progress sync is paused. Checkpoints remain queued.');
        if(location.protocol!=='https:')throw Error('Use HTTPS for shared browser progress. Local checkpoints are retained.');
        if(!token())throw Error('A personal-server token is required for progress sync.');
        return boundedJSON(await fetch(`/api/v1/sync/${path}`,{method,body,redirect:'error',signal:AbortSignal.timeout(20000),headers:{Authorization:`Bearer ${token()}`,'Content-Type':'application/json'}}));
      },
      verify:async(manifest,hash)=>{
        if(typeof manifest!=='string'||manifest.length>262144||!crypto.subtle)return false;
        const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(manifest));
        return Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,'0')).join('')===hash;
      }
    });
  }
  const api={IndexedState,ProgressQueue,browserQueue,valid,stream,fresh};
  root.CloudShelfProgress=api;
  if(typeof module!=='undefined')module.exports=api;
})(typeof globalThis!=='undefined'?globalThis:window);
