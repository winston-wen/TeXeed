'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const app=fs.readFileSync(__dirname+'/app.js','utf8');
const nodes=new Map(), node=id=>{if(!nodes.has(id))nodes.set(id,{});return nodes.get(id);};
const c=vm.createContext({$:node,state:{active:'one',conversations:[{id:'one',draft:'未发送的输入',entries:[{question:'可继续修改'}]},{id:'two',draft:'另一份输入'}]},
  openTabs:['one','two'],activeView:'one',stopped:[],persisted:0,
  annotationOwner:null,conversationStorage:{release(){}},renderBubbles(){},saveReading(){},historyDialog:{commit(){},refresh(){}},renderTabs(){},
  stopConversation(id){c.stopped.push(id);},persist(){c.persisted++;},
  openConversation(id){c.activeView=c.state.active=id;},showView(id){c.activeView=id;}});
vm.runInContext(app.slice(app.indexOf('function closeTab(id){'),app.indexOf('function showSettings()'))+
  app.slice(app.indexOf("$('workspace-tabs').onmousedown="),app.indexOf("$('workspace-tabs').onkeydown=")),c);
function event(button,id){return {button,prevented:false,preventDefault(){this.prevented=true;},target:{closest(){return id?{dataset:{tab:id}}:null;}}};}
const tabs=node('workspace-tabs');
let e=event(1,'two');tabs.onmousedown(e);assert(e.prevented);
tabs.onauxclick(e);assert.deepEqual(Array.from(c.openTabs),['one']);assert.equal(c.activeView,'one');
assert.equal(c.state.conversations[1].draft,'另一份输入');
for(const button of [0,2]){e=event(button,'one');tabs.onauxclick(e);assert(!e.prevented);assert.equal(c.openTabs.length,1);}
e=event(1,null);tabs.onauxclick(e);assert(!e.prevented);assert.equal(c.openTabs.length,1);
e=event(1,'one');tabs.onauxclick(e);assert(e.prevented);assert.equal(c.openTabs.length,0);assert.equal(c.activeView,null);
assert.equal(c.state.conversations[0].draft,'未发送的输入');assert.equal(c.state.conversations[0].entries[0].question,'可继续修改');
assert(node('closed').hidden===false);assert.equal(c.persisted,2);assert.deepEqual(Array.from(c.stopped),['two','one']);
console.log('Middle-click tabs: native close path, inactive/active tabs, non-middle/blank protection and retained conversation/input passed.');

let focus=null, modal=false;
node('composer').focus=()=>{focus='composer:'+c.activeView;};
c.document={querySelector:()=>modal};
c.openTabs=['one','settings','two'];c.activeView='one';c.state.active='one';
tabs.children=c.openTabs.map(id=>({dataset:{tab:id},click:()=>id==='settings'?c.showView(id):c.openConversation(id),focus:()=>{focus=id;}}));
const cycleStart=app.indexOf('function cycleWorkspaceTab(');
vm.runInContext(app.slice(cycleStart,app.indexOf("document.addEventListener('keydown'",cycleStart)),c);
function cycle(shiftKey=false,options={}){
 const input={key:'Tab',ctrlKey:true,shiftKey,prevented:false,preventDefault(){this.prevented=true;},...options};
 c.cycleWorkspaceTab(input);return input.prevented;
}
assert(cycle());assert.equal(c.activeView,'settings');assert.equal(focus,'settings');
assert(cycle());assert.equal(c.activeView,'two');assert.equal(focus,'composer:two');
assert(cycle());assert.equal(c.activeView,'one');
assert(cycle(true));assert.equal(c.activeView,'two');assert.equal(focus,'composer:two');
assert(cycle(false,{repeat:true}));assert.equal(c.activeView,'two');
modal=true;assert(!cycle());assert.equal(c.activeView,'two');modal=false;
assert(!cycle(false,{ctrlKey:false}));
assert.deepEqual(c.state.conversations.map(item=>item.draft),['未发送的输入','另一份输入']);
console.log('Workspace cycle: forward and backward wrapping, selection focus, modal protection and retained drafts passed.');
