(function(root){
  const layouts=new Set(['scroll','single','spread','manga']);
  const itemPattern=/^[A-Za-z0-9_-]{1,128}$/;
  const progressMarker=id=>`native-progress-imported:v1:${id}`;
  const layoutMarker='native-layout-imported:v1';
  const readProgress=(storage,key)=>{try{const value=JSON.parse(storage.getItem(key)||'null');return value&&Number.isInteger(value.page)&&Number.isInteger(value.total)&&value.page>0&&value.total>0?value:null}catch(_){return null}};
  const importProgress=(storage,native,id,value,layout)=>{
    if(!native.importLegacyReaderProgress||!itemPattern.test(id))return false;
    const acknowledged=!!native.importLegacyReaderProgress(id,value.page,value.total,layouts.has(value.layout)?value.layout:layout);
    if(acknowledged)storage.setItem(progressMarker(id),'1');
    return acknowledged;
  };
  function sync(storage,catalog,native,currentLayout){
    if(!native)return currentLayout;
    if(!storage.getItem(layoutMarker)&&native.importLegacyReaderLayout&&native.importLegacyReaderLayout(currentLayout))storage.setItem(layoutMarker,'1');
    const nativeLayout=native.getNativeReaderLayout&&native.getNativeReaderLayout();
    if(layouts.has(nativeLayout)){currentLayout=nativeLayout;storage.setItem('readerLayout',currentLayout)}

    const keys=[];
    for(let index=0;index<storage.length;index++)keys.push(storage.key(index));
    for(const key of keys){
      const match=key&&key.match(/^progress:([A-Za-z0-9_-]{1,128})$/);
      if(!match||storage.getItem(progressMarker(match[1])))continue;
      const value=readProgress(storage,key);
      if(value)importProgress(storage,native,match[1],value,currentLayout);
    }

    if(native.getNativeReaderProgress){for(const item of catalog){
      const key='progress:'+item.id;
      const existing=readProgress(storage,key);
      if(existing&&!storage.getItem(progressMarker(item.id)))continue;
      try{
        const value=JSON.parse(native.getNativeReaderProgress(item.id)||'null');
        if(value&&Number.isInteger(value.page)&&value.page>0){
          const total=existing?.total||item.media?.comic?.pageCount||value.page;
          storage.setItem(key,JSON.stringify({page:value.page,total,layout:value.layout}));
        }
      }catch(_){}
    }}

    // Export every origin entry after native seeding too. Matching imports preserve native scroll fraction.
    const exportKeys=[];
    for(let index=0;index<storage.length;index++)exportKeys.push(storage.key(index));
    for(const key of exportKeys){
      const match=key&&key.match(/^progress:([A-Za-z0-9_-]{1,128})$/),value=match&&readProgress(storage,key);
      if(value)importProgress(storage,native,match[1],value,currentLayout);
    }
    return currentLayout;
  }
  function pagedTarget(index,count,delta,spread){
    if(count<=0)return 0;
    if(!spread)return Math.max(0,Math.min(count-1,index+delta));
    const slot=Math.floor(index/2),lastSlot=Math.floor((count-1)/2),target=Math.max(0,Math.min(lastSlot,slot+delta));
    return target===slot?index:Math.min(count-1,target*2+(index%2));
  }
  function slotStart(index,spread){return spread?Math.floor(index/2)*2:index}
  function save(storage,native,id,page,total,layout){
    const value={page,total,layout};
    storage.setItem('progress:'+id,JSON.stringify(value));
    if(native)importProgress(storage,native,id,value,layout);
  }
  const api={layouts,sync,save,progressMarker,pagedTarget,slotStart};
  root.CloudShelfLegacyProgress=api;
  if(typeof module!=='undefined'&&module.exports)module.exports=api;
})(typeof window!=='undefined'?window:globalThis);
