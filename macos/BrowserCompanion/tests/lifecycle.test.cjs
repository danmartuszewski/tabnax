const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const {randomUUID} = require('node:crypto');
const event = () => ({listeners:[], addListener(f) {this.listeners.push(f)}});
function fixture(source) {
  let now=0, serial=0, reads=0, timers=new Map(), ports=[];
  let windows=[{id:10,focused:true,incognito:false,tabs:[{id:1,title:'Example',active:true,incognito:false}]}];
  let getAll=async()=>windows;
  const api={runtime:{connectNative(){const p={posted:[],postMessage(m){this.posted.push(structuredClone(m))},onMessage:event(),onDisconnect:event()};ports.push(p);return p}},tabs:{},windows:{getAll(){reads++; return getAll()}}};
  for(const k of ['onCreated','onUpdated','onRemoved','onMoved','onAttached','onDetached','onActivated']) api.tabs[k]=event();
  for(const k of ['onFocusChanged','onCreated','onRemoved']) api.windows[k]=event();
  const context=vm.createContext({browser:api,tabnaxSafariAPI:api,TextEncoder,crypto:{randomUUID},setTimeout(f,delay){const id=++serial;timers.set(id,{at:now+delay,f});return id},clearTimeout(id){timers.delete(id)}});
  vm.runInContext(fs.readFileSync(path.join(__dirname,source),'utf8'),context);
  const flush=()=>new Promise(r=>setImmediate(r));
  const advance=async dt=>{const end=now+dt;while(true){const next=[...timers].filter(([id,t])=>t.at<=end).sort((a,b)=>a[1].at-b[1].at)[0];if(!next)break;now=next[1].at;timers.delete(next[0]);next[1].f();await flush()}now=end;await flush()};
  const configure=async enabled=>{const p=ports.at(-1);await p.onMessage.listeners[0]({version:1,kind:'configure',connection:p.posted[0].connection,enabled});await flush()};
  return {api,ports,context,advance,configure,flush,get reads(){return reads},setWindows(v){windows=v},setReader(f){getAll=f}};
}
module.exports = async function run() {
 for(const source of ['../background.js','../../SafariCompanion/Resources/background.js']) {
  let f=fixture(source);await f.configure(true);f.ports[0].onDisconnect.listeners[0]();await f.advance(1000);
  assert.equal(f.reads,1,'Reconnect waits for configuration');await f.configure(true);
  assert.equal(f.reads,2);assert.equal(f.ports[1].posted.filter(m=>m.kind==='snapshot').length,1,'New connection receives fresh tabs');
  f=fixture(source);await f.configure(true);const before=f.reads;
  for(let i=0;i<100;i++){f.api.tabs.onUpdated.listeners[0](1,{title:String(i)});await f.advance(100)}
  assert(f.reads-before>=40,'Continuous relevant updates must not starve snapshots');
  const irrelevant=f.reads;for(let i=0;i<10;i++)f.api.tabs.onUpdated.listeners[0](1,{favIconUrl:'icon',status:'loading'});
  await f.advance(500);assert.equal(f.reads,irrelevant,'Irrelevant events do not enumerate tabs');
  f=fixture(source);let resolve;f.setReader(()=>new Promise(r=>resolve=r));await f.configure(true);await f.configure(false);
  resolve([{id:10,focused:true,incognito:false,tabs:[{id:1,title:'Late title',incognito:false}]}]);await f.flush();
  assert.equal(f.ports[0].posted.filter(m=>m.kind==='snapshot').length,0,'Disable invalidates pending reads');
  f=fixture(source);let finish;f.setReader(()=>new Promise(r=>finish=r));await f.configure(true);
  f.ports[0].onDisconnect.listeners[0]();await f.advance(1000);f.setReader(async()=>[]);await f.configure(true);
  finish([{id:10,focused:true,incognito:false,tabs:[{id:1,title:'Obsolete lifetime',incognito:false}]}]);await f.flush();
  assert.equal(f.ports[0].posted.filter(m=>m.kind==='snapshot').length,0);
  assert.deepEqual(f.ports[1].posted.filter(m=>m.kind==='snapshot').flatMap(m=>m.tabs),[],'Old read cannot publish on a new port');
  assert.equal(f.reads,2,'Pending fresh snapshot drains after the obsolete read');
  f=fixture(source);
  const tabs=Array.from({length:4000},(_,id)=>({id,title:'界'.repeat(4096),incognito:false}));
  f.setWindows([{id:10,focused:true,incognito:false,tabs}]);await f.configure(true);
  const frames=f.ports[0].posted.filter(m=>m.kind==='snapshot');assert(frames.length>1);
  assert(frames.every(m=>Buffer.byteLength(JSON.stringify({...m,browser:'safari'}))<=1048576));
  assert.equal(new Set(frames.map(m=>m.snapshotID)).size,1);
  assert.equal(frames.flatMap(m=>m.tabs).length,4000);
  assert(frames.flatMap(m=>m.tabs).every((t,i)=>t.id===String(i)&&t.title===tabs[i].title),'Chunking preserves every identity and complete Unicode title');
  f=fixture(source);f.setWindows([{id:10,incognito:false,tabs:Array.from({length:4001},(_,id)=>({id,incognito:false}))}]);await f.configure(true);
  assert.match(f.ports[0].posted.at(-1).error,/4000/,'Unsupported counts report an explicit failure');
  console.log(source+' lifecycle checks passed: reconnect, stale reads, bounded updates, Unicode chunks and explicit limits.');
 }
};
