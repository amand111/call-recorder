# Speech to text for recordings

Turn a recording into a Markdown transcript with timestamps and **You** / **Interviewer** labels. Everything runs locally on your Mac with [mlx-whisper](https://github.com/ml-explore/mlx-examples/tree/main/whisper) and the `whisper-large-v3-turbo` model. No audio is uploaded.

## 1. Requirements

- Apple Silicon Mac (M1 or later). MLX does not run on Intel.
- Python 3.9+ (the system `/usr/bin/python3` works).
- About 1.6 GB of disk for the model.

## 2. Install mlx-whisper

The tool loads its Python packages from `~/.interview-rec/whisperlib`, so they don't touch your system Python:

```bash
mkdir -p ~/.interview-rec
```

```bash
python3 -m pip install --target ~/.interview-rec/whisperlib mlx-whisper numpy
```

## 3. Download the model once

Transcription runs offline (`HF_HUB_OFFLINE=1`), so fetch the model first:

```bash
PYTHONPATH=~/.interview-rec/whisperlib python3 -c "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/whisper-large-v3-turbo')"
```

It is cached in `~/.cache/huggingface/hub/`.

## 4. Record with both tracks

For speaker labels, record with the wrapper: it sets `KEEP_TRACKS=1`, so your mic and the other side are saved as separate files in `Audio/Tracks/`.

```bash
interview-rec start "Acme R1" --both
```

```bash
interview-rec stop
```

`stop` starts transcription in the background automatically. It takes a few minutes for an hour of audio.

## 5. Transcribe manually

Latest recording, in the foreground:

```bash
interview-rec transcribe
```

A specific file:

```bash
interview-rec transcribe "Audio/2026-12-05 1600 Acme R1.m4a"
```

Or call the script directly on any audio file macOS can read (`.m4a`, `.mp3`, `.wav`):

```bash
PYTHONPATH=~/.interview-rec/whisperlib HF_HUB_OFFLINE=1 python3 recorder/transcribe.py "Audio/my call.m4a"
```

## 6. Output

`Transcripts/<name> (transcript).md`:

```markdown
# 2026-12-05 1600 Acme R1

Audio: ![[2026-12-05 1600 Acme R1.m4a]]

**[00:03] Interviewer:** Thanks for joining. Can you walk me through your last project?

**[00:09] You:** Sure. I owned the export pipeline...
```

A `Transcript: [[...]]` link is also added under the recording's entry in `Recordings.md`.

## How it works

1. **Decode:** `afconvert` turns the file into 16 kHz mono samples (no ffmpeg needed).
2. **Transcribe each side:** `them.m4a` → **Interviewer**, `me.m4a` → **You**. Without tracks, the mixed file is transcribed unlabelled.
3. **Drop hallucinations:** segments that are mostly silence (`no_speech_prob > 0.6`), repetitive (`compression_ratio > 2.4`), or classic Whisper filler ("Thank you.", "Thanks for watching") are removed.
4. **Drop echo:** if you're on speakers, your mic hears the interviewer. A **You** line within 3 s of a similar (>60% match) **Interviewer** line is dropped.
5. **Merge:** lines are sorted by time and consecutive lines from the same speaker become one turn.

## Tips

- **Use headphones.** It keeps the interviewer out of your mic and makes labels cleaner.
- **Language:** the script forces English (`language="en"`). Change it in `segments()` in `recorder/transcribe.py`.
- **Faster / smaller model:** set `MODEL` in `transcribe.py` to e.g. `mlx-community/whisper-small-mlx` (download it as in step 3).
- **Logs:** background transcription writes to `~/.interview-rec/transcribe.log`.

## Troubleshooting

| Problem | Fix |
|---|---|
| `ModuleNotFoundError: mlx_whisper` | Redo step 2; check `PYTHONPATH` points to `~/.interview-rec/whisperlib` |
| `LocalEntryNotFoundError` / offline error | The model isn't cached: redo step 3 |
| No speaker labels | The recording has no `Audio/Tracks/` files; record with the wrapper (`KEEP_TRACKS=1`) |
| Your lines show the interviewer's words | Echo through speakers: use headphones |
| Empty transcript | Check the recording plays; check Microphone / System Audio permissions |
