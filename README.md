# gist

gist is a meeting notetaker for macOS: a menu-bar app that joins Teams, Meet, Zoom or Jitsi calls as a participant, transcribes them locally, and writes notes (summary, decisions, actions) afterwards.

This repository holds the parts that make gist *gist* — the Mac app, the bot-side patches, the local stack scripts, and the notes on what is experimental.

## Status

Working, with one known open bug: on Teams, the bot's WebRTC media session can fail about a minute into a call (`BUNDLE group contains a codec collision for header extension id=11`), after which it is silent but still shows as present. See `docs/teams-known-issue.md`.

## Layout

| Path | What it is |
|---|---|
| `app/` | SwiftUI menu-bar app: meeting list, notes, meeting states, Add sheet |
| `app/stt/` | Local speech-to-text service launchers (Vaani, Whisper turbo, Apex) |
| `bot/` | Bot-side patches mounted into the Vexa Lite container: Teams join behaviour, capture bridge |
| `bot/variants/` | Alternative overlays used in tests (audio-only, camera-off, SDP repair) |
| `scripts/vexa.sh` | Start/stop the local Vexa Lite stack (Docker: gateway, bot runtime, Postgres, storage) |
| `patches/` | Local changes to upstream Vexa, kept as patches rather than a vendored copy |
| `tests/` | Offline checks for the bot overlays |

## Running it

Requires Docker Desktop, macOS 14+, and the Vexa Lite image.

```bash
./scripts/vexa.sh start      # bring up the stack (gateway on 127.0.0.1:8056)
open app/                    # or build with app/build.sh
```

Secrets and models are deliberately not in this repository:

- `keys/` holds the Vexa control and read keys, generated on first start.
- `stt/` models and virtualenvs are downloaded, not committed.

## Notes

- Transcription engines are local; Apex (Hindi/Hinglish) is experimental.
- The bot never records video. Meetings and transcripts stay in the local Postgres database.
