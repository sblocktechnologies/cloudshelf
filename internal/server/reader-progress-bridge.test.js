const test=require('node:test');
const assert=require('node:assert/strict');
const bridge=require('./web/reader-progress-bridge.js');

class MemoryStorage {
  constructor(values={}){this.values=new Map(Object.entries(values))}
  get length(){return this.values.size}
  key(index){return [...this.values.keys()][index]??null}
  getItem(key){return this.values.has(key)?this.values.get(key):null}
  setItem(key,value){this.values.set(key,String(value))}
}

function nativeBridge(){
  const state=new Map(),imports=[];
  return {
    imports,
    importLegacyReaderLayout:()=>true,
    getNativeReaderLayout:()=> 'spread',
    importLegacyReaderProgress(id,page,total,layout){imports.push({id,page,total,layout});state.set(id,{page,layout});return true},
    getNativeReaderProgress(id){return state.has(id)?JSON.stringify(state.get(id)):null},
  };
}

test('each localStorage origin imports before native fallback seeding',()=>{
  const native=nativeBridge();
  const catalog=[{id:'comic'}];
  const serverOrigin=new MemoryStorage({'progress:comic':JSON.stringify({page:2,total:10,layout:'single'})});
  const fileOrigin=new MemoryStorage({'progress:comic':JSON.stringify({page:8,total:10,layout:'manga'})});

  bridge.sync(serverOrigin,catalog,native,'scroll');
  bridge.sync(fileOrigin,catalog,native,'scroll');

  assert.deepEqual(native.imports.filter((value,index,all)=>index===0||value.page!==all[index-1].page).map(value=>value.page),[2,8]);
  assert.equal(JSON.parse(fileOrigin.getItem('progress:comic')).page,8);
  assert.equal(fileOrigin.getItem(bridge.progressMarker('comic')),'1');
});

test('unacknowledged origin progress is never overwritten by native state',()=>{
  const storage=new MemoryStorage({'progress:comic':JSON.stringify({page:7,total:10,layout:'single'})});
  const native={
    importLegacyReaderLayout:()=>true,
    getNativeReaderLayout:()=> 'single',
    importLegacyReaderProgress:()=>false,
    getNativeReaderProgress:()=>JSON.stringify({page:3,layout:'single'}),
  };

  bridge.sync(storage,[{id:'comic'}],native,'single');

  assert.equal(JSON.parse(storage.getItem('progress:comic')).page,7);
  assert.equal(storage.getItem(bridge.progressMarker('comic')),null);
});

test('spread fallback preserves upper locator and moves by slots',()=>{
  assert.equal(bridge.slotStart(1,true),0);
  assert.equal(bridge.pagedTarget(1,6,-1,true),1);
  assert.equal(bridge.pagedTarget(1,6,1,true),3);
  assert.equal(bridge.pagedTarget(5,6,1,true),5);
  assert.equal(bridge.pagedTarget(3,5,1,true),4);
  assert.equal(bridge.pagedTarget(4,5,-1,true),2);
});
