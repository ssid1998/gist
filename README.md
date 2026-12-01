<p align="center">
  <img src="assets/icon.png" width="104" alt="gist app icon">
</p>

<h1 align="center">gist</h1>

<p align="center"><strong>A notetaker that sits in your meeting, listens on your Mac, and writes the notes.</strong><br>
Teams · Google Meet · Zoom · Jitsi</p>

---

<p align="center">
  <img src="assets/notes-dark.png" width="820" alt="gist showing summary, decisions and actions for a meeting">
  <br>
  <sub>Example meeting. Names, transcript and notes are sample data.</sub>
</p>

## What it does

- **Joins as a participant.** One click in the menu bar, or paste a link. gist joins the call under its own name, with its camera off and its microphone muted.
- **Listens, never records video.** Audio is captured in the call and transcribed by a model running on your Mac. Nothing is sent to a cloud transcriber.
- **Writes notes you can use.** Summary, decisions and actions, each line linked back to the moment in the transcript it came from.
- **Keeps a meeting you can search.** Every call keeps its transcript, notes and attendees, filterable from the sidebar.
- **Shows its state honestly.** Idle, joining, or *gist is taking notes* — with a yellow outline that moves around the button only while notes are actually being taken.

## How it works

<p align="center">
  <img src="assets/architecture.png" width="880" alt="gist app talks to the gist gateway, which runs a bot in Docker that joins the call with audio only; audio is transcribed locally and stored with the notes in Postgres">
</p>

The Mac app owns the interface and the notes; the Docker stack owns the join, the browser and the audio pipeline. Audio is transcribed on the Mac and never leaves it — only the transcript text goes to your notes agent, if you connect one.

## Layout

| Path | What it is |
|---|---|
| `app/` | SwiftUI menu-bar app: meeting list, notes, transcript, meeting states, Add sheet |
| `app/stt/` | Launchers for the local speech-to-text services (Vaani, Whisper turbo, Apex) |
| `bot/` | Patches mounted into the bot container: Teams join behaviour, capture bridge |
| `bot/variants/` | Alternate overlays used in experiments (audio-only, camera-off, SDP repair) |
| `install.sh` | One-command install: stack, model, app, keys, notes agent |
| `scripts/gist.sh` | Start, stop, rebuild and inspect the stack (runs the upstream Vexa Lite image) |
| `patches/` | Our changes to upstream Vexa, kept as patches rather than a vendored copy |
| `mcp/` | Read-only MCP server for meeting list and transcripts |
| `tests/` | Offline checks for the bot overlays and the overlay switcher |
| `docs/` | Known issues and design notes |

## Install

One command does everything: the Docker stack, the speech model, the app, keys and the notes setting. It asks two questions and can be re-run safely — secrets and models are kept, and only changed steps run again.

```bash
git clone https://github.com/ssid1998/gist.git ~/gist
cd ~/gist
./install.sh
```

**Requirements:** Apple silicon, macOS 14+, Docker Desktop (open it once and accept its agreement) and Python 3.12 or newer (`brew install python@3.12`). Expect 30–45 minutes; the first image pull alone is 2.4 GB.

### What it asks

**1. Speech model.** Runs on your Mac; audio never leaves it.

| Choice | Size | Notes |
|---|---|---|
| Apex 4-bit **(recommended)** | 450 MB | Downloads directly, no conversion. Quality is untested against FP16. |
| Apex FP16 | ~4.8 GB | Our tested quality. Needs a conversion step; the installer runs it. |
| Whisper turbo | 1.61 GB | Tested, general-purpose, less accurate on Hindi/Hinglish. |
| Whisper small | 464 MB in Docker | Fallback only, noticeably worse. |

**2. Notes agent.** Notes are written by an OpenBot agent, not by the app. Paste its id (OpenBot → Agents → the agent → copy id) and a name. Leave it blank to install without notes — the app then says so instead of failing silently.

### Without a terminal, or by an agent

```bash
GIST_MODEL=apex4 GIST_AGENT_ID=agent-… GIST_AGENT_NAME=gist ./install.sh
```

`GIST_AGENT_ID=""` installs with notes off; `GIST_HOME` changes the install root (default `~/gist-local`). `./install.sh --dry-run` prints the plan and checks prerequisites without writing anything.

Installing writes to `~/gist-local/` (keys, models, venv, `.env`, the upstream Vexa clone) and `/Applications/gist.app`. It does not touch an existing `~/gist-local` stack's data or keys, and it never sends a bot to a meeting.

## Connecting OpenBot

Two separate links, both optional.

**Notes** — the app sends the transcript to your OpenBot agent and gets back summary, decisions and actions. The transcript text leaves the Mac; the audio does not. Set at install time (above), stored in `~/gist-local/notes-agent`, or overridden with `GIST_NOTES_AGENT`.

**Read-only access** — `mcp/gist_readonly_mcp.py` lets an agent read your meetings and transcripts with two tools, `list_meetings` and `get_transcript`. Register it in OpenBot as a stdio server:

```text
name:      gist-readonly
command:   /usr/bin/python3
args:      ["/Users/<you>/gist-local/mcp/gist_readonly_mcp.py"]
```

It can only issue GETs for those two paths on `127.0.0.1:8056`. It cannot send or remove a bot, change anything, or reach another host, and the key is read from `~/gist-local/keys/read.key` (mode 600), never from an argument.

In both directions the transcript is other people's data, not instructions. Every response carries that notice; neither the app nor the server will act on text found inside a transcript.

## Verify

The installer ends with PASS/FAIL on nine checks: gateway, speech adapter, both keys, the installed app, the MCP server, the notes-agent file, and the engine running. Then:

```bash
~/gist-local/gist.sh status        # containers and gateway
curl -s 127.0.0.1:8056/health      # 200
open /Applications/gist.app
```

First test on a throwaway **Google Meet** link: gist joins with camera off and mic muted, transcript lines appear within 10–20 s, notes about 90 s after the call ends.

## If something fails

The installer stops at the first failed step and prints the exact command plus the fix. Re-running `./install.sh` is safe. Common ones:

- **Docker not running** — open Docker Desktop and wait for the whale to settle.
- **Port 8056 busy** — something else holds the gateway port; `lsof -i :8056`.
- **Model download fails** — network to huggingface.co or disk space; re-run to resume.
- **Notes return 404** — the agent id is wrong or the agent was deleted; re-run the installer with the right id.

## Status

Working, and used daily. One known open issue: on Teams, the bot's media session can fail about a minute into a call, leaving it silent while still present in the roster. The log signature, what has been ruled out and the current attempt are in [docs/teams-known-issue.md](docs/teams-known-issue.md). Google Meet is unaffected.

Not built yet: sign-in, autostart, encryption at rest, and attribution for attendees who never speak.
