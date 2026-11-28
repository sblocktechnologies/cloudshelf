(function(root){
  'use strict';
  const element=(tag,text)=>{const n=document.createElement(tag);if(text)n.textContent=text;return n};
  class ProgressUI {
    constructor(host,token=()=>sessionStorage.getItem('cloudshelfProgressToken')||'') {
      this.token=token;this.current=null;this.error='';this.epoch=0;
      this.enableKey=`cloudshelf-progress-enabled:${location.origin}`;
      this.queue=CloudShelfProgress.browserQueue(token,()=>this.enabled());
      this.queue.store.open.catch(error=>this.fail(error));
      const bar=element('section');bar.style.cssText='padding:8px;display:flex;gap:12px;align-items:center;flex-wrap:wrap';
      this.label=element('span','Progress: Local');this.label.setAttribute('role','status');
      this.button=element('button','Saved progress');this.button.onclick=()=>this.review();
      const settings=element('button','Progress sync');settings.onclick=()=>this.settings();
      bar.append(this.label,this.button,settings);host.prepend(bar);
      this.dialog=element('dialog');this.dialog.style.cssText='background:#10202a;color:#fff;border:1px solid #81939f;border-radius:12px;max-width:min(90vw,640px);max-height:85vh;overflow:auto';document.body.append(this.dialog);
      addEventListener('online',()=>this.sync());document.addEventListener('visibilitychange',()=>{if(document.visibilityState==='visible')this.sync()});
      setInterval(()=>{if(document.visibilityState==='visible')this.sync()},60000);
      addEventListener('storage',event=>{if(event.key===this.enableKey)this.refresh()});
    }
    enabled(){return localStorage.getItem(this.enableKey)==='true'}
    fail(error){this.error=error.message||String(error);this.label.textContent=this.error}
    async refresh(){const current=this.current;try{const status=current?await this.queue.status(current):'Local';if(current===this.current)this.label.textContent=this.error||`Progress: ${status}${this.enabled()?'':' (sync paused)'}`}catch(e){this.fail(e)}}
    async sync(){if(!this.enabled())return;try{await this.queue.sync();this.error='';await this.refresh()}catch(e){this.fail(e)}}
    async enter(record,resume,validate=()=>true){const epoch=++this.epoch;this.current=record;this.resume=resume;this.validate=validate;this.lastReview=null;try{const result=await this.queue.open(record);if(epoch!==this.epoch)return null;this.lastReview=result.review;await this.refresh();return result.record}catch(e){this.fail(e);return null}}
    capture(record){return this.queue.capture(record).then(()=>{this.error='';this.refresh();this.sync()}).catch(error=>{this.fail(error);throw error})}
    closeButton(){const button=element('button','Close');button.onclick=()=>this.dialog.close();return button}
    settings(){
      this.dialog.replaceChildren(element('h2','Personal-server progress'));
      this.dialog.append(element('p','All checkpoint versions are retained. Sync requires HTTPS and your personal-server token. Pausing sync does not remove local or server records.'));
      const label=element('label'),check=element('input');check.type='checkbox';check.checked=this.enabled();label.append(check,document.createTextNode(' Enable progress sync'));
      check.onchange=()=>{try{localStorage.setItem(this.enableKey,String(check.checked));this.error='';this.refresh();if(check.checked)this.sync()}catch(e){this.fail(e)}};
      const tokenLabel=element('label','Server access token (this tab only)'),input=element('input');input.type='password';input.autocomplete='off';input.setAttribute('aria-label','Progress server access token');input.style.cssText='display:block;background:white;color:black;width:90%;margin:12px 0';
      tokenLabel.append(input);const save=element('button','Use token');save.onclick=()=>{if(location.protocol!=='https:'){this.fail(Error('Use HTTPS before entering a server token.'));return}sessionStorage.setItem('cloudshelfProgressToken',input.value.trim());input.value='';window.dispatchEvent(new Event('cloudshelf-progress-token'));this.sync()};
      const exportButton=element('button','Export retained history');exportButton.onclick=async()=>{try{const data=await this.queue.store.read(),legacy={};for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(/^progress(?::|-edition:)/.test(key))legacy[key]=localStorage.getItem(key)}const url=URL.createObjectURL(new Blob([JSON.stringify({version:1,origin:location.origin,data,legacy},null,2)],{type:'application/json'})),link=element('a');link.href=url;link.download='cloudshelf-progress.json';link.click();setTimeout(()=>URL.revokeObjectURL(url),60000)}catch(e){this.fail(e)}};
      this.dialog.append(label,tokenLabel,save,exportButton,this.closeButton());this.dialog.showModal();
    }
    async review(){
      if(!this.current){this.settings();return}
      const current=this.current;
      try{
        const review=await this.queue.review(current);
        if(current!==this.current)return;
        this.dialog.replaceChildren(element('h2','Saved progress'),element('p','Choose a checkpoint explicitly. Other versions remain retained. A checkpoint from a changed file is not used for this item.'));
        if(!review.complete)this.dialog.append(element('p','Some server heads are not downloaded yet. Sync again before resolving them.'));
        const rows=[...review.local.map(op=>({value:op,label:`Local${op.ack?` revision ${op.ack.revision}`:' queued'}`})),...review.remote.map(row=>({value:row,label:`Server revision ${row.revision} (${row.record.device})`}))];
        if(!rows.length)this.dialog.append(element('p','No verified checkpoint is available for this file.'));
        for(const row of rows){
          const p=row.value.record.locator,position=Number.isInteger(p.page)?`Page ${p.page+1}`:`${Math.floor(p.position)} seconds`;
          const button=element('button',`${row.label}: ${position}`);button.style.cssText='display:block;margin:12px 0';button.disabled=!review.complete;
          button.onclick=async()=>{try{if(current!==this.current)throw Error('The open item changed. Review its checkpoints.');if(!this.validate(row.value.record.locator))throw Error('This checkpoint is not applicable to the loaded media.');button.disabled=true;await this.queue.choose(row.value,review);if(current===this.current)this.resume(row.value.record.locator);this.dialog.close();this.refresh();this.sync()}catch(e){this.fail(e);button.disabled=false;this.dialog.append(element('p',e.message))}};
          this.dialog.append(button);
        }
        this.dialog.append(this.closeButton());this.dialog.showModal();
      }catch(e){this.fail(e)}
    }
  }
  root.CloudShelfProgressUI=ProgressUI;
})(typeof globalThis!=='undefined'?globalThis:window);
