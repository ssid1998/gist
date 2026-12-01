# Known issue: Teams media drops about a minute in

## Symptom

The bot joins Teams, appears in the roster, transcribes a line or two, then stops hearing anything. It stays visible in the call while its media session is dead, and the app can keep showing "gist is taking notes" for about half a minute after the audio is gone.

## What the logs show

At pre-join, before admission:

```
setLocalDescription failed: InvalidAccessError: Failed to set local offer sdp:
A BUNDLE group contains a codec collision for header extension id=11.
The id must be the same across all bundled media descriptions
```

Then, in order:

- `main-audio-silent` on every poll: the mirrored remote tracks carry no audio;
- repeated `MA/webrtc2-*/negotiation ... negotiation rejected`;
- `iceConnectionError` with `Reconnect failed ... localFatal, phase MediaCreateAnswer`;
- no recovery; the bot is deaf from then on.

## What has been ruled out

| Hypothesis | Evidence |
|---|---|
| The gist logo camera tile | Reproduced with no camera device at all |
| Bot display name | Unrelated to SDP |
| Container warm-up / audio server | Capture is page WebAudio on mirrored tracks, not PulseAudio |
| A Teams kick | The DELETE came from the app, after ~33 s of stale `active` |
| Older/newer Vexa image | v0.12.28, v0.12.29 and v0.13.4-rc.2 all ship Chromium 141 |

## Current attempt

`bot/variants/sdp` adds a guard around `setLocalDescription` that aligns header-extension ids across bundled m-lines, logs the real SDP once per connection, and retries the untouched original once if the rewrite is rejected. It cannot block a join, and on a clean offer it passes the SDP through byte-identical.

## Known-good baseline

A stock bot (no overlay, camera off) recorded a 7-minute Teams call with both speakers before this started, so the regression window is narrow. `scripts` for switching overlays live in `tests/`.
