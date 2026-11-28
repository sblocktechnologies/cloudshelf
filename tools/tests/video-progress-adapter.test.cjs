const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const source=fs.readFileSync('internal/server/web/video/video.js','utf8');
const adapter=source.slice(source.indexOf('function writeProgress('),source.indexOf('function updateControls('));
function context(capture,api){
 const status={textContent:''};
 const value={preparing:false,current:{id:'fixture',sha256:'a'.repeat(64)},video:{duration:100,currentTime:90,ended:false},progressWrites:Promise.resolve(),legacyProgressWrites:Promise.resolve(),lastWrite:0,state:{items:[]},progressUI:{capture},api,$:()=>status,AbortSignal,
 sharedVideoRecord:(item,body)=>({itemId:item.id,content:item.sha256,locator:{position:body.positionSeconds,completed:body.completed}})};
 vm.createContext(value);vm.runInContext(adapter,value);return {value,status};
}
test('a stalled legacy request cannot block durable backward video capture',async()=>{
 const captures=[];let requests=0;
 const {value}=context(async r=>captures.push(r),()=>{requests++;return new Promise(()=>{})});
 const bounded=p=>Promise.race([p,new Promise((_,reject)=>setTimeout(()=>reject(Error('capture waited for network')),200))]);
 await bounded(value.writeProgress(true));value.video.currentTime=10;await bounded(value.writeProgress(true));
 assert.deepEqual(captures.map(r=>r.locator.position),[90,10]);assert.equal(requests,1);
});
test('a local commit failure cannot publish progress to the legacy server',async()=>{
 let requests=0;const {value,status}=context(async()=>{throw Error('storage full')},async()=>requests++);
 await value.writeProgress(true);assert.equal(requests,0);assert.equal(status.textContent,'storage full');
});
