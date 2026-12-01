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

```mermaid
flowchart LR
  app["gist menu-bar app<br/>(SwiftUI)"] -->|join / leave| gw["Vexa Lite<br/>gateway :8056"]
  gw --> bot["Bot runtime<br/>(Chromium in Docker)"]
  bot <-->|audio, no video| call["Teams · Meet · Zoom · Jitsi"]
  bot -->|PCM audio| stt["Local speech-to-text<br/>Vaani · Apex · Whisper"]
  stt --> db[("Postgres")]
  app <-->|meetings, notes| db
```

The Mac app owns the interface and the notes; the Docker stack owns the join, the browser and the audio pipeline. Neither leaves your machine.

## Layout

| Path | What it is |
|---|---|
| `app/` | SwiftUI menu-bar app: meeting list, notes, transcript, meeting states, Add sheet |
| `app/stt/` | Launchers for the local speech-to-text services (Vaani, Whisper turbo, Apex) |
| `bot/` | Patches mounted into the bot container: Teams join behaviour, capture bridge |
| `bot/variants/` | Alternate overlays used in experiments (audio-only, camera-off, SDP repair) |
| `scripts/vexa.sh` | Start, stop, rebuild and inspect the local Vexa Lite stack |
| `patches/` | Our changes to upstream Vexa, kept as patches rather than a vendored copy |
| `tests/` | Offline checks for the bot overlays and the overlay switcher |
| `docs/` | Known issues and design notes |

## Running it

Needs Docker Desktop, macOS 14+ and the Vexa Lite image.

```bash
./scripts/vexa.sh start        # gateway on 127.0.0.1:8056, Postgres, storage
open app/                      # or build with ./app/build.sh
```

Not in this repository, by design: the Vexa control and read keys (`keys/`, generated on first start), the speech-model weights and virtualenvs, local database dumps, and build output.

## Status

Working, and used daily. One known open issue: on Teams, the bot's media session can fail about a minute into a call, leaving it silent while still present in the roster. The log signature, what has been ruled out and the current attempt are in [docs/teams-known-issue.md](docs/teams-known-issue.md).

## Brand

The mark is the lowercase **g** from the wordmark, in warm grey on charcoal, with one yellow dot. It never rotates, glows or animates; the yellow is the only accent anywhere in the product.

<p align="center">
  <img src="assets/icon-on-dark.png" width="180" alt="gist icon on charcoal">
  &nbsp;&nbsp;&nbsp;
  <img src="assets/icon-on-light.png" width="180" alt="gist icon on white">
  <br>
  <sub>The same mark on both grounds. No outline, glow or gradient is ever added.</sub>
</p>

| Colour | Hex | Where |
|---|---|---|
| gist yellow | `#FEDF1F` | the dot in the icon, accent and meeting outline in dark mode |
| amber | `#E0AC00` | the same accent in light mode, where pure yellow is too faint |
| charcoal | `#1E1E1E` | dark window background, and the icon's own background |
| slate | `#262626` | dark sidebar |
| bone | `#DADADA` | dark-mode text |
| paper | `#FFFFFF` | light window background |
| ink | `#222222` | light-mode text and the accent's label colour |

Type: **Google Sans** for headings (SIL Open Font License, carried inside the app), the macOS system font for everything else. Icons and spacing follow a 4 pt grid; corner radii are 4, 8 and 10 pt.

<p align="center">
  <img src="assets/notes-light.png" width="820" alt="gist in light mode">
</p>
