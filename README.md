# call-recorder (`interview-rec`)

A small macOS tool that records calls (Google Meet, Zoom, anything that plays through your Mac) in the background, and transcribes them locally with Whisper, labelling who spoke.

Built for reviewing your own answers after interviews and meetings. **No audio leaves your Mac.**

> **Consent:** recording the other side of a call without their agreement is illegal in many places and rude everywhere. Mic-only is the default; use `--both` only after the other person agrees ("Do you mind if I record this for my own notes?").

## What it does

- **Mic only** (default) or **both sides** (system audio + your mic) with `--both`.
- Runs headless: no window, no screen-recording permission. System audio comes from a Core Audio process tap, which needs only the *System Audio Recording Only* permission.
- On stop, mixes both sides into one `.m4a` and keeps the per-side tracks, so the transcript can label **You** / **Interviewer**.
- Adds each recording (and its transcript link) to `Recordings.md`, newest first, using Obsidian `![[embed]]` syntax so it plays inline in an Obsidian vault.
- **Auto mode:** a launchd job reads a schedule, asks 5 min before each call whether to record (Both sides / My mic only / Skip), and stops 10 min after the end.

## Requirements

- macOS 14.4+ (process taps), Apple Silicon for transcription (MLX).
- Xcode Command Line Tools (`xcode-select --install`) for `swiftc`.
- Python 3.9+ for transcription; see [docs/speech-to-text.md](docs/speech-to-text.md).

## Quick start

```bash
git clone https://github.com/amand111/call-recorder.git
cd call-recorder
ln -s "$PWD/recorder/interview-rec" /usr/local/bin/interview-rec   # or add recorder/ to your PATH
```

```bash
interview-rec start "Acme R1"           # your mic only
interview-rec start "Acme R1" --both    # both sides, after they agree
interview-rec stop                      # mix, save, add to Recordings.md, transcribe in the background
```

The first `start` builds `~/Applications/interview-rec.app` from `recorder/CallRecorder.swift` and macOS asks for Microphone (and, with `--both`, System Audio Recording) permission. Allow them in **System Settings → Privacy & Security**.

| Command | What it does |
|---|---|
| `interview-rec start "<label>" [--both]` | Start a background recording |
| `interview-rec stop` | Stop, mix, save, start transcription |
| `interview-rec transcribe [file]` | Transcribe (latest by default) in the foreground |
| `interview-rec status` / `list` | Is it recording? / list saved recordings |
| `interview-rec auto-install` / `auto-uninstall` | Turn auto mode on / off |
| `interview-rec schedule` | Show the auto-mode schedule |

### Where files go

By default, next to the `recorder/` folder (override with `INTERVIEW_REC_ROOT=/some/folder`):

```
Audio/<date time label>.m4a          mixed recording
Audio/Tracks/<name> - me.m4a         your side
Audio/Tracks/<name> - them.m4a       their side
Transcripts/<name> (transcript).md   labelled transcript
Recordings.md                        index page, newest first
```

All of these are git-ignored. State (pid, logs, schedule) lives in `~/.interview-rec/`.

### Auto mode

```bash
interview-rec auto-install
```

Then list calls in `~/.interview-rec/schedule.tsv`, one per line, tab-separated, local time:

```
2026-12-05 16:00	2026-12-05 17:00	Acme R2
```

Test without acting: `NOW="2026-12-05 15:56" DRY_RUN=1 recorder/interview-rec-auto`.

## Transcription

See **[docs/speech-to-text.md](docs/speech-to-text.md)** for setup and how the speaker labelling works.

## Files

| File | Purpose |
|---|---|
| `recorder/interview-rec` | CLI wrapper: start/stop/transcribe/auto mode |
| `recorder/interview-rec-auto` | Scheduler run every minute by launchd |
| `recorder/CallRecorder.swift` | Recorder: system-audio tap + mic, mixes on SIGINT |
| `recorder/MicRecorder.swift` | Minimal mic-only recorder (standalone) |
| `recorder/Info.plist` | App bundle plist with the permission prompts |
| `recorder/transcribe.py` | Local Whisper transcription with speaker labels |

## License

MIT, see [LICENSE](LICENSE).
