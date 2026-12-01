#!/bin/bash
# gist — one-command local install for Apple silicon (macOS 14+).
#
#   ./install.sh              interactive: choose a model and an OpenBot notes agent
#   ./install.sh --dry-run    print the plan and check prerequisites; change nothing
#
# Re-running is safe: secrets and keys are kept, models are reused, an applied upstream
# patch is recognised, and only changed requirements trigger a pip install.
#
# Environment overrides (for an agent installing without prompts):
#   GIST_MODEL=apex4|apex16|turbo|small
#   GIST_AGENT_ID=agent-…           empty string = notes off
#   GIST_AGENT_NAME=gist
#   GIST_HOME=/Users/me/gist-local  (default: ~/gist-local)
set -Eeuo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
HOME_DIR="${GIST_HOME:-$HOME/gist-local}"
UPSTREAM_TAG="v0.12.28"
PATCH="$REPO/patches/deploy-lite.patch"
if [ -n "${GIST_PYTHON:-}" ]; then
  PYTHON="$GIST_PYTHON"
else
  PYTHON=""
  for candidate in python3.12 python3.13 python3.14; do
    if command -v "$candidate" >/dev/null 2>&1; then PYTHON="$candidate"; break; fi
  done
  PYTHON="${PYTHON:-python3.12}"
fi
DRY_RUN=0
MODEL=""
AGENT_ID=""
AGENT_NAME=""

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help)
      sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

HINT=""
STEP_START=0
STEP_NAME=""
on_error() {
  local code=$?
  echo >&2
  echo "FAILED: $BASH_COMMAND" >&2
  [ -n "$HINT" ] && echo "Fix: $HINT" >&2
  echo "Nothing was rolled back. Re-running ./install.sh is safe." >&2
  exit "$code"
}
trap on_error ERR

step() {
  STEP_NAME="$1"; STEP_START=$SECONDS
  printf '\n== %s\n' "$STEP_NAME"
}
step_done() { printf '   done in %ss\n' "$((SECONDS - STEP_START))"; }

say() { printf '   %s\n' "$*"; }

need() { # command, hint
  command -v "$1" >/dev/null 2>&1 || { HINT="$2"; false; }
}

# ----------------------------------------------------------------------------- prompts
existing_agent_id=""
existing_agent_name=""
if [ -f "$HOME_DIR/notes-agent" ]; then
  existing_agent_id=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])) or {}).get("id",""))' "$HOME_DIR/notes-agent" 2>/dev/null || true)
  existing_agent_name=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])) or {}).get("name",""))' "$HOME_DIR/notes-agent" 2>/dev/null || true)
fi
if [ -f "$HOME_DIR/engine" ]; then
  case "$(cat "$HOME_DIR/engine")" in
    apex) if [ -f "$HOME_DIR/stt-models/whisper-hindi2hinglish-apex-raw/model.safetensors" ]; then MODEL="${GIST_MODEL:-apex16}"; else MODEL="${GIST_MODEL:-apex4}"; fi ;;
    turbo) MODEL="${GIST_MODEL:-turbo}" ;;
    small) MODEL="${GIST_MODEL:-small}" ;;
  esac
fi
MODEL="${GIST_MODEL:-$MODEL}"
AGENT_ID="${GIST_AGENT_ID:-$existing_agent_id}"
AGENT_NAME="${GIST_AGENT_NAME:-${existing_agent_name:-gist}}"

if [ "$DRY_RUN" = 0 ] && [ ! -t 0 ]; then
  if [ -z "${GIST_MODEL:-}" ] || [ -z "${GIST_AGENT_ID+x}" ]; then
    echo "No terminal for prompts. Set GIST_MODEL (apex4|apex16|turbo|small) and GIST_AGENT_ID (empty = notes off), then re-run." >&2
    exit 2
  fi
fi

if [ "$DRY_RUN" = 0 ]; then
  if [ -z "$MODEL" ]; then
    echo "Speech model for this Mac:"
    echo "  1) Apex 4-bit (recommended)  450 MB, no conversion, quality untested vs FP16"
    echo "  2) Apex FP16                 ~3.2 GB plus a 1.6 GB reference, tested quality"
    echo "  3) Whisper turbo             1.61 GB, tested"
    echo "  4) Whisper small             464 MB in Docker, fallback, less accurate"
    read -r -p "Choose 1-4 [1]: " choice || true
    case "${choice:-1}" in
      1) MODEL=apex4 ;; 2) MODEL=apex16 ;; 3) MODEL=turbo ;; 4) MODEL=small ;;
      *) echo "Not a choice: $choice" >&2; exit 2 ;;
    esac
  fi
  case "$MODEL" in apex4|apex16|turbo|small) ;; *) echo "GIST_MODEL must be apex4, apex16, turbo or small" >&2; exit 2 ;; esac

  if [ -z "${GIST_AGENT_ID+x}" ]; then
    echo
    echo "OpenBot writes the notes. Give the id of the notes agent on this Mac"
    echo "(OpenBot → Agents → the agent → copy its id). Leave blank to keep notes off."
    if [ -n "$AGENT_ID" ]; then
      read -r -p "Notes agent id [$AGENT_ID]: " answer || true
      AGENT_ID="${answer:-$AGENT_ID}"
    else
      read -r -p "Notes agent id (blank = notes off): " answer || true
      AGENT_ID="$answer"
    fi
    if [ -n "$AGENT_ID" ] && { [ -z "$AGENT_NAME" ] || [ "$AGENT_NAME" = "gist" ]; }; then
      read -r -p "Agent name [gist]: " answer || true
      AGENT_NAME="${answer:-gist}"
    fi
  fi
fi

MODEL="${MODEL:-apex4}"
AGENT_NAME="${AGENT_NAME:-gist}"

case "$MODEL" in
  apex4)  MODEL_LABEL="Apex 4-bit";  ENGINE=apex ;;
  apex16) MODEL_LABEL="Apex FP16";   ENGINE=apex ;;
  turbo)  MODEL_LABEL="Whisper turbo"; ENGINE=turbo ;;
  small)  MODEL_LABEL="Whisper small (Docker)"; ENGINE=small ;;
esac
case "$ENGINE" in
  apex) STT_PORT=8097 ;;
  turbo) STT_PORT=8084 ;;
  small) STT_PORT=8083 ;;
esac

# ----------------------------------------------------------------------------- plan
printf 'gist installer\n'
printf '  repo:      %s\n' "$REPO"
printf '  install:   %s\n' "$HOME_DIR"
printf '  model:     %s\n' "$MODEL_LABEL"
printf '  notes:     %s\n' "$([ -n "$AGENT_ID" ] && printf '%s (%s)' "$AGENT_NAME" "$AGENT_ID" || echo 'off (no agent id)')"
printf '  upstream:  Vexa Lite %s\n' "$UPSTREAM_TAG"

if [ "$DRY_RUN" = 1 ]; then
  step "Checking prerequisites (read-only dry run)"
  HINT="Install Apple Command Line Tools: xcode-select --install"
  [ "$(uname -m)" = "arm64" ] || { echo "This Mac is not Apple silicon (uname -m: $(uname -m))." >&2; exit 1; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "macOS 14 or newer is required." >&2; exit 1; }
  xcode-select -p >/dev/null 2>&1 || { echo "Command Line Tools are missing. Run: xcode-select --install" >&2; exit 1; }
  say "macOS $(sw_vers -productVersion), arm64, CLT present"
  HINT="Install and open Docker Desktop once: https://www.docker.com/products/docker-desktop/"
  docker info >/dev/null 2>&1 || { echo "Docker is not running (dry run does not start it)." >&2; exit 1; }
  say "Docker is running"
  HINT="Install Python 3.12 (brew install python@3.12, or python.org)."
  "$PYTHON" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3,12) else 1)' || { echo "$PYTHON is missing or older than 3.12." >&2; exit 1; }
  say "$("$PYTHON" --version)"
  say "Plan: copy gist.sh, clone upstream Vexa $UPSTREAM_TAG, apply the patch, build the venv,"
  say "      write .env and keys, download $MODEL_LABEL, start gist, build the app, verify."
  say "No files were written and Docker was not changed."
  exit 0
fi

# ----------------------------------------------------------------------------- prerequisites
step "Prerequisites"
HINT="Install Apple Command Line Tools: xcode-select --install"
[ "$(uname -m)" = "arm64" ] || { echo "This Mac is not Apple silicon." >&2; false; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "macOS 14 or newer is required." >&2; false; }
xcode-select -p >/dev/null 2>&1 || { echo "Command Line Tools are missing." >&2; false; }
say "macOS $(sw_vers -productVersion), arm64, CLT present"

HINT="Install Docker Desktop, open it once and accept its agreement: https://www.docker.com/products/docker-desktop/"
if ! docker info >/dev/null 2>&1; then
  say "Docker is not running; starting Docker Desktop…"
  open -g -a Docker 2>/dev/null || true
  for _ in $(seq 1 90); do docker info >/dev/null 2>&1 && break; sleep 3; done
fi
docker info >/dev/null 2>&1 || { echo "Docker did not start within 4.5 minutes." >&2; false; }
say "Docker is running"

HINT="Install Python 3.12: brew install python@3.12 (or the python.org installer)."
"$PYTHON" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3,12) else 1)' \
  || { echo "$PYTHON is missing or older than 3.12." >&2; false; }
say "$("$PYTHON" --version)"
need git "Install the Command Line Tools (they include git)."
need curl "Install the Command Line Tools (they include curl)."
step_done

# ----------------------------------------------------------------------------- layout
step "Install layout in $HOME_DIR"
mkdir -p "$HOME_DIR"
chmod 700 "$HOME_DIR"
install -m 700 "$REPO/scripts/gist.sh" "$HOME_DIR/gist.sh"
say "$HOME_DIR/gist.sh"
mkdir -p "$HOME_DIR/mcp"
install -m 600 "$REPO/mcp/gist_readonly_mcp.py" "$HOME_DIR/mcp/gist_readonly_mcp.py"
say "$HOME_DIR/mcp/gist_readonly_mcp.py"
step_done

# ----------------------------------------------------------------------------- Vexa
step "Upstream Vexa $UPSTREAM_TAG"
if [ ! -d "$HOME_DIR/vexa/.git" ]; then
  HINT="Check network access and that github.com is reachable, then re-run."
  git clone --depth 1 --branch "$UPSTREAM_TAG" https://github.com/Vexa-ai/vexa.git "$HOME_DIR/vexa"
else
  say "using the existing clone"
fi
HINT="The existing $HOME_DIR/vexa is not $UPSTREAM_TAG. Move it aside, then re-run."
tag=$(git -C "$HOME_DIR/vexa" describe --tags --exact-match 2>/dev/null || true)
[ "$tag" = "$UPSTREAM_TAG" ] || { echo "$HOME_DIR/vexa is at '${tag:-an unknown commit}', expected $UPSTREAM_TAG." >&2; false; }
if git -C "$HOME_DIR/vexa" apply --reverse --check "$PATCH" >/dev/null 2>&1; then
  say "patch already applied"
elif git -C "$HOME_DIR/vexa" apply --check "$PATCH" >/dev/null 2>&1; then
  git -C "$HOME_DIR/vexa" apply "$PATCH"
  say "patch applied"
else
  HINT="The Vexa checkout differs from $UPSTREAM_TAG. Remove $HOME_DIR/vexa and re-run."
  echo "The local hardening patch does not apply to $HOME_DIR/vexa." >&2; false
fi
step_done

# ----------------------------------------------------------------------------- adapter
step "Speech adapter and Python environment"
mkdir -p "$HOME_DIR/stt"
chmod 700 "$HOME_DIR/stt"
for f in turbo_server.py no-network.sb requirements.lock requirements.in; do
  [ -f "$REPO/app/stt/$f" ] && install -m 600 "$REPO/app/stt/$f" "$HOME_DIR/stt/$f"
done
if [ ! -x "$HOME_DIR/stt/.venv/bin/python" ]; then
  HINT="The Python environment could not be created. Check $PYTHON and free disk space."
  "$PYTHON" -m venv "$HOME_DIR/stt/.venv"
  say "created stt/.venv"
else
  say "using the existing stt/.venv"
fi
lock_hash=$(shasum -a 256 "$HOME_DIR/stt/requirements.lock" | awk '{print $1}')
if [ "$(cat "$HOME_DIR/stt/.venv/.gist-requirements" 2>/dev/null || true)" != "$lock_hash" ]; then
  HINT="pip could not install the adapter packages. Check network access and free disk space (~3 GB)."
  "$HOME_DIR/stt/.venv/bin/python" -m pip install --upgrade pip >/dev/null
  "$HOME_DIR/stt/.venv/bin/python" -m pip install -r "$HOME_DIR/stt/requirements.lock"
  printf '%s\n' "$lock_hash" > "$HOME_DIR/stt/.venv/.gist-requirements"
  say "installed adapter packages"
else
  say "adapter packages already up to date"
fi
HINT="The adapter packages did not import. Re-run install.sh; if it repeats, remove $HOME_DIR/stt/.venv."
"$HOME_DIR/stt/.venv/bin/python" -c 'import mlx_whisper, mlx.core' >/dev/null
step_done

# ----------------------------------------------------------------------------- .env
step "Local gist settings (.env)"
HINT="Could not write $HOME_DIR/vexa/.env. Check that the folder is writable."
python3 - "$HOME_DIR/vexa/.env" <<'PY'
import os, secrets, sys
from pathlib import Path
path = Path(sys.argv[1])
required = {
    "IMAGE_TAG": "v0.12.28",
    "RECORDING_ENABLED": "false",
    "TRANSCRIBE_ENABLED": "true",
    "DEFAULT_BOT_NAME": "gist",
    "LOG_LEVEL": "info",
    "TRANSCRIPTION_SERVICE_URL": "",
    "TRANSCRIPTION_SERVICE_TOKEN": "",
}
secret_keys = ["ADMIN_TOKEN", "INTERNAL_API_SECRET", "VEXA_DISPATCH_SIGNING_KEY",
               "NEXTAUTH_SECRET", "JWT_SECRET", "VEXA_API_KEY"]
lines = path.read_text().splitlines() if path.exists() else []
values = {}
order = []
for line in lines:
    if "=" in line and not line.lstrip().startswith("#"):
        key, value = line.split("=", 1)
        values[key] = value
        order.append(key)
for key, value in required.items():
    if key not in values or key in ("IMAGE_TAG", "RECORDING_ENABLED"):
        values[key] = value
        if key not in order:
            order.append(key)
for key in secret_keys:
    if not values.get(key):
        values[key] = secrets.token_hex(32)
        if key not in order:
            order.append(key)
out = []
for key in order:
    out.append(f"{key}={values[key]}")
for key in values:
    if key not in order:
        out.append(f"{key}={values[key]}")
path.write_text("\n".join(out) + "\n")
os.chmod(path, 0o600)
print("   wrote", path)
PY
say "secrets generated only where missing; existing values kept"
step_done

# ----------------------------------------------------------------------------- model
step "Speech model: $MODEL_LABEL"
MODELS="$HOME_DIR/stt-models"
mkdir -p "$MODELS"
HINT="The model download failed. Check network access to huggingface.co and free disk space, then re-run."
if [ "$MODEL" = "apex4" ]; then
  OUT="$MODELS/whisper-hindi2hinglish-apex-mlx"
  if [ -f "$OUT/weights.safetensors" ] && [ -f "$OUT/config.json" ]; then
    say "Apex 4-bit already present"
  else
    "$HOME_DIR/stt/.venv/bin/python" - "$OUT" <<'PY'
from huggingface_hub import snapshot_download
import sys
snapshot_download("getzenproducts/whisper-hindi2hinglish-apex-mlx-4bit", local_dir=sys.argv[1])
PY
    say "downloaded Apex 4-bit (~450 MB)"
  fi
elif [ "$MODEL" = "apex16" ]; then
  RAW="$MODELS/whisper-hindi2hinglish-apex-raw"
  REF="$MODELS/whisper-large-v3-turbo-mlx"
  OUT="$MODELS/whisper-hindi2hinglish-apex-mlx"
  if [ -f "$OUT/weights.safetensors" ] && [ -f "$OUT/config.json" ]; then
    say "converted Apex FP16 already present"
  else
    [ -f "$RAW/model.safetensors" ] || "$HOME_DIR/stt/.venv/bin/python" - "$RAW" <<'PY'
from huggingface_hub import snapshot_download
import sys
snapshot_download("Oriserve/Whisper-Hindi2Hinglish-Apex", local_dir=sys.argv[1])
PY
    [ -f "$REF/weights.safetensors" ] || "$HOME_DIR/stt/.venv/bin/python" - "$REF" <<'PY'
from huggingface_hub import snapshot_download
import sys
snapshot_download("mlx-community/whisper-large-v3-turbo", revision="a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb", local_dir=sys.argv[1])
PY
    HINT="The conversion failed. See the error above; the reference and raw folders are kept for a retry."
    "$HOME_DIR/stt/.venv/bin/python" "$REPO/tests/stt-compare/convert_to_mlx.py" "$RAW" "$REF" "$OUT"
    say "converted Apex FP16 to MLX (raw + reference + converted are about 4.8 GB on disk; the reference is Whisper turbo)"
  fi
elif [ "$MODEL" = "turbo" ]; then
  HINT="The turbo download failed. Check network access and free disk space."
  "$HOME_DIR/stt/.venv/bin/python" - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download("mlx-community/whisper-large-v3-turbo", revision="a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb")
PY
  TURBO_PATH="$HOME/.cache/huggingface/hub/models--mlx-community--whisper-large-v3-turbo/snapshots/a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb"
  HINT="Whisper turbo downloaded but its expected path is missing. Remove the model cache entry and re-run."
  [ -f "$TURBO_PATH/config.json" ] && [ -f "$TURBO_PATH/weights.safetensors" ] || false
  say "downloaded Whisper turbo (~1.61 GB)"
else
  say "Whisper small is provided by the Docker stack; nothing to download now"
fi
printf '%s\n' "$ENGINE" > "$HOME_DIR/engine"
chmod 600 "$HOME_DIR/engine"
say "engine file says $ENGINE"
step_done

# ----------------------------------------------------------------------------- start
step "Start gist and the speech model"
HINT="gist did not start. Run $HOME_DIR/gist.sh status and read its error; re-run install.sh afterwards."
"$HOME_DIR/gist.sh" start
step_done

step "Create local API keys"
HINT="Key creation failed. Make sure gist is running: $HOME_DIR/gist.sh status; then re-run install.sh."
"$HOME_DIR/gist.sh" keys
step_done

# ----------------------------------------------------------------------------- notes agent
step "Notes agent setting"
HINT="Could not write $HOME_DIR/notes-agent."
"$HOME_DIR/stt/.venv/bin/python" - "$HOME_DIR/notes-agent" "$AGENT_ID" "$AGENT_NAME" <<'PY'
import json, os, sys
path, agent_id, name = sys.argv[1:4]
data = {"id": agent_id.strip(), "name": (name.strip() or "gist")}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
    handle.write("\n")
os.chmod(path, 0o600)
print("   wrote", path, "-", "notes on" if data["id"] else "notes off")
PY
step_done

# ----------------------------------------------------------------------------- app
step "Build and install the gist app"
HINT="The app did not build. Check xcode-select -p and re-run; build output is in $REPO/app/build."
(cd "$REPO/app" && ./build.sh install)
step_done

# ----------------------------------------------------------------------------- verify
step "Verification"
FAIL=0
check() { # label, command...
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then printf '   PASS  %s\n' "$label"; else printf '   FAIL  %s\n' "$label"; FAIL=1; fi
}
check "gateway health (200)" curl -sf -o /dev/null http://127.0.0.1:8056/health
check "speech adapter health" curl -sf -o /dev/null "http://127.0.0.1:$STT_PORT/health"
check "read key" test -s "$HOME_DIR/keys/read.key"
check "control key" test -s "$HOME_DIR/keys/control.key"
check "app installed" test -x /Applications/gist.app/Contents/MacOS/gist
check "MCP server present" test -f "$HOME_DIR/mcp/gist_readonly_mcp.py"
check "notes agent file readable" "$HOME_DIR/stt/.venv/bin/python" -c 'import json,sys; json.load(open(sys.argv[1]))' "$HOME_DIR/notes-agent"
check "gist reports the chosen engine" bash -c "cat '$HOME_DIR/engine' | grep -qx '$ENGINE'"

if [ "$FAIL" = 0 ]; then
  printf '\nPASS — gist is installed.\n'
  printf '  Open /Applications/gist.app, then add it to a throwaway Google Meet link.\n'
  printf '  If you left notes off, re-run ./install.sh with an OpenBot agent id to turn them on.\n'
  exit 0
fi
printf '\nFAIL — see the checks above. Re-running ./install.sh is safe.\n' >&2
exit 1
