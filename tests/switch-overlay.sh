#!/bin/bash
# Overlay switch for private Teams tests. Does NOT join a meeting.
# Usage:
#   ./switch-overlay.sh status
#   CONFIRM=1 ./switch-overlay.sh sdp        # audio-only + SDP extmap alignment
#   CONFIRM=1 ./switch-overlay.sh audio      # audio-only: no camera device, no logo
#   CONFIRM=1 ./switch-overlay.sh candidate  # camera-off candidate (logo stays as a tile)
#   CONFIRM=1 ./switch-overlay.sh stock      # no overlay: the image's own bot files
#   CONFIRM=1 ./switch-overlay.sh current    # roll back to the installed gist overlay
#
# Refuses while any bot is active. The database and storage containers are kept;
# only the gist-lite container (and its read-only file mounts) changes.
set -euo pipefail
HOME_DIR="${HOME_DIR:-/Users/sid/gist-local}"
API="http://127.0.0.1:8056"
READ_KEY="$(cat "$HOME_DIR/keys/read.key")"
CURRENT_DIR="$HOME_DIR/kip-bot"
CANDIDATE_DIR="$HOME_DIR/kip-bot-candidate"
AUDIO_DIR="$HOME_DIR/kip-bot-audio"
SDP_DIR="$HOME_DIR/kip-bot-sdp"
STOCK_DIR="$HOME_DIR/kip-bot-stock"

die() { echo "REFUSED: $*" >&2; exit 2; }

active_bots() {
  curl -sf -H "X-API-Key: $READ_KEY" "$API/meetings?limit=100" | python3 -I -c '
import json, sys
active = {"requested", "joining", "awaiting_admission", "active", "needs_human_help", "stopping"}
print(sum(m.get("status") in active for m in json.load(sys.stdin)["meetings"]))'
}

mounts() {
  docker inspect gist-lite --format '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' 2>/dev/null | sort
}

verify_files() { # dir: the variant is complete for this image (not yet mounted)
  local dir="$1" missing=0
  [ "$(cat "$dir/files/image" 2>/dev/null)" = "vexaai/vexa-lite:v0.12.28" ] || die "$dir was made for another image"
  for f in $(cd "$dir/files" && find modules services -name '*.js' | sort); do
    [ -f "$dir/files/$f" ] || { echo "missing file: $f"; missing=1; }
  done
  [ "$missing" = 0 ] || die "overlay files are incomplete"
}

verify_mounted() { # dir
  local dir="$1" missing=0
  for f in $(cd "$dir/files" && find modules services -name '*.js' | sort); do
    grep -qx "/app/core/meetings/$f" < <(mounts) || { echo "missing mount: $f"; missing=1; }
  done
  if [ -f "$dir/files/camera.js" ]; then
    grep -qx '/kip/camera.js' < <(mounts) || { echo 'missing mount: camera.js'; missing=1; }
  else
    grep -qx '/kip/camera.js' < <(mounts) && { echo 'unexpected mount: camera.js'; missing=1; }
  fi
  [ "$missing" = 0 ] || die "overlay is not mounted as expected"
}

variant_now() {
  if ! grep -Eq '^/(kip/camera\.js|app/core/meetings/(modules|services)/)' < <(mounts); then echo STOCK
  elif grep -q '/app/core/meetings/services/bot/dist/sdp-extmap.candidate.js' < <(mounts); then echo SDP
  elif grep -q '/app/core/meetings/modules/remote-browser/dist/args.js' < <(mounts); then echo AUDIO
  elif grep -q 'connection-monitor.candidate.js' < <(mounts); then echo CANDIDATE
  else echo current/installed; fi
}

case "${1:-status}" in
  status)
    echo "active bots: $(active_bots)"
    echo "mounted overlay files:"; mounts
    echo "overlay: $(variant_now)"
    ;;
  stock)
    [ "${CONFIRM:-}" = 1 ] || die "set CONFIRM=1 to recreate the app with the stock files"
    [ "$(active_bots)" = 0 ] || die "a bot is in a meeting"
    [ -d "$STOCK_DIR" ] || die "missing $STOCK_DIR"
    GIST_BOT_DIR="$STOCK_DIR" "$HOME_DIR/gist.sh" recreate
    if grep -Eq '^/(kip/camera\.js|app/core/meetings/(modules|services)/)' < <(mounts); then
      die "an overlay is still mounted"
    fi
    echo "stock image files active (no bot overlay)"
    ;;
  candidate | audio | sdp)
    [ "${CONFIRM:-}" = 1 ] || die "set CONFIRM=1 to recreate the app with the $1 files"
    [ "$(active_bots)" = 0 ] || die "a bot is in a meeting"
    case "$1" in
      audio) DIR="$AUDIO_DIR" ;;
      sdp) DIR="$SDP_DIR" ;;
      *) DIR="$CANDIDATE_DIR" ;;
    esac
    verify_files "$DIR"
    GIST_BOT_DIR="$DIR" "$HOME_DIR/gist.sh" recreate
    verify_mounted "$DIR"
    echo "$1 overlay active (not a verified fix)"
    ;;
  current)
    [ "${CONFIRM:-}" = 1 ] || die "set CONFIRM=1 to recreate the app with the installed files"
    [ "$(active_bots)" = 0 ] || die "a bot is in a meeting"
    "$HOME_DIR/gist.sh" recreate
    grep -Eq '/app/core/meetings/(modules/remote-browser/dist/args.js|services/bot/dist/connection-monitor.candidate.js|services/bot/dist/sdp-extmap.candidate.js)' < <(mounts) && die "a test overlay is still mounted"
    echo "installed overlay restored"
    ;;
  *)
    die "unknown mode: $1"
    ;;
esac
