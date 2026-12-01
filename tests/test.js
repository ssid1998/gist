const assert=require('node:assert/strict');
const {disableTeamsCamera,trust}=require('./candidate');
function fake(initial) {
 let state=initial, clicks=[];
 return { clicks, get state(){return state}, locator(selector) { let target=selector.includes('Turn off camera')?'off': 'on'; return {first(){return this}, async isVisible(){return target==='off'?state==='on':state==='off'}, async click(){clicks.push('camera');state='off'}}}};
}
(async()=>{
 let on=fake('on'); assert.equal(await disableTeamsCamera(on),'turned-off');assert.equal(on.state,'off');assert.deepEqual(on.clicks,['camera']);
 let off=fake('off'); assert.equal(await disableTeamsCamera(off),'already-off');assert.deepEqual(off.clicks,[]);
 let unknown=fake('unknown');assert.equal(await disableTeamsCamera(unknown),'unknown');assert.deepEqual(unknown.clicks,[]);
 assert.equal(trust({admitted:false,iceState:'failed',now:0}).state,'idle');
 let x=trust({admitted:true,iceState:'failed',now:100});assert.equal(x.state,'checking');
 x=trust({admitted:true,iceState:'failed',now:10100,failedSince:x.failedSince});assert.equal(x.state,'connection-unconfirmed');
 x=trust({admitted:true,iceState:'connected',now:10200,failedSince:x.failedSince});assert.equal(x.state,'connected');assert.equal(x.failedSince,null);
 assert.equal(trust({admitted:true,iceState:'disconnected',now:11000}).state,'checking');
 assert.equal(trust({admitted:true,iceState:'connected',collision:true,now:10001,failedSince:0}).state,'connection-unconfirmed');
 console.log('PASS camera on/off/unknown, audio untouched; fail threshold, reconnect, transient and idle');
})().catch(e=>{console.error(e);process.exit(1)});
