#!/bin/bash
# Logic tests:  Tests/run.sh
# Pretend gist for clicking through the test app:  Tests/run.sh mock   (stays running)
set -euo pipefail
cd "$(dirname "$0")/.."
PORT=18056
SANDBOX="$PWD/build/pretend"
rm -rf "$SANDBOX"; mkdir -p "$SANDBOX/keys"
echo read-key-test >"$SANDBOX/keys/read.key"; echo control-key-test >"$SANDBOX/keys/control.key"; chmod 600 "$SANDBOX"/keys/*.key
echo turbo >"$SANDBOX/engine"
cat >"$SANDBOX/gist.sh" <<'EOF'
#!/bin/bash
here="$(dirname "$0")"
echo "pretend script: $*"; echo "$*" >>"$here/script-calls"
case "$1" in
  fail) echo "ERROR: pretend failure" >&2; exit 1 ;;
  start) sleep "$(cat "$here/switch-seconds" 2>/dev/null || echo 2)"; if [ -e "$here/fail-start" ]; then echo "ERROR: pretend start failure" >&2; exit 1; fi; echo up >"$here/mode"; rm -f "$here/docker-off" "$here/containers"
    if [ -e "$here/fallback-engine" ]; then touch "$here/fallback"; echo "  WARNING: using the Whisper small fallback instead of $(cat "$here/engine")"; fi ;;
  stop) sleep 2; echo down >"$here/mode"; if [ "${2:-}" = --quit-docker ]; then touch "$here/docker-off"; fi ;;
  engine) sleep "$(cat "$here/switch-seconds" 2>/dev/null || echo 2)"; if [ -e "$here/fail-engine" ]; then echo "ERROR: pretend engine failure" >&2; exit 1; fi
    echo "$2" >"$here/engine"; rm -f "$here/fallback"; if [ "$2" = small ]; then touch "$here/fallback"; fi
    if [ -e "$here/fallback-engine" ] && [ "$(cat "$here/mode" 2>/dev/null || echo up)" = up ]; then touch "$here/fallback"; echo "  WARNING: using the Whisper small fallback instead of $2"; fi ;;
esac
EOF
cat >"$SANDBOX/docker" <<EOF
#!/bin/bash
[ -e "$SANDBOX/docker-off" ] && exit 1
cat "$SANDBOX/containers" 2>/dev/null || true
EOF
chmod 700 "$SANDBOX/gist.sh" "$SANDBOX/docker"
mkdir -m 700 "$SANDBOX/openbot" "$SANDBOX/openbot-answers"
printf 'http://127.0.0.1:%s' "$PORT" >"$SANDBOX/openbot/url"; echo openbot-token-test >"$SANDBOX/openbot/token"; chmod 600 "$SANDBOX"/openbot/*
: >"$SANDBOX/requests.log"
if [ "${1:-}" = mock ]; then export MOCK_FIXTURES="${MOCK_FIXTURES:-$PWD/Tests/fixtures}"; echo vaani >"$SANDBOX/engine"; fi
/usr/bin/python3 -E -s Tests/mock_gist.py $PORT "$SANDBOX/requests.log" "$SANDBOX" &
MOCK=$!
trap 'kill $MOCK 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/health" && break; sleep 0.1; done

if [ "${1:-}" = mock ]; then
  echo "open -n 'build/test/gist Test.app' --env GIST_MENU_HOME=$SANDBOX --env GIST_MENU_API=http://127.0.0.1:$PORT --env GIST_MENU_STT=http://127.0.0.1:$PORT/small --env GIST_MENU_TURBO=http://127.0.0.1:$PORT/turbo --env GIST_MENU_VAANI=http://127.0.0.1:$PORT/vaani --env GIST_MENU_APEX=http://127.0.0.1:$PORT/apex --env GIST_MENU_WEB=http://127.0.0.1:1 --env GIST_MENU_DOCKER=$SANDBOX/docker --env GIST_MENU_OPENBOT=$SANDBOX/openbot --env GIST_MENU_AGENT=agent-pretend-notes"
  /usr/bin/python3 -E -s Tests/pretend_agent.py "$SANDBOX" &
  AGENT=$!
  trap 'kill $MOCK $AGENT 2>/dev/null || true' EXIT
  wait $MOCK
else
  xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library Sources/Core.swift Sources/Library.swift Sources/Dictionary.swift Sources/NotesAgent.swift Sources/Store.swift Sources/Join.swift Tests/core_tests.swift Tests/library_tests.swift Tests/agent_tests.swift Tests/join_tests.swift -lsqlite3 -o build/core_tests
  T_HOME="$SANDBOX" T_LOG="$SANDBOX/requests.log" T_PORT=$PORT build/core_tests
fi
