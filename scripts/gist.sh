#!/bin/bash
# Local-only gist control script (runs the upstream Vexa Lite image). Run `./gist.sh help`.
set -euo pipefail
umask 077

HOME_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$HOME_DIR/vexa"
KEYS="$HOME_DIR/keys"
export PATH="/Applications/Docker.app/Contents/Resources/bin:$PATH"

MODEL="Systran/faster-whisper-small"
STT_IMAGE="fedirz/faster-whisper-server:latest-cpu@sha256:760e5e43d427dc6cfbbc4731934b908b7de9c7e6d5309c6a1f0c8c923a5b6030"
CACHE_VOLUME="gist-lite-hfcache"
API="http://127.0.0.1:8056"
STT="http://127.0.0.1:8083"
LOCAL_EMAIL="local-test@vexa.local"

# Speech servers on the Mac (Apple GPU), using models already on disk. Only one runs at a time.
#   vaani  Vaani 2.1 Flash (default), an experimental Hindi fine-tune of Whisper large-v3-turbo
#   turbo  Whisper large-v3-turbo
#   apex   Whisper-Hindi2Hinglish-Apex, an experimental Hindi/Hinglish model
ENGINE_FILE="$HOME_DIR/engine"   # preferred engine: vaani (also when unset) | turbo | apex | small
TURBO_DIR="$HOME_DIR/stt"        # adapter, environment and token shared by every Mac engine
DICTIONARY="$HOME_DIR/dictionary.json"  # gist's custom words; the adapter re-reads it when it changes
TURBO_MODEL="${GIST_TURBO_MODEL:-$HOME/.cache/huggingface/hub/models--mlx-community--whisper-large-v3-turbo/snapshots/a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb}"
VAANI_MODEL="${GIST_VAANI_MODEL:-$HOME_DIR/stt-models/vaani-2.1-flash-mlx}"
APEX_MODEL="${GIST_APEX_MODEL:-$HOME_DIR/stt-models/whisper-hindi2hinglish-apex-mlx}"
MAC_ENGINES="turbo vaani apex"

# sets MAC_* for one Mac engine
mac_engine() { # turbo | vaani | apex
  case "$1" in
    turbo) MAC_MODEL="$TURBO_MODEL"; MAC_PORT=8084; MAC_LABEL="local.gist.stt-turbo"; MAC_ID="whisper-large-v3-turbo"; MAC_TITLE="Whisper large-v3-turbo"; MAC_LOG="$TURBO_DIR/adapter.log" ;;
    vaani) MAC_MODEL="$VAANI_MODEL"; MAC_PORT=8087; MAC_LABEL="local.gist.stt-vaani"; MAC_ID="vaani-2.1-flash"; MAC_TITLE="Vaani 2.1 Flash"; MAC_LOG="$TURBO_DIR/vaani.log" ;;
    apex) MAC_MODEL="$APEX_MODEL"; MAC_PORT=8097; MAC_LABEL="local.gist.stt-apex"; MAC_ID="whisper-hindi2hinglish-apex"; MAC_TITLE="Apex (Hindi & Hinglish)"; MAC_LOG="$TURBO_DIR/apex.log" ;;
    *) die "unknown Mac engine: $1" ;;
  esac
  MAC_URL="http://host.docker.internal:$MAC_PORT"
  MAC_PLIST="$TURBO_DIR/$MAC_LABEL.plist"
}

die() { echo "ERROR: $*" >&2; exit 1; }

ensure_docker() {
  docker info >/dev/null 2>&1 && return 0
  echo "Starting Docker Desktop..."
  open -g -a Docker
  for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && return 0; sleep 3; done
  die "Docker did not start within 3 minutes"
}

wait_url() { # url label
  for _ in $(seq 1 90); do curl -sf -o /dev/null --max-time 5 "$1" && return 0; sleep 2; done
  die "$2 did not become healthy ($1)"
}

model_cached() {
  docker run --rm --network none -v "$CACHE_VOLUME:/c:ro" postgres:17-alpine \
    sh -c 'ls /c/hub/models--Systran--faster-whisper-small/snapshots/*/model.bin' >/dev/null 2>&1
}

preferred_engine() { local e; e=$(cat "$ENGINE_FILE" 2>/dev/null || true); case "$e" in turbo | vaani | apex) echo "$e" ;; "") echo vaani ;; *) echo small ;; esac; }

# which engine the existing app container was built for: turbo | vaani | apex | small | none
container_engine() {
  local env engine
  env=$(docker inspect gist-lite --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null) || { echo none; return; }
  for engine in $MAC_ENGINES; do
    mac_engine "$engine"
    if printf '%s\n' "$env" | grep -qx "TRANSCRIPTION_SERVICE_URL=$MAC_URL"; then echo "$engine"; return; fi
  done
  echo small
}

app_running() { [ "$(docker inspect gist-lite --format '{{.State.Running}}' 2>/dev/null)" = true ]; }

mac_healthy() { # engine
  mac_engine "$1"
  curl -sf --max-time 3 "http://127.0.0.1:$MAC_PORT/health" 2>/dev/null | grep -q "\"$MAC_ID\""
}

mac_stop_one() { # engine
  mac_engine "$1"
  launchctl bootout "gui/$(id -u)/$MAC_LABEL" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do launchctl print "gui/$(id -u)/$MAC_LABEL" >/dev/null 2>&1 || return 0; sleep 0.5; done
}

mac_stop() { for engine in $MAC_ENGINES; do mac_stop_one "$engine"; done; }

# Stops every Mac engine except the one about to run, so two models never hold the GPU at once.
mac_stop_others() { local keep="$1" engine; for engine in $MAC_ENGINES; do [ "$engine" = "$keep" ] || mac_stop_one "$engine"; done; }

# Runs under launchd only while gist needs it. The plist is kept here, NOT in ~/Library/LaunchAgents,
# so nothing starts at login. The sandbox profile blocks every outgoing network connection.
mac_start() { # engine
  local engine="$1"
  mac_healthy "$engine" && launchctl print "gui/$(id -u)/$MAC_LABEL" >/dev/null 2>&1 && { mac_stop_others "$engine"; mac_engine "$engine"; return 0; }
  mac_engine "$engine"
  [ -x "$TURBO_DIR/.venv/bin/python" ] || { echo "  $engine: Python environment is missing"; return 1; }
  [ -f "$MAC_MODEL/config.json" ] && [ -e "$MAC_MODEL/weights.safetensors" ] || { echo "  $engine: model files not found"; return 1; }
  mac_stop
  mac_engine "$engine"
  if lsof -nP -iTCP:"$MAC_PORT" -sTCP:LISTEN >/dev/null 2>&1; then echo "  $engine: port $MAC_PORT is used by another program"; return 1; fi
  [ -s "$TURBO_DIR/token" ] || python3 -I -c 'import secrets; print(secrets.token_hex(32))' >"$TURBO_DIR/token"
  chmod 600 "$TURBO_DIR/token"
  python3 -I - "$MAC_PLIST" "$MAC_LABEL" "$TURBO_DIR" "$MAC_MODEL" "$MAC_PORT" "$MAC_ID" "$MAC_LOG" "$DICTIONARY" <<'PY'
import plistlib, sys
path, label, folder, model, port, name, log, dictionary = sys.argv[1:]
plistlib.dump({
    "Label": label,
    "ProgramArguments": ["/usr/bin/sandbox-exec", "-f", folder + "/no-network.sb", folder + "/.venv/bin/python",
                         "-I", "-B", folder + "/turbo_server.py", "--model", model,
                         "--token-file", folder + "/token", "--port", port, "--dictionary", dictionary],
    "EnvironmentVariables": {"HF_HUB_OFFLINE": "1", "STT_MODEL_NAME": name},
    "WorkingDirectory": folder,
    "RunAtLoad": True,
    "KeepAlive": True,
    "ThrottleInterval": 10,
    "ProcessType": "Interactive",
    "StandardOutPath": log,
    "StandardErrorPath": log,
}, open(path, "wb"))
PY
  : >"$MAC_LOG"
  launchctl bootstrap "gui/$(id -u)" "$MAC_PLIST" || { echo "  $engine: could not start the service"; return 1; }
  echo "  loading $MAC_TITLE..."
  for _ in $(seq 1 60); do mac_healthy "$engine" && { echo "  ✓ $MAC_TITLE ready"; return 0; }; sleep 2; done
  echo "  $engine: did not become ready; see $MAC_LOG"
  mac_stop
  return 1
}

# proves the app container can reach the adapter with its own address and token
mac_reachable_from_app() {
  docker exec gist-lite python3 -c '
import math, os, struct, sys, urllib.request
n = 16000
pcm = b"".join(struct.pack("<h", int(6000 * math.sin(i * 0.06))) for i in range(n))
wav = b"RIFF" + struct.pack("<I", 36 + len(pcm)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, n, 2 * n, 2, 16) + b"data" + struct.pack("<I", len(pcm)) + pcm
b = b"gistprobe"
body = b"--" + b + b"\r\nContent-Disposition: form-data; name=\"file\"; filename=\"p.wav\"\r\n\r\n" + wav + b"\r\n--" + b + b"--\r\n"
req = urllib.request.Request(os.environ["TRANSCRIPTION_SERVICE_URL"] + "/v1/audio/transcriptions", data=body, headers={
    "Content-Type": "multipart/form-data; boundary=" + b.decode(),
    "Authorization": "Bearer " + os.environ["TRANSCRIPTION_SERVICE_TOKEN"]})
sys.exit(0 if urllib.request.urlopen(req, timeout=40).status == 200 else 1)
' >/dev/null 2>&1
}

set_env() { # KEY VALUE  (rewrites .env privately; the value never appears in the process list)
  printf '%s' "$2" | python3 -I -c '
import os, sys
path, key = sys.argv[1], sys.argv[2]
value = sys.stdin.read()
lines = [l for l in open(path).read().splitlines() if not l.startswith(key + "=")]
lines.append(key + "=" + value)
tmp = path + ".new"
with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as handle:
    handle.write("\n".join(lines) + "\n")
os.replace(tmp, path)
' "$REPO/.env" "$1"
}

# The image keeps a raw debug copy of meeting audio by default, even with recording off.
# This switches it off (stored in the database), checks that the running app also has
# recording off, and stops the app if either cannot be confirmed.
privacy_on() {
  for _ in $(seq 1 60); do
    docker exec gist-lite curl -sf -o /dev/null http://127.0.0.1:8001/health 2>/dev/null && break
    sleep 2
  done
  docker exec gist-lite sh -c '[ "$RECORDING_ENABLED" = false ]' \
    || { docker stop gist-lite >/dev/null; die "recording is not confirmed off; gist app stopped"; }
  local out
  out=$(docker exec gist-lite sh -c 'curl -sf -X PUT -H "X-Internal-Secret: $INTERNAL_API_SECRET" -H "Content-Type: application/json" -d "{\"capture_signal\":\"false\"}" http://127.0.0.1:8001/internal/settings/diagnostics') \
    || { docker stop gist-lite >/dev/null; die "could not disable the debug audio copy; gist app stopped"; }
  echo "$out" | grep -Eq '"capture_signal": ?"false"' \
    || { docker stop gist-lite >/dev/null; die "debug audio copy is not confirmed off; gist app stopped"; }
  echo "  ✓ recording off, raw debug audio copy off"
  # the gateway answers before the meeting service does; do not report ready too early
  for _ in $(seq 1 60); do
    docker exec gist-lite curl -sf -o /dev/null http://127.0.0.1:8080/health 2>/dev/null && return 0
    sleep 2
  done
  die "the meeting service did not become ready"
}

# The gist logo as the meeting bot's camera picture: a few files made by kip-bot/make.py, mounted read-only
# over the ones in this exact Vexa image. Skipped (bot joins without camera, as upstream) if switched off,
# not made, or made for another version.
BOT_DIR="${GIST_BOT_DIR:-$HOME_DIR/kip-bot}"
UPSTREAM_IMAGE="vexaai/vexa-lite:v0.12.28"
bot_overlay_wanted() {
  [ ! -e "$BOT_DIR/off" ] && [ "$(cat "$BOT_DIR/files/image" 2>/dev/null)" = "$UPSTREAM_IMAGE" ] \
    && grep -qx 'IMAGE_TAG=v0.12.28' "$REPO/.env"
}
bot_overlay_args() {
  bot_overlay_wanted || return 0
  local f
  if [ -f "$BOT_DIR/files/camera.js" ]; then
    printf -- ' -v %s:/kip/camera.js:ro' "$BOT_DIR/files/camera.js"
  fi
  for f in $(cd "$BOT_DIR/files" && find modules services -name '*.js' | sort); do
    printf -- ' -v %s:/app/core/meetings/%s:ro' "$BOT_DIR/files/$f" "$f"
  done
}
# true if the existing app container already matches what is wanted
bot_overlay_current() {
  local mounted=false wanted=false
  docker inspect gist-lite --format '{{range .Mounts}}{{println .Destination}}{{end}}' 2>/dev/null | grep -qx /kip/camera.js && mounted=true
  if bot_overlay_wanted && [ -f "$BOT_DIR/files/camera.js" ]; then wanted=true; fi
  [ "$mounted" = "$wanted" ]
}

run_make() { # ui local_stt
  local extra="-e ENABLE_UI=false -e LOG_LEVEL=info -e GRADIO_ANALYTICS_ENABLED=False -e HF_HUB_DISABLE_TELEMETRY=1 -e WHISPER__COMPUTE_TYPE=int8 -e 'PRELOAD_MODELS=[\"$MODEL\"]'"
  if [ -n "$2" ]; then
    if model_cached; then extra="$extra -e HF_HUB_OFFLINE=1"; echo "  small speech model found locally: offline mode"; else echo "  first run: downloading the small speech model"; fi
    docker rm -f gist-lite-whisper >/dev/null 2>&1 || true
  fi
  # gist-owned Docker names; the upstream Makefile's own defaults are not used
  make --no-print-directory -C "$REPO/deploy/lite" up test "LOCAL_STT=$2" "WHISPER_MODEL=$MODEL" \
    "WHISPER_IMAGE=$STT_IMAGE" "STT_EXTRA_ARGS=$extra" "UI=$1" "APP_EXTRA_ARGS=$(bot_overlay_args)" \
    "NETWORK=gist-lite-net" "PG_CONTAINER=gist-lite-postgres" "APP_CONTAINER=gist-lite" \
    "STORAGE_CONTAINER=gist-lite-storage" "WHISPER_CONTAINER=gist-lite-whisper" \
    "PG_VOLUME=gist-lite-pgdata" "STORAGE_VOLUME=gist-lite-storagedata" "STT_CACHE_VOLUME=gist-lite-hfcache" \
    "MINIO_ACCESS_KEY=gist-access-key" "MINIO_SECRET_KEY=gist-secret-key" "MINIO_BUCKET=gist"
}

create_small() { # ui
  mac_stop
  set_env TRANSCRIPTION_SERVICE_URL ""
  set_env TRANSCRIPTION_SERVICE_TOKEN ""
  run_make "$1" 1
  wait_url "$STT/health" "speech-to-text"
  wait_url "$API/health" "API"
  privacy_on
  echo "  transcription: Whisper small (in Docker)"
}

create() { # $1 = "1" to publish the web page
  [ -f "$REPO/.env" ] || die "missing $REPO/.env"
  grep -qx 'RECORDING_ENABLED=false' "$REPO/.env" || die "RECORDING_ENABLED=false is missing from .env"
  ensure_docker
  local engine
  engine=$(preferred_engine)
  if [ "$engine" != small ]; then
    if mac_start "$engine"; then
      set_env TRANSCRIPTION_SERVICE_URL "$MAC_URL"
      set_env TRANSCRIPTION_SERVICE_TOKEN "$(cat "$TURBO_DIR/token")"
      run_make "${1:-}" ""
      wait_url "$API/health" "API"
      privacy_on
      if mac_reachable_from_app; then
        mac_engine "$engine"
        # the small model stays installed as the fallback, but does not need to run
        docker stop gist-lite-whisper >/dev/null 2>&1 || true
        echo "  transcription: $MAC_TITLE (on this Mac)"
        return 0
      fi
      echo "  $engine: gist cannot reach it"
    fi
    echo "  WARNING: using the Whisper small fallback instead of $engine"
  fi
  create_small "${1:-}"
}

start() {
  ensure_docker
  local engine c
  engine=$(container_engine)
  for c in gist-lite-storage gist-lite-postgres gist-lite; do
    docker inspect "$c" >/dev/null 2>&1 || { create ""; return; }
  done
  if ! app_running; then
    # a plain start never brings the web page back, and applies the preferred engine
    if docker inspect gist-lite --format '{{json .HostConfig.PortBindings}}' | grep -q '"3001/tcp"' \
      || [ "$engine" != "$(preferred_engine)" ] || ! bot_overlay_current; then create ""; return; fi
  fi
  if [ "$engine" = small ]; then docker inspect gist-lite-whisper >/dev/null 2>&1 || { create ""; return; }; fi
  docker start gist-lite-storage gist-lite-postgres >/dev/null
  for _ in $(seq 1 30); do docker exec gist-lite-postgres pg_isready -U postgres -d vexa -q 2>/dev/null && break; sleep 2; done
  if [ "$engine" != small ]; then
    if ! mac_start "$engine"; then
      app_running && die "$engine is not available while gist is running; switch with: ./gist.sh engine small"
      echo "  WARNING: using the Whisper small fallback instead of $engine"
      create_small ""; return
    fi
  else
    mac_stop
    docker start gist-lite-whisper >/dev/null
    wait_url "$STT/health" "speech-to-text"
  fi
  docker start gist-lite >/dev/null
  wait_url "$API/health" "API"
  privacy_on
  echo "gist is running on this Mac only: $API (transcription: $engine)"
}

stop() {
  mac_stop
  docker info >/dev/null 2>&1 || { echo "Docker is not running; gist is stopped."; return 0; }
  local c
  for c in gist-lite gist-lite-whisper gist-lite-postgres gist-lite-storage; do
    if docker inspect "$c" >/dev/null 2>&1; then docker stop -t 30 "$c" >/dev/null && echo "  stopped $c"; fi
  done
  echo "gist stopped. Data is kept."
}

status() {
  echo "Preferred transcription: $(preferred_engine)"
  mac_healthy turbo && echo "Whisper turbo service: healthy" || echo "Whisper turbo service: not running"
  mac_healthy vaani && echo "Vaani service: healthy" || echo "Vaani service: not running"
  mac_healthy apex && echo "Apex service: healthy" || echo "Apex service: not running"
  docker info >/dev/null 2>&1 || { echo "Docker is not running."; return 0; }
  echo "gist app built for: $(container_engine)"
  docker ps -a --filter name=gist-lite --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  curl -sf -o /dev/null --max-time 5 "$API/health" && echo "API: healthy" || echo "API: down"
  curl -sf -o /dev/null --max-time 5 "$STT/health" && echo "Whisper small service: healthy" || echo "Whisper small service: not running"
}

# refuse to rebuild the app while a bot is in a meeting
require_no_active_bot() {
  app_running || return 0
  local count
  count=$(api "$KEYS/read.key" "$API/meetings?limit=100" | python3 -I -c '
import json, sys
active = {"requested", "joining", "awaiting_admission", "active", "needs_human_help", "stopping"}
print(sum(m.get("status") in active for m in json.load(sys.stdin)["meetings"]))') || die "could not check for active bots; try again"
  [ "$count" = 0 ] || die "a bot is in a meeting; remove it first"
}

engine() {
  case "${1:-status}" in
    status) echo "preferred: $(preferred_engine)"; docker info >/dev/null 2>&1 && echo "app built for: $(container_engine)" || true ;;
    turbo | vaani | apex | small)
      if docker info >/dev/null 2>&1; then require_no_active_bot; fi
      echo "$1" >"$ENGINE_FILE"
      if docker info >/dev/null 2>&1 && app_running; then create ""; else mac_stop; echo "Saved. Applies at the next start."; fi ;;
    *) die "usage: ./gist.sh engine vaani|turbo|apex|small|status" ;;
  esac
}

setup_keys() {
  [ -s "$KEYS/read.key" ] && [ -s "$KEYS/control.key" ] && { echo "Keys already exist in $KEYS"; return 0; }
  mkdir -p "$KEYS"; chmod 700 "$KEYS"
  local tmp; tmp=$(mktemp "$KEYS/.new.XXXXXX")
  docker exec -i gist-lite python3 - "$LOCAL_EMAIL" >"$tmp" <<'PY'
import json, os, sys, urllib.request, urllib.error
email, base = sys.argv[1], "http://127.0.0.1:8001"
headers = {"X-Admin-API-Key": os.environ["ADMIN_API_TOKEN"] if os.environ.get("ADMIN_API_TOKEN") else os.environ["ADMIN_TOKEN"],
           "Content-Type": "application/json"}
def call(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())
try:
    user = call("GET", "/admin/users/email/" + email)
except urllib.error.HTTPError as e:
    if e.code != 404:
        raise
    user = call("POST", "/admin/users", {"email": email, "name": "Local user"})
for scopes in ("tx", "bot,tx"):
    tok = call("POST", f"/admin/users/{user['id']}/tokens?scopes={scopes}")
    print(tok.get("token") or tok.get("api_token"))
PY
  [ "$(grep -c . "$tmp")" = 2 ] || { rm -f "$tmp"; die "key creation failed"; }
  sed -n 1p "$tmp" >"$KEYS/read.key"; sed -n 2p "$tmp" >"$KEYS/control.key"; rm -f "$tmp"
  chmod 600 "$KEYS"/*.key
  echo "Created $KEYS/read.key (transcripts) and $KEYS/control.key (send/remove bot)."
}

# curl with a key taken from a file, so the key never appears in the process list
api() { # keyfile curl-args...
  local keyfile="$1"; shift
  [ -s "$keyfile" ] || die "missing key $keyfile (run: ./gist.sh keys)"
  printf 'header = "X-API-Key: %s"\n' "$(cat "$keyfile")" | curl -sS --max-time 60 -K - "$@"
}

join() { # link [auto|en|de|hi]
  local url="${1:-}" language="${2:-}"; [ -n "$url" ] || die "usage: ./gist.sh join '<meeting link>' [auto|en|de|hi]"
  case "$language" in "" | auto | en | de | hi) ;; *) die "language must be auto, en, de or hi" ;; esac
  echo "This sends a visible bot named 'gist' into the meeting. Everyone sees it."
  echo "Tell participants first and get their consent. Audio is transcribed on this Mac; recording is off."
  read -r -p "Type join to continue: " answer
  [ "$answer" = "join" ] || die "cancelled"
  start
  # with Vaani running, "en" is the default: best for mixed Hindi and English
  if [ -z "$language" ]; then [ "$(container_engine)" = vaani ] && language=en || language=auto; fi
  echo "Spoken language: $language"
  python3 -I -c 'import json,sys; body = {"meeting_url": sys.argv[1], "recording_enabled": False, "transcribe_enabled": True, "bot_name": "gist"}
if sys.argv[2] != "auto": body["language"] = sys.argv[2]
print(json.dumps(body))' "$url" "$language" \
    | api "$KEYS/control.key" -H 'Content-Type: application/json' --data-binary @- -w '\nHTTP %{http_code}\n' "$API/bots"
  echo "Admit the bot from the meeting lobby. Remove it with: ./gist.sh leave <platform> <meeting id>"
}

leave() {
  [ $# -eq 2 ] || die "usage: ./gist.sh leave <google_meet|teams|zoom|jitsi> <meeting id>"
  [[ "$1" =~ ^[a-z_]+$ && "$2" =~ ^[A-Za-z0-9._@:-]+$ ]] || die "unexpected characters"
  api "$KEYS/control.key" -X DELETE -w '\nHTTP %{http_code}\n' "$API/bots/$1/$2"
}

# One consistent copy of the meeting database (meetings and transcripts) while it keeps running.
backup() { # [folder]
  local folder="${1:-$HOME_DIR/backups}" container="${GIST_PG_CONTAINER:-gist-lite-postgres}" file
  [ "$(docker inspect "$container" --format '{{.State.Running}}' 2>/dev/null)" = true ] || die "the database is not running (./gist.sh start)"
  [ -d "$folder" ] || mkdir -m 700 -p "$folder"
  file="$folder/gist-db-$(date +%Y%m%d-%H%M%S).dump"
  docker exec "$container" pg_dump -U postgres -d vexa -Fc >"$file.part" || { rm -f "$file.part"; die "backup failed"; }
  docker exec -i "$container" pg_restore --list <"$file.part" >/dev/null || { rm -f "$file.part"; die "backup is not readable"; }
  chmod 600 "$file.part"; mv "$file.part" "$file"
  echo "Saved $file"
  if [ -f "$HOME_DIR/library/library.db" ]; then
    local own="$folder/gist-$(date +%Y%m%d-%H%M%S).db"
    sqlite3 "$HOME_DIR/library/library.db" "VACUUM INTO '$own'" && chmod 600 "$own" && echo "Saved $own (gist meetings and notes)"
  fi
  echo "It holds meeting transcripts, unencrypted. Copy it to an external disk; a cloud folder would upload it."
}

case "${1:-help}" in
  backup) shift; backup "${1:-}" ;;
  start) start ;;
  stop) stop; if [ "${2:-}" = "--quit-docker" ] && docker info >/dev/null 2>&1; then docker desktop stop; fi ;;
  status) status ;;
  privacy) docker info >/dev/null 2>&1 && app_running || die "gist is not running"; privacy_on ;;
  engine) shift; engine "$@" ;;
  recreate) ensure_docker; require_no_active_bot; create ""; echo "Web page: off" ;;
  ui-on) ensure_docker; require_no_active_bot; create 1; echo "Web page: http://localhost:3001 (sign in with $LOCAL_EMAIL). Run ./gist.sh ui-off when done." ;;
  ui-off) ensure_docker; require_no_active_bot; create ""; echo "Web page: off" ;;
  keys) ensure_docker; setup_keys ;;
  join) shift; join "$@" ;;
  leave) shift; leave "$@" ;;
  logs) docker logs --tail "${2:-100}" gist-lite ;;
  *) cat <<EOF
./gist.sh start                 start gist (starts Docker if needed)
./gist.sh stop [--quit-docker]  stop gist and the speech service, keep data; optionally quit Docker
./gist.sh status                engine, containers, ports, health
./gist.sh engine vaani|turbo|apex|small  transcription: vaani (default, experimental), turbo, apex or small (Docker)
./gist.sh privacy               confirm recording and the debug audio copy are off
./gist.sh ui-on | ui-off        show or hide the local web page (rebuilds the app container)
./gist.sh recreate              rebuild containers from the settings, keep data
./gist.sh keys                  create the two local API keys (once)
./gist.sh join '<meeting link>' [auto|en|de|hi]  send the bot (asks first; "en" by default with Vaani)
./gist.sh leave <platform> <id> remove the bot
./gist.sh logs [lines]          recent app logs
./gist.sh backup [folder]       copy of the meeting database (default ~/gist-local/backups)
EOF
  ;;
esac
