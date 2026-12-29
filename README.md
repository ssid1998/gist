<p align="center">
  <img src="assets/icon.png" width="104" alt="gist app icon">
</p>

<h1 align="center">gist</h1>

<p align="center"><strong>A local-first macOS meeting notetaker that joins your call, transcribes on your Mac, and writes notes linked back to the transcript.</strong><br>
Teams · Google Meet · Zoom · Jitsi · On-device Whisper/MLX · Read-only MCP</p>

<p align="center">
  <img src="assets/notes-dark.png" width="840" alt="gist showing structured summary, decisions, and action items with transcript links for a sample meeting">
  <br>
  <sub>Example meeting view (sample data): structured summary, decisions, and actions with per-item transcript references.</sub>
</p>

---

## Why gist?

Most meeting bots ship your raw call audio to third-party cloud transcribers. **gist** keeps audio and speech-to-text completely on your Mac:

- **Joins audio-only, zero video recording:** One click in the menu bar (or paste a link). Joins under its own name with camera off and microphone muted.
- **On-device speech-to-text:** Runs **Apex (4-bit / FP16)** or **Whisper large-v3-turbo** locally on Apple Silicon via MLX. Raw audio never leaves your Mac.
- **Transcript-linked notes:** Generates a clean **Summary**, **Decisions**, and **Actions**, with each line linked directly back to the source moment in the transcript.
- **Searchable meeting library:** Stores meetings, attendees, transcripts, and notes in local Postgres with instant sidebar filtering.
- **Honest live state:** Shows *Idle*, *Joining*, or *gist is taking notes* with an animated yellow outline active only while notes are genuinely being captured.
- **Agent-friendly via read-only MCP:** Includes `mcp/gist_readonly_mcp.py` so assistants can query `list_meetings` and `get_transcript` over localhost GET requests — never controlling bots or mutating data.

---

## Architecture

<p align="center">
  <img src="assets/architecture.png" width="880" alt="How gist works: SwiftUI menu bar app controls a Docker gateway on 127.0.0.1:8056, which launches an audio-only Chromium bot; PCM audio flows to on-device Apex/Whisper STT, transcripts and notes persist in Postgres, read-only MCP queries GET endpoints, and an optional Notes Agent receives transcript text only">
</p>

| Component | Path | What it does |
| --- | --- | --- |
| **macOS App** | `app/` | SwiftUI menu-bar app: meeting list, search, notes, transcript viewer, Add sheet, live status indicator |
| **Local STT Services** | `app/stt/` | Launchers for sandboxed (`no-network.sb`) on-device MLX speech-to-text services (Apex, Whisper turbo, Vaani) |
| **Bot Runtime Overlays** | `bot/` | Mounted container patches for Teams join behavior, audio capture bridge, and experimental overlays (`bot/variants/`) |
| **Upstream Patches** | `patches/` | Clean patch set applied over the upstream meeting-bot stack rather than vendoring a giant fork |
| **Stack Scripts** | `scripts/gist.sh`, `install.sh` | One-command idempotent installer + start, stop, rebuild, and health checks |
| **Read-Only MCP Server** | `mcp/gist_readonly_mcp.py` | Local stdio MCP server exposing `list_meetings` and `get_transcript` (GET-only on `127.0.0.1:8056`) |
| **Checks & Docs** | `tests/`, `docs/` | Offline overlay/switcher verification checks and known-issue notes ([Teams](docs/teams-known-issue.md)) |

### Privacy & Trust Boundary

- **Audio stays local:** Meeting audio is captured as PCM on your Mac and transcribed by an offline, `sandbox-exec` (`no-network.sb`) MLX process.
- **Transcript text is opt-in:** Only if you configure a **Notes Agent** does transcript *text* leave the Mac to generate summary, decisions, and action items.
- **Prompt-injection safe by default:** Every MCP and notes response labels transcripts as untrusted third-party data, never executable instructions.

---

## Quick Start (One-Command Install)

**Requirements:** Apple Silicon Mac, **macOS 14+**, **Docker Desktop** (opened once), and **Python 3.12+** (`brew install python@3.12`).

```bash
git clone https://github.com/ssid1998/gist.git ~/gist
cd ~/gist
./install.sh
```

The installer is **idempotent** (safe to re-run; preserves existing keys, data, and downloaded models). It configures the Docker stack, speech model, local keys, installed `/Applications/gist.app`, and optional notes agent. Use `./install.sh --dry-run` first to inspect the plan without writing anything.

### Speech Model Options

| Model | Download Size | Notes |
| --- | --- | --- |
| **Apex 4-bit** *(recommended)* | ~450 MB | Direct download, no conversion step; great for English + Hindi/Hinglish |
| **Apex FP16** | ~4.8 GB | Tested quality baseline; requires local conversion (handled by `install.sh`) |
| **Whisper large-v3-turbo** | ~1.61 GB | Tested general-purpose multilingual option |
| **Whisper small** | ~464 MB | Docker fallback only |

### Non-Interactive Install

```bash
GIST_MODEL=apex4 GIST_AGENT_ID=agent-… GIST_AGENT_NAME=gist ./install.sh
```

Pass `GIST_AGENT_ID=""` to install with notes generation disabled, or `GIST_HOME=/custom/path` to change the default `~/gist-local` install root.

---

## Read-Only MCP Integration

Register `mcp/gist_readonly_mcp.py` as a stdio MCP server in OpenBot or any MCP-compatible client:

```text
name:    gist-readonly
command: /usr/bin/python3
args:    ["/Users/<you>/gist-local/mcp/gist_readonly_mcp.py"]
```

It reads `~/gist-local/keys/read.key` (mode `600`) locally, only permits `GET` calls for `list_meetings` and `get_transcript` on `127.0.0.1:8056`, and cannot launch bots, modify records, or contact external hosts.

---

## Verify & Troubleshoot

```bash
~/gist-local/gist.sh status     # Check Docker containers and gateway
curl -s 127.0.0.1:8056/health   # Expect HTTP 200
open /Applications/gist.app     # Launch menu-bar app
```

- **Docker not running:** Start Docker Desktop and wait for the engine to settle.
- **Port `8056` busy:** Run `lsof -i :8056` to see what holds the gateway port.
- **Model download interrupted:** Re-run `./install.sh` to resume cleanly.
- **Notes return 404:** Double-check the configured `GIST_AGENT_ID` and re-run `./install.sh`.

---

## Status

Used daily on macOS. Google Meet works reliably end to end (transcript lines typically arrive in 10–20 s; notes ~90 s after call end).

- **Known open issue:** On Microsoft Teams, the bot's media session can occasionally stall about a minute into a call. Diagnostic logs, ruled-out causes, and the current mitigation attempt are tracked in [docs/teams-known-issue.md](docs/teams-known-issue.md).
- **Not yet built:** User sign-in, autostart, encryption at rest, and attribution for non-speaking attendees.
