'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const app=fs.readFileSync(__dirname+'/app.js','utf8');
const nodes=new Map(), node=id=>{if(!nodes.has(id))nodes.set(id,{});return nodes.get(id);};
const c=vm.createContext({$:node,state:{active:'one',conversations:[{id:'one',draft:'未发送的输入',entries:[{question:'可继续修改'}]},{id:'two',draft:'另一份输入'}]},
  window:{},documentTargetID:null,relationId:()=>null,requests:new Map(),released:[],conversationStorage:{release(item){c.released.push(item.id);}},
  openTabs:['one','two'],activeView:'one',stopped:[],persisted:0,
  saveReading(){},historyDialog:{commit(){},refresh(){}},renderTabs(){},
  stopConversation(id){c.stopped.push(id);},persist(){c.persisted++;return true;},
  openConversation(id){c.activeView=c.state.active=id;},showView(id){c.activeView=id;}});
vm.runInContext(app.slice(app.indexOf('function closeTab(id){'),app.indexOf('function showSettings()'))+
  app.slice(app.indexOf("$('workspace-tabs').onmousedown="),app.indexOf("$('workspace-tabs').onkeydown=")),c);
function event(button,id){return {button,prevented:false,preventDefault(){this.prevented=true;},target:{closest(){return id?{dataset:{tab:id}}:null;}}};}
const tabs=node('workspace-tabs');
const updates=[];
c.documentTargetID=c.state.documentTargetID='two';
c.annotationOwner={id:'two'};
c.commitAnnotation=()=>updates.push('commit');
c.renderPDFPins=()=>updates.push('pdf');
c.refreshSourcePins=()=>updates.push('source');
let e=event(1,'two');tabs.onmousedown(e);assert(e.prevented);
tabs.onauxclick(e);assert.deepEqual(Array.from(c.openTabs),['one']);assert.equal(c.activeView,'one');
assert.equal(c.state.conversations[1].draft,'另一份输入');
assert.equal(c.documentTargetID,null);assert.equal(c.state.documentTargetID,null);
assert.deepEqual(updates,['commit','pdf','source']);
for(const button of [0,2]){e=event(button,'one');tabs.onauxclick(e);assert(!e.prevented);assert.equal(c.openTabs.length,1);}
e=event(1,null);tabs.onauxclick(e);assert(!e.prevented);assert.equal(c.openTabs.length,1);
e=event(1,'one');tabs.onauxclick(e);assert(e.prevented);assert.equal(c.openTabs.length,0);assert.equal(c.activeView,null);
assert.equal(c.state.conversations[0].draft,'未发送的输入');assert.equal(c.state.conversations[0].entries[0].question,'可继续修改');
assert(node('closed').hidden===false);assert.equal(c.persisted,2);assert.deepEqual(Array.from(c.stopped),['two','one']);
console.log('Middle-click tabs: native close path, inactive/active tabs, non-middle/blank protection and retained conversation/input passed.');

assert.deepEqual(Array.from(c.released),['two','one']);
node('annotation-editor').contains=target=>target===node('annotation-input');
let focus=null, modal=false;
c.document={querySelector:()=>modal};
c.openTabs=['one','settings','two'];c.activeView='one';c.state.active='one';
function rebuildTitles(){
 tabs.children=c.openTabs.map(id=>({dataset:{tab:id},click(){
  if(id==='settings')c.showView(id);else c.openConversation(id);
  rebuildTitles();
 },focus(){assert(tabs.children.includes(this));focus=id;}}));
}
rebuildTitles();
const cycleStart=app.indexOf('function cycleWorkspaceTab(');
vm.runInContext(app.slice(cycleStart,app.indexOf("document.addEventListener('keydown'",cycleStart)),c);
node('composer').focus=()=>{focus='composer:'+c.activeView;};
function cycle(shiftKey=false,options={}){
 const input={target:node('composer'),key:'Tab',ctrlKey:true,shiftKey,prevented:false,stopped:false,
  preventDefault(){this.prevented=true;},stopPropagation(){this.stopped=true;},...options};
 c.cycleWorkspaceTab(input);assert.equal(input.stopped,input.prevented);return input.prevented;
}
assert(!cycle(false,{target:node('annotation-input')}));assert.equal(c.activeView,'one');
assert(cycle());assert.equal(c.activeView,'settings');assert.equal(focus,'settings');
assert(cycle());assert.equal(c.activeView,'two');assert.equal(focus,'composer:two');
assert(cycle());assert.equal(c.activeView,'one');assert.equal(focus,'composer:one');
assert(cycle(true));assert.equal(c.activeView,'two');assert.equal(focus,'composer:two');
assert(cycle(false,{repeat:true}));assert.equal(c.activeView,'two');
modal=true;assert(!cycle());assert.equal(c.activeView,'two');modal=false;
assert(!cycle(false,{ctrlKey:false}));
assert.deepEqual(c.state.conversations.map(item=>item.draft),['未发送的输入','另一份输入']);
console.log('Workspace cycle: forward and backward wrapping, composer and settings focus, modal protection and retained drafts passed.');

const blank={id:'blank',title:'新对话',draft:'',entries:[],turns:[],permission:'完全访问',model:'default',effort:'高'};
let next=1;
const newTab=vm.createContext({$:()=>({focus(){}}),activeView:'history',catalogProvider:true,state:{conversations:[blank]},requests:new Map(),
  current:()=>newTab.state.conversations.find(c=>c.id===newTab.state.active),
  defaultModel:()=> 'default',defaultEffort:()=> '高',crypto:{randomUUID:()=> 'fresh-'+next++},
  saveReading(){},record(){},openConversation(id){newTab.activeView=newTab.state.active=id;}});
vm.runInContext(app.slice(app.indexOf('function newConversation(){'),app.indexOf('function search(){')),newTab);
newTab.newConversation();assert.equal(newTab.state.active,'blank');assert.equal(newTab.state.conversations.length,1);
blank.draft='尚未发送';newTab.newConversation();assert.equal(newTab.state.active,'fresh-1');assert.equal(blank.draft,'尚未发送');
newTab.newConversation();assert.equal(newTab.state.active,'fresh-1');assert.equal(newTab.state.conversations.length,2);
newTab.state.conversations[1].modelPreferenceExplicit=true;
newTab.newConversation();assert.equal(newTab.state.active,'fresh-2');assert.equal(newTab.state.conversations.length,3);
console.log('New tabs: reuse a pristine conversation, keep drafts and remember explicit model preferences.');
