'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
function events(){const handlers=new Map();return {handlers,addEventListener(type,fn){if(!handlers.has(type))handlers.set(type,new Set());handlers.get(type).add(fn);},removeEventListener(type,fn){handlers.get(type)?.delete(fn);},emit(type,event={}){for(const fn of [...(handlers.get(type)||[])])fn(event);}};}
const win=events(),doc=events();let indicator,frames=new Map(),nextFrame=1,clock=0,claims=0;
doc.body={append(node){indicator=node;}};
doc.createElement=()=>({style:{},setAttribute(){},remove(){this.removed=true;}});
const reader={...events(),scrollHeight:1200,clientHeight:400,clientWidth:500,scrollTop:400,getBoundingClientRect:()=>({top:100,left:150})};
const text={parentElement:reader,closest:()=>null,scrollWidth:0,clientWidth:0,scrollHeight:0,clientHeight:0};
const context=vm.createContext({window:win,document:doc,performance:{now:()=>clock},setTimeout:fn=>fn(),getComputedStyle:node=>node.style||{},requestAnimationFrame:fn=>{const id=nextFrame++;frames.set(id,fn);return id;},cancelAnimationFrame:id=>frames.delete(id)});
vm.runInContext(fs.readFileSync(__dirname+'/reader-autoscroll.js','utf8'),context);
const stop=context.installReaderAutoScroll(reader,()=>claims++);
function middle(target=text,values={}){const event={button:1,target,clientX:180,clientY:250,preventDefault(){this.prevented=true;},...values};reader.emit('mousedown',event);return event;}
function step(delta=16){const [id,fn]=frames.entries().next().value;frames.delete(id);clock+=delta;fn(clock);}
let event=middle();assert(event.prevented);assert.equal(indicator.style.left,'180px');assert.equal(indicator.style.top,'250px');assert.equal(frames.size,0,'No idle animation frame');
win.emit('mouseup',{button:1});win.emit('mousemove',{clientX:180,clientY:258});assert.equal(frames.size,0,'Pointer remains in dead zone');assert.equal(claims,0,'Arming does not cancel reading navigation');
win.emit('wheel',{});assert(!indicator.removed,'Ordinary wheel keeps the reading anchor');
win.emit('mousemove',{clientX:180,clientY:300});step();step();assert(reader.scrollTop>400,'Pointer below anchor scrolls down');
const lower=reader.scrollTop;win.emit('mousemove',{clientX:180,clientY:200});step();assert(reader.scrollTop<lower,'Pointer above anchor scrolls up');
assert.equal(claims,1,'Only the first effective movement claims reading ownership');
event={button:0,preventDefault(){this.prevented=true;},stopPropagation(){this.stopped=true;}};win.emit('mousedown',event);assert(event.prevented&&event.stopped);assert(indicator.removed);assert.equal(frames.size,0);
middle();win.emit('mousemove',{clientX:180,clientY:280});win.emit('mouseup',{button:1});assert(indicator.removed,'Releasing a middle-button drag ends scrolling');assert.equal(frames.size,0);
middle();win.emit('keydown',{key:'Escape',preventDefault(){},stopPropagation(){}});assert(indicator.removed);
middle();stop();assert(indicator.removed,'Changing the view ends scrolling');
reader.scrollTop=799;middle();win.emit('mouseup',{button:1});win.emit('mousemove',{clientX:180,clientY:300});step();assert.equal(reader.scrollTop,800);assert.equal(frames.size,0,'Animation stops at boundary');
win.emit('mousemove',{clientX:180,clientY:200});step();assert(reader.scrollTop<800,'Moving inward resumes from boundary');
win.emit('wheel',{deltaY:32});assert(!indicator.removed,'Wheel motion while the reader has room keeps the anchor');
reader.scrollTop=800;win.emit('wheel',{deltaY:32});assert(indicator.removed,'Outward wheel at the boundary ends the mode');
middle(text,{clientX:152,clientY:101});assert.equal(indicator.style.left,'174.5px');assert.equal(indicator.style.top,'124.5px','Marker clamps to the reader, not the browser');stop();
assert(!middle(text,{ctrlKey:true}).prevented,'Modified mouse gesture keeps its normal route');
let roundedTop=400;Object.defineProperty(reader,'scrollTop',{get:()=>roundedTop,set:top=>{roundedTop=Math.round(top)}});
middle();win.emit('mouseup',{button:1});win.emit('mousemove',{clientX:180,clientY:263});
for(let i=0;i<16;i++)step();
assert(roundedTop>400,'Small offsets accumulate on browsers that round scrollTop');stop();
const input={...text,closest:()=>({})};assert(!middle(input).prevented,'Editable and interactive elements keep their middle button');
const inner={...text,parentElement:reader,style:{overflowX:'auto'},scrollWidth:300,clientWidth:100};assert(!middle(inner).prevented,'Nested scrolling area keeps its own interaction');
reader.scrollHeight=reader.clientHeight;assert(!middle().prevented,'No anchor when reading viewport cannot scroll');
console.log('PASS: reading autoscroll direction, dead zone, drag/click/key exit, nested controls and idle cleanup.');
