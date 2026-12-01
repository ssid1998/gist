"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.joinMicrosoftTeams = joinMicrosoftTeams;
const _host_1 = require("../_host");
const selectors_1 = require("./selectors");
const modals_1 = require("./modals");
const auth_redirect_1 = require("./auth-redirect");
// NOTE vs the monolith: the WebRTC remote-audio hook and the voice-agent
// virtual-camera flow are RECORDING/HOST concerns and stay outside this brick.
// An embedder that records installs its own page.addInitScript BEFORE calling
// joinMicrosoftTeams — the join layer only enters and observes.
async function warmUpTeamsMediaDevices(page) {
    try {
        const result = await page.evaluate(async () => {
            try {
                if (!navigator.mediaDevices?.getUserMedia) {
                    return "getUserMedia unavailable";
                }
                const stream = await navigator.mediaDevices.getUserMedia({ audio: true, video: true });
                const tracks = stream.getTracks();
                tracks.forEach((track) => track.stop());
                return `media warm-up success (tracks=${tracks.length})`;
            }
            catch (err) {
                return `media warm-up failed: ${err?.message || err}`;
            }
        });
        (0, _host_1.log)(`[Teams Join] ${result}`);
    }
    catch (err) {
        (0, _host_1.log)(`[Teams Join] Media warm-up evaluate failed: ${err?.message || err}`);
    }
}
/**
 * Wait for the anonymous pre-join screen.
 *
 * The loop watches the URL as well as the DOM: Teams can bounce the meetup-join to the Microsoft
 * sign-in host at any point (it is a client-side navigation, so it happens mid-wait as readily as
 * before the first tick). A sign-in page is terminal on sight — waiting out the timeout there
 * buys nothing but a misleading "pre-join readiness" verdict on a page that has no pre-join.
 *
 * `requestedHost` is the host of the meeting link we were asked to open. A readiness timeout is
 * terminal when the page ended up on neither that host nor a Teams host — there is no pre-join to
 * be slow. Timing out ON one of those hosts stays advisory: a genuinely slow Teams pre-join is a
 * thing, and the later steps still get their chance at it.
 */
async function waitForTeamsPreJoinReadiness(page, timeoutMs, requestedHost) {
    const start = Date.now();
    let mediaWarmupAttempted = false;
    let continueClickAttempts = 0;
    let continueWithoutMediaClickAttempts = 0;
    while (Date.now() - start < timeoutMs) {
        if ((0, auth_redirect_1.isMicrosoftLoginUrl)(page.url()))
            throw (0, auth_redirect_1.authRedirectError)(page.url());
        // v0.10.5 — "Continue without audio or video" confirmation modal.
        // Teams renders this BEFORE the prejoin name input when Chromium's
        // media-permission state is "denied". The modal is intermittent
        // (depends on permission cache state at page boot) but when it
        // appears it BLOCKS the prejoin from rendering — Join now never
        // enables until the modal is dismissed. Click through it eagerly
        // so the prejoin can proceed.
        const continueWithoutMediaSelector = selectors_1.teamsContinueWithoutMediaSelectors.join(", ");
        const continueWithoutMediaVisible = await page
            .locator(continueWithoutMediaSelector)
            .first()
            .isVisible()
            .catch(() => false);
        if (continueWithoutMediaVisible && continueWithoutMediaClickAttempts < 3) {
            continueWithoutMediaClickAttempts += 1;
            (0, _host_1.log)(`ℹ️ "Continue without audio or video" modal detected, clicking through ` +
                `(attempt ${continueWithoutMediaClickAttempts})...`);
            try {
                await page.locator(continueWithoutMediaSelector).first().click({ timeout: 5000 });
                (0, _host_1.log)('✅ Dismissed "Continue without audio or video" modal');
            }
            catch (err) {
                (0, _host_1.log)(`ℹ️ Could not click "Continue without audio or video": ${err?.message || err}`);
            }
            await page.waitForTimeout(500);
            continue;
        }
        const joinNowVisible = await page.locator('button:has-text("Join now"), [aria-label*="Join now"]').first().isVisible().catch(() => false);
        const cancelVisible = await page.locator('button:has-text("Cancel"), [aria-label*="Cancel"]').first().isVisible().catch(() => false);
        const nameInputVisible = await page.locator(selectors_1.teamsNameInputSelectors.join(", ")).first().isVisible().catch(() => false);
        const cameraControlVisible = await page
            .locator([
            'button[aria-label="Turn on video"]',
            'button[aria-label="Turn off video"]',
            'button[aria-label="Turn on camera"]',
            'button[aria-label="Turn off camera"]',
            'button[aria-label="Turn camera on"]',
            'button[aria-label="Turn camera off"]',
            ...selectors_1.teamsVideoOptionsButtonSelectors
        ].join(", "))
            .first()
            .isVisible()
            .catch(() => false);
        const computerAudioVisible = await page.locator(selectors_1.teamsComputerAudioRadioSelectors.join(", ")).first().isVisible().catch(() => false);
        if (joinNowVisible || (cancelVisible && (nameInputVisible || cameraControlVisible || computerAudioVisible))) {
            (0, _host_1.log)("✅ Teams pre-join controls are ready");
            return true;
        }
        const continueVisible = await page.locator(selectors_1.teamsContinueButtonSelectors[0]).first().isVisible().catch(() => false);
        if (continueVisible && continueClickAttempts < 2) {
            continueClickAttempts += 1;
            (0, _host_1.log)(`ℹ️ Continue button still visible, clicking again (attempt ${continueClickAttempts})...`);
            try {
                await page.locator(selectors_1.teamsContinueButtonSelectors[0]).first().click();
            }
            catch { }
            await page.waitForTimeout(500);
            continue;
        }
        const permissionGateVisible = await page
            .locator('text=/Select Allow to let Microsoft Teams use your mic and camera/i')
            .first()
            .isVisible()
            .catch(() => false);
        if (permissionGateVisible && !mediaWarmupAttempted) {
            mediaWarmupAttempted = true;
            (0, _host_1.log)("ℹ️ Teams permission gate detected on light-meetings page; running media warm-up...");
            await warmUpTeamsMediaDevices(page);
        }
        await page.waitForTimeout(300);
    }
    const finalUrl = page.url();
    const offMeeting = (0, auth_redirect_1.classifyNonMeetingUrl)(finalUrl, requestedHost);
    if (offMeeting)
        throw offMeeting;
    (0, _host_1.log)(`⚠️ Timed out waiting for Teams pre-join readiness after ${timeoutMs}ms (url=${(0, auth_redirect_1.redactUrl)(finalUrl)})`);
    return false;
}
async function joinMicrosoftTeams(page, meetingUrl, botName, botConfig) {
    // Step 1: Navigate to Teams meeting.
    // Logged REDACTED (origin + path): a Teams short link carries the meeting passcode in its
    // `?p=` query, and bot logs are read by humans and shipped off-box. Same rule the redirect
    // errors already follow — the query is dropped whole rather than filtered key by key.
    (0, _host_1.log)(`Step 1: Navigating to Teams meeting: ${(0, auth_redirect_1.redactUrl)(meetingUrl)}`);
    await page.goto(meetingUrl, { waitUntil: 'domcontentloaded', timeout: 60000 });
    await page.waitForTimeout(500);
    // Fix 2: Propagate JOINING callback failure — bot must NOT proceed if server rejected
    await (0, _host_1.callJoiningCallback)(botConfig);
    (0, _host_1.log)("Joining callback sent successfully");
    // Step 1b: the navigation landed somewhere. If that somewhere is the Microsoft sign-in host,
    // stop here — every step below hunts for pre-join controls that a sign-in page does not have,
    // and each one of them "succeeds" quietly by continuing.
    if ((0, auth_redirect_1.isMicrosoftLoginUrl)(page.url()))
        throw (0, auth_redirect_1.authRedirectError)(page.url());
    const requestedHost = (0, auth_redirect_1.meetingOriginHost)(meetingUrl);
    (0, _host_1.log)("Step 2: Looking for 'Continue on this browser' button...");
    try {
        const continueButton = page.locator(selectors_1.teamsContinueButtonSelectors[0]).first();
        await continueButton.waitFor({ timeout: 10000 });
        await continueButton.click();
        (0, _host_1.log)("✅ Clicked 'Continue on this browser' button");
        // Brief wait before pre-join readiness loop takes over
        await page.waitForTimeout(500);
    }
    catch (error) {
        (0, _host_1.log)("ℹ️ Continue button not found, continuing...");
    }
    (0, _host_1.log)("Step 2.5: Waiting for Teams pre-join controls...");
    await waitForTeamsPreJoinReadiness(page, 45000, requestedHost);
    // NOTE: Steps 3-5 configure the pre-join screen BEFORE clicking "Join now".
    // The pre-join screen shows camera toggle, name input, and audio settings.
    // We must configure all of these before clicking "Join now" in Step 6.
    (0, _host_1.log)("Step 3: Camera handling...");
    // Candidate: Teams camera off, bounded and never fatal. Ambiguity falls through to the camera-on join.
    const cameraOffBtn = page.locator('button[aria-label*="Turn off camera" i], button[aria-label*="Turn camera off" i], button[aria-label*="Turn off video" i], button[aria-label*="Turn video off" i], [role="switch"][aria-label*="camera" i][aria-checked="true"], [data-tid*="camera-toggle"][aria-checked="true"]').first();
    const cameraOffState = page.locator('[role="switch"][aria-label*="camera" i][aria-checked="false"], [data-tid*="camera-toggle"][aria-checked="false"]').first();
    const cameraOnBtn = page.locator('button[aria-label*="Turn on camera" i], button[aria-label*="Turn camera on" i], button[aria-label*="Turn on video" i], button[aria-label*="Turn video on" i]').first();
    const within = (promise, ms) => Promise.race([promise, new Promise(resolve => setTimeout(() => resolve('__timeout'), ms))]);
    let cameraOutcome = 'unknown';
    try {
        if (await within(cameraOffBtn.isVisible().catch(() => false), 1200) === true) {
            await within(cameraOffBtn.click({ timeout: 2000 }), 2500);
            const verified = await within((async () => {
                if (await cameraOnBtn.isVisible().catch(() => false)) return true;
                return await cameraOffState.isVisible().catch(() => false) === true;
            })(), 2000);
            if (verified === true) cameraOutcome = 'off';
        } else if (await within(cameraOffState.isVisible().catch(() => false), 1200) === true) {
            cameraOutcome = 'already-off';
        } else if (await within(cameraOnBtn.isVisible().catch(() => false), 1200) === true) {
            cameraOutcome = 'already-off';
        }
    } catch (error) {
        cameraOutcome = 'unknown';
    }
    if (cameraOutcome === 'off') {
        (0, _host_1.log)("candidate: Teams camera off confirmed");
    } else if (cameraOutcome === 'already-off') {
        (0, _host_1.log)("candidate: Teams camera already off");
    } else {
        (0, _host_1.log)("candidate: camera unknown → joining with camera on");
        const seen = await within(page.locator('button[aria-label*="camera" i], [role="switch"][aria-label*="camera" i], [data-tid*="camera-toggle"]').count().catch(() => -1), 1000);
        (0, _host_1.log)(`candidate: camera controls seen=${seen}`);
        try {
            await within(cameraOnBtn.waitFor({ timeout: 3000 }), 3500);
            await within(cameraOnBtn.click({ timeout: 2000 }), 2500);
            (0, _host_1.log)("candidate: camera-on fallback applied");
        } catch (error) {
            (0, _host_1.log)("candidate: camera controls unavailable, continuing with defaults");
        }
    }
    (0, _host_1.log)("Step 4: Trying to set display name...");
    try {
        const nameInput = page.locator(selectors_1.teamsNameInputSelectors.join(', ')).first();
        await nameInput.waitFor({ timeout: 5000 });
        await nameInput.fill(botName);
        (0, _host_1.log)(`✅ Display name set to "${botName}"`);
    }
    catch (error) {
        (0, _host_1.log)("ℹ️ Display name input not found, continuing...");
    }
    (0, _host_1.log)("Step 5: Ensuring Computer audio is selected...");
    try {
        const computerAudioRadio = page.locator(selectors_1.teamsComputerAudioRadioSelectors.join(', ')).first();
        const dontUseAudioRadio = page.locator(selectors_1.teamsDontUseAudioRadioSelectors.join(', ')).first();
        const computerAudioVisible = await computerAudioRadio.isVisible().catch(() => false);
        if (computerAudioVisible) {
            const dontUseAudioChecked = (await dontUseAudioRadio.isVisible().catch(() => false)) &&
                (await dontUseAudioRadio.getAttribute('aria-checked')) === 'true';
            if (dontUseAudioChecked) {
                (0, _host_1.log)("⚠️ 'Don't use audio' detected. Switching to Computer audio...");
                await computerAudioRadio.click({ timeout: 5000 });
                await page.waitForTimeout(200);
            }
            else {
                await computerAudioRadio.click({ timeout: 5000 });
                await page.waitForTimeout(200);
            }
            (0, _host_1.log)("✅ Computer audio selected.");
        }
        else {
            (0, _host_1.log)("ℹ️ Audio radios not visible. Attempting to force-enable speaker...");
        }
        const speakerOnButton = page.locator(selectors_1.teamsSpeakerEnableSelectors.join(', ')).first();
        const speakerOffButton = page.locator(selectors_1.teamsSpeakerDisableSelectors.join(', ')).first();
        const speakerOnVisible = await speakerOnButton.isVisible().catch(() => false);
        const speakerOffVisible = await speakerOffButton.isVisible().catch(() => false);
        if (speakerOnVisible) {
            await speakerOnButton.click({ timeout: 5000 });
            await page.waitForTimeout(100);
            (0, _host_1.log)("✅ Speaker enabled via toggle.");
        }
        else if (speakerOffVisible) {
            (0, _host_1.log)("ℹ️ Speaker already enabled.");
        }
        else {
            (0, _host_1.log)("ℹ️ Speaker controls not visible; continuing with defaults.");
        }
        await page.evaluate(() => {
            const audioEls = Array.from(document.querySelectorAll('audio'));
            audioEls.forEach((el) => {
                try {
                    el.muted = false;
                    el.autoplay = true;
                    el.dataset.vexaTouched = 'true';
                    if (typeof el.play === 'function') {
                        el.play().catch(() => { });
                    }
                }
                catch { }
            });
        });
    }
    catch (error) {
        (0, _host_1.log)(`ℹ️ Could not enforce Computer audio: ${error.message}. Continuing...`);
    }
    (0, _host_1.log)("Step 6: Clicking 'Join now' to enter the meeting...");
    try {
        // Use the more specific "Join now" selector first to avoid ambiguity
        const joinNowButton = page.locator('button:has-text("Join now")').first();
        const joinNowVisible = await joinNowButton.isVisible().catch(() => false);
        if (joinNowVisible) {
            await joinNowButton.click();
            (0, _host_1.log)("✅ Clicked 'Join now' button");
        }
        else {
            // Fall back to generic join selectors
            const fallbackJoinButton = page.locator(selectors_1.teamsJoinButtonSelectors.join(', ')).first();
            await fallbackJoinButton.waitFor({ timeout: 10000 });
            await fallbackJoinButton.click();
            (0, _host_1.log)("✅ Clicked join button (fallback selector)");
        }
        // Brief wait for Teams to start processing the join request
        await page.waitForTimeout(1000);
    }
    catch (error) {
        (0, _host_1.log)("⚠️ Join button not found — bot may not be able to enter the meeting");
    }
    // Step 6c: Handle the post-"Join now" AV-confirmation modal (Vexa-ai/vexa#467).
    //
    // Teams' anonymous "light meeting" flow pops "Are you sure you don't want
    // audio or video?" AFTER the Join-now click (camera + mic are off). It blocks
    // the join until dismissed, and leaves the pre-join "Join now" button in the
    // DOM — which admission.ts then mistakes for a lobby and loops on forever.
    // Poll briefly: dismiss the modal, re-click "Join now", and stop once we've
    // reached the lobby or been admitted. See modals.ts for the full rationale.
    (0, _host_1.log)("Step 6c: Handling post-join AV-confirmation modal (if shown)...");
    for (let attempt = 0; attempt < 6; attempt++) {
        const dismissed = await (0, modals_1.dismissTeamsAvConfirmModal)(page);
        if (dismissed) {
            const joinAgain = page.locator('button:has-text("Join now")').first();
            if (await joinAgain.isVisible().catch(() => false)) {
                await joinAgain.click().catch(() => { });
                (0, _host_1.log)("✅ Re-clicked 'Join now' after dismissing AV-confirmation modal");
            }
        }
        // Stop as soon as we've left pre-join: lobby reached or already admitted.
        const inLobby = await page
            .locator('text=/Someone will let you in shortly|Waiting for someone to let you in|Waiting to be admitted/i')
            .first()
            .isVisible()
            .catch(() => false);
        const admitted = await page
            .locator('button[id="hangup-button"], button[aria-label="Leave"], button[data-tid="hangup-main-btn"]')
            .first()
            .isVisible()
            .catch(() => false);
        const modalStillThere = await (0, modals_1.isTeamsAvConfirmModalVisible)(page);
        if (inLobby || admitted || (!dismissed && !modalStillThere)) {
            if (inLobby)
                (0, _host_1.log)("✅ Reached Teams lobby after Join now");
            if (admitted)
                (0, _host_1.log)("✅ Admitted to Teams meeting after Join now");
            break;
        }
        await page.waitForTimeout(1000);
    }
    // Mute mic for all bots after join. TTS bots unmute only when speaking
    // (handleSpeakCommand unmutes → speaks → re-mutes).
    (0, _host_1.log)("Step 6b: Muting mic...");
    try {
        await page.keyboard.press("Control+Shift+M");
        await page.waitForTimeout(200);
        (0, _host_1.log)("✅ Mic muted via Ctrl+Shift+M");
    }
    catch (error) {
        (0, _host_1.log)("ℹ️ Could not mute mic via keyboard shortcut");
    }
    (0, _host_1.log)("Step 7: Checking current state...");
}
