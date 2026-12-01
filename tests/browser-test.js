const {chromium}=require('/app/core/meetings/modules/remote-browser/node_modules/playwright');
const assert=require('node:assert/strict');
const {disableTeamsCamera}=require('/test/candidate.js');
(async()=>{const browser=await chromium.launch({headless:true,args:['--no-sandbox']});const page=await browser.newPage();
const html='<button id="cam" aria-label="Turn off camera" onclick="this.setAttribute(\'aria-label\',\'Turn on camera\')">Camera</button><button id="mic" aria-label="Turn off microphone" onclick="window.micClicked=true">Mic</button>';
await page.setContent(html);assert.equal(await disableTeamsCamera(page),'turned-off');assert.equal(await page.locator('#cam').getAttribute('aria-label'),'Turn on camera');assert.equal(await page.evaluate(()=>!!window.micClicked),false);assert.equal(await disableTeamsCamera(page),'already-off');await page.locator('#cam').evaluate(el=>el.remove());assert.equal(await disableTeamsCamera(page),'unknown');await browser.close();console.log('PASS isolated Chromium: camera state transition and unknown; microphone untouched');})().catch(e=>{console.error(e);process.exit(1)});
