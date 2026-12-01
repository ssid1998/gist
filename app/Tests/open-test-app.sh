#!/bin/bash
# Opens the test app against the pretend services (start `Tests/run.sh mock` first).
# Tests/open-test-app.sh [light|dark]
cd "$(dirname "$0")/.."
S="$PWD/build/pretend"; M=http://127.0.0.1:18056
mkdir -p build/icons; echo yes >"$S/answer"
printf '%s' '{"version":1,"words":[{"canonical":"Zielinski","category":"person"},{"canonical":"Qdrant","category":"term"}]}' >"$S/enviouswispr-words.json"
pkill -f 'gist Test.app/Contents/MacOS' && perl -e 'select(undef,undef,undef,1)'
# REAL_DIALOGS=1 shows the real confirmation dialogs instead of answering them from $S/answer
dialogs=(--env VEXA_MENU_DIALOGS=$S); [ -n "${REAL_DIALOGS:-}" ] && dialogs=()
open -g -n "build/test/gist Test.app" --env VEXA_MENU_QUIET=1 "${dialogs[@]+"${dialogs[@]}"}" --env VEXA_MENU_HOME=$S --env VEXA_MENU_API=$M \
  --env VEXA_MENU_STT=$M/small --env VEXA_MENU_TURBO=$M/turbo --env VEXA_MENU_VAANI=$M/vaani --env VEXA_MENU_APEX=$M/apex --env VEXA_MENU_WEB=http://127.0.0.1:1 \
  --env VEXA_MENU_DOCKER=$S/docker --env VEXA_MENU_OPENBOT=$S/openbot --env VEXA_MENU_AGENT=agent-pretend-notes --env VEXA_MENU_AGENT_NAME="Vexa Notes" \
  --env VEXA_MENU_APPEARANCE=${1:-light} --env VEXA_MENU_ICONS="$PWD/build/icons"
perl -e 'select(undef,undef,undef,3)'
pgrep -f 'gist Test.app/Contents/MacOS'
