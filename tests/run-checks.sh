#!/bin/bash
# Re-runs every offline check for the staged Teams variants. No meeting, no network.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
IMAGE="vexaai/vexa-lite:v0.12.28"
AUDIO="$HERE/../../kip-bot-audio"
SDP="$HERE/../../kip-bot-sdp"

echo "── Node: monitor state machine"
docker run --rm --network none --entrypoint node -v "$HERE/integration:/test" "$IMAGE" \
  /test/connection-monitor.test.js | tail -1

echo "── Chromium: real gist audio hook + monitor"
docker run --rm --network none --entrypoint node -v "$HERE/integration:/test" "$IMAGE" \
  /test/connection-browser-test.js | tail -1

echo "── Chromium: staged Teams join camera block (with SDP shim loaded)"
docker run --rm --network none --entrypoint node -v "$HERE/integration:/test" \
  -v "$SDP/files/services/bot/dist/sdp-extmap.candidate.js:/test/sdp-extmap.candidate.js:ro" \
  "$IMAGE" /test/camera-integration-test.js | tail -1

echo "── Chromium: audio-only launch exposes no video device"
docker run --rm --network none --entrypoint node \
  -v "$HERE/integration:/test" -v "$AUDIO:/test/audio:ro" \
  -v "$HERE/../../kip-bot/files/camera.js:/kip/camera.js:ro" \
  "$IMAGE" /test/audio-device-test.js | tail -1

echo "── Chromium: SDP extmap shim"
docker run --rm --network none --entrypoint node \
  -v "$HERE/integration:/test" \
  -v "$SDP/files/services/bot/dist/sdp-extmap.candidate.js:/test/sdp-extmap.candidate.js:ro" \
  -v "$SDP/files/services/bot/dist/connection-monitor.candidate.js:/test/connection-monitor.candidate.js:ro" \
  "$IMAGE" /test/sdp-shim-test.js | tail -1

echo "── SDP overlay: shim injected before page scripts"
docker run --rm --network none --entrypoint sh -v "$SDP:/cand:ro" "$IMAGE" \
  -c 'grep -q "sdp-extmap.candidate.js" /cand/files/services/bot/dist/capture-bridge.js &&
      test ! -e /cand/files/camera.js &&
      ! grep -q "use-file-for-fake-video-capture" /cand/files/modules/join/dist/browser-args.js &&
      ! grep -q "use-file-for-fake-video-capture" /cand/files/modules/remote-browser/dist/args.js &&
      echo PASS sdp overlay wiring' | tail -1

echo "── Join script: audio and candidate are identical"
cmp -s "$AUDIO/files/modules/join/dist/msteams/join.js" "$HERE/../../kip-bot-candidate/files/modules/join/dist/msteams/join.js" || { echo "join.js differs"; exit 1; }
echo PASS identical repaired camera step

echo "── Syntax: camera candidate files"
docker run --rm --network none --entrypoint sh -v "$HERE/../../kip-bot-candidate:/cand:ro" "$IMAGE" \
  -c 'node --experimental-default-type=module --check /cand/files/services/bot/dist/capture-bridge.js &&
      node --check /cand/files/modules/join/dist/msteams/join.js &&
      node --check /cand/files/services/bot/dist/connection-monitor.candidate.js &&
      echo PASS candidate syntax' | tail -1

echo "── Syntax: audio-only and SDP overlays"
docker run --rm --network none --entrypoint sh -v "$AUDIO:/cand:ro" "$IMAGE" \
  -c 'for f in $(find /cand/files -name "*.js"); do node --check "$f" || exit 1; done; echo PASS audio syntax' | tail -1
docker run --rm --network none --entrypoint sh -v "$SDP:/cand:ro" "$IMAGE" \
  -c 'for f in $(find /cand/files -name "*.js"); do node --check "$f" || exit 1; done; echo PASS sdp syntax' | tail -1
