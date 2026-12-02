"""Transcribe an interview recording locally with Whisper, labelling who spoke.

Usage: python3 transcribe.py <Audio/... .m4a>

If separate tracks exist in Audio/Tracks/ ("<name> - me.m4a", "<name> - them.m4a"), each is
transcribed on its own and lines are labelled **You** / **Interviewer**. Otherwise the mixed file
is transcribed without labels. Writes <root>/Transcripts/<name> (transcript).md (git-ignored)
and adds a link under the recording's entry on Recordings.md.
Needs mlx-whisper in ~/.interview-rec/whisperlib and the cached whisper-large-v3-turbo model.
"""
import os
import re
import subprocess
import sys
import tempfile
from difflib import SequenceMatcher

import numpy as np
import mlx_whisper

MODEL = "mlx-community/whisper-large-v3-turbo"
JUNK = re.compile(r"^(thank you\.?|thanks for watching\.?|you|bye\.?|here|god\.?)$", re.I)


def to_audio(path):
    """Convert any audio file to 16 kHz mono float32 samples using macOS afconvert."""
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "a.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", path, wav], check=True)
        raw = open(wav, "rb").read()
    i = raw.index(b"data") + 8
    return np.frombuffer(raw[i:i + (len(raw) - i) // 2 * 2], dtype="<i2").astype(np.float32) / 32768.0


def segments(path, speaker):
    """Transcribe one file and return cleaned (start_seconds, speaker, text) segments."""
    result = mlx_whisper.transcribe(to_audio(path), path_or_hf_repo=MODEL, language="en", verbose=None,
                                    condition_on_previous_text=False)
    out = []
    for s in result["segments"]:
        text = s["text"].strip()
        if (not text or JUNK.match(text) or s.get("no_speech_prob", 0) > 0.6
                or s.get("compression_ratio", 0) > 2.4):          # silence and repetition hallucinations
            continue
        out.append((s["start"], speaker, text))
    return out


def drop_echo(segs):
    """Drop "You" lines that are just the interviewer heard through your speakers (same words, same time)."""
    theirs = [(t, text.lower()) for t, who, text in segs if who == "Interviewer"]
    kept = []
    for t, who, text in segs:
        if who == "You" and any(abs(t - t2) < 3 and SequenceMatcher(None, text.lower(), x).ratio() > 0.6
                                for t2, x in theirs):
            continue
        kept.append((t, who, text))
    return kept


def merge(segs):
    """Sort by time and join consecutive lines from the same speaker into one turn."""
    turns = []
    for start, who, text in sorted(segs):
        if turns and turns[-1][1] == who:
            turns[-1][2].append(text)
        else:
            turns.append((start, who, [text]))
    return turns


def stamp(seconds):
    """Format seconds as mm:ss."""
    m, s = divmod(int(seconds), 60)
    return f"{m:02d}:{s:02d}"


def link_on_page(page, audio_name, transcript_name):
    """Add a transcript link under the recording's embed on Recordings.md (once)."""
    if not os.path.exists(page):
        return
    text = open(page, encoding="utf-8").read()
    embed = f"![[{audio_name}]]"
    link = f"Transcript: [[{transcript_name}]]"
    if embed in text and link not in text:
        text = text.replace(embed, f"{embed}\n{link}", 1)
        open(page, "w", encoding="utf-8").write(text)


def main(audio):
    """Transcribe `audio` (and its tracks, if any) and write the transcript note."""
    audio = os.path.abspath(audio)
    audio_dir = os.path.dirname(audio)
    root = os.path.dirname(audio_dir)                       # .../Recordings
    name = os.path.splitext(os.path.basename(audio))[0]
    me = os.path.join(audio_dir, "Tracks", f"{name} - me.m4a")
    them = os.path.join(audio_dir, "Tracks", f"{name} - them.m4a")

    segs, labelled = [], False
    if os.path.exists(me) or os.path.exists(them):
        labelled = True
        if os.path.exists(them):
            segs += segments(them, "Interviewer")
        if os.path.exists(me):
            segs += segments(me, "You")
    else:
        segs = segments(audio, "")

    os.makedirs(os.path.join(root, "Transcripts"), exist_ok=True)
    transcript_name = f"{name} (transcript)"
    out = os.path.join(root, "Transcripts", transcript_name + ".md")
    lines = [f"# {name}", "", f"Audio: ![[{os.path.basename(audio)}]]", ""]
    if not labelled:
        lines += ["*No separate tracks for this recording, so speakers aren't labelled.*", ""]
    for start, who, texts in merge(drop_echo(segs)):
        who_part = f" {who}:" if who else ""
        lines.append(f"**[{stamp(start)}]{who_part}** {' '.join(texts)}")
        lines.append("")
    open(out, "w", encoding="utf-8").write("\n".join(lines))
    link_on_page(os.path.join(root, "Recordings.md"), os.path.basename(audio), transcript_name)
    print(f"Transcript: {out}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: transcribe.py <recording.m4a>")
    main(sys.argv[1])
