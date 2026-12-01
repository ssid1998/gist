// Isolated candidate only. Not connected to gist or the production bot.
// A Teams-only camera-off experiment; never touches audio controls.
async function disableTeamsCamera(page) {
  const off = page.locator('button[aria-label*="Turn off camera"], button[aria-label*="Turn camera off"], button[aria-label*="Turn off video"], button[aria-label*="Turn video off"]').first();
  if (await off.isVisible()) { await off.click(); return 'turned-off'; }
  const on = page.locator('button[aria-label*="Turn on camera"], button[aria-label*="Turn camera on"], button[aria-label*="Turn on video"], button[aria-label*="Turn video on"]').first();
  if (await on.isVisible()) return 'already-off';
  return 'unknown'; // never claim camera is off when controls are absent
}
// Do not terminate a meeting based on silence, a roster, or a transient signal.
// This candidate only changes display trust, not the bot's lifecycle.
function trust({admitted, iceState, collision, now, failedSince, threshold = 10000}) {
  if (!admitted) return {state:'idle', failedSince:null};
  if (collision || iceState === 'failed' || iceState === 'closed') {
    const since = failedSince ?? now;
    return {state: now - since >= threshold ? 'connection-unconfirmed' : 'checking', failedSince:since};
  }
  if (iceState === 'connected' || iceState === 'completed') return {state:'connected', failedSince:null};
  return {state:'checking', failedSince:null};
}
module.exports={disableTeamsCamera,trust};
