#!/usr/bin/env python3
"""Rebuild the demo audio and every time in website/index.html from per-line clips.

  python3 build-audio.py clips/        # your own recordings: clips/0.* .. clips/9.* (wav, m4a, aiff...)
  python3 build-audio.py --say         # placeholder voice (macOS say, Samantha): NOT cleared for publication

Each clip is one transcript line (lines.txt order). Silence at the clip edges is
trimmed, lines are joined with 0.6 s gaps, and each line's start/end is measured
from the joined audio. index.html is then rewritten: data-start/data-end, the
timestamps, their labels, the slider, the duration and the Markdown header.
Needs ffmpeg/ffprobe. Both files are overwritten in place: check git diff afterwards.
"""
import glob, math, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SITE = os.path.join(HERE, "..", "..", "website")
LINES = [l for l in open(os.path.join(HERE, "lines.txt"), encoding="utf-8").read().splitlines() if l.strip()]
HTML = os.path.join(SITE, "index.html")
OUT = os.path.join(SITE, "assets", "weekly-product-review.m4a")
LEAD, GAP, RATE = 0.4, 0.6, 44100


def run(*cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def duration(path):
    return float(run("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path))


def clock(t):
    t = int(t)
    return f"{t // 60}:{t % 60:02d}"


def main():
    say = sys.argv[1:] == ["--say"]
    if not say and len(sys.argv) != 2:
        sys.exit(__doc__)
    tmp = tempfile.mkdtemp()
    trim = "silenceremove=start_periods=1:start_threshold=-50dB,areverse,silenceremove=start_periods=1:start_threshold=-50dB,areverse"
    parts, spans, t = [], [], LEAD
    for i, text in enumerate(LINES):
        if say:
            src = os.path.join(tmp, f"{i}.aiff")
            run("say", "-v", "Samantha", "-o", src, text)
        else:
            found = sorted(glob.glob(os.path.join(sys.argv[1], f"{i}.*")))
            if not found:
                sys.exit(f"missing clip {i} for: {text}")
            src = found[0]
        clip = os.path.join(tmp, f"t{i}.wav")
        run("ffmpeg", "-loglevel", "error", "-i", src, "-af", trim, "-ar", str(RATE), "-ac", "1", "-c:a", "pcm_s16le", clip)
        d = duration(clip)
        spans.append((t, t + d))
        parts.append(clip)
        t += d + GAP
    silence = lambda s, name: run("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", f"anullsrc=r={RATE}:cl=mono", "-t", str(s), "-c:a", "pcm_s16le", os.path.join(tmp, name))
    # The app rounds the Markdown duration but floors the player's; ending the file
    # at x.3 s makes both show the same whole second.
    end = spans[-1][1]
    tail = math.floor(end + 0.5) + 0.3 - end
    tail = tail + 1 if tail < 0.4 else tail
    silence(LEAD, "lead.wav"); silence(GAP, "gap.wav"); silence(tail, "tail.wav")
    with open(os.path.join(tmp, "list.txt"), "w") as f:
        f.write("file 'lead.wav'\n" + "file 'gap.wav'\n".join(f"file '{p}'\n" for p in parts) + "file 'tail.wav'\n")
    run("ffmpeg", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0", "-i", os.path.join(tmp, "list.txt"),
        "-af", "loudnorm=I=-18:TP=-1.5", "-ar", str(RATE), "-c:a", "aac", "-b:a", "48k", "-ac", "1", "-movflags", "+faststart", OUT)
    total = duration(OUT)

    html = open(HTML, encoding="utf-8").read()
    rows = iter(spans)

    def row(m):
        a, b = next(rows)
        return (f'<li data-start="{a:.2f}" data-end="{b:.2f}"><button type="button" class="lr-ts" disabled '
                f'aria-label="Play from {clock(a)}">{clock(a)}</button>')
    html = re.sub(r'<li data-start="[\d.]+" data-end="[\d.]+"><button type="button" class="lr-ts" disabled aria-label="Play from [\d:]+">[\d:]+</button>', row, html)
    html = re.sub(r'max="[\d.]+" step="0.1"', f'max="{total:.1f}" step="0.1"', html)
    html = re.sub(r'(class="lr-time lr-dur" aria-hidden="true">)[\d:]+', rf"\g<1>{clock(total)}", html)
    html = re.sub(r'(16:01 · </span>)[\d:]+', rf"\g<1>{clock(total)}", html)
    html = re.sub(r'(\*\*Duration:\*\*</span> )[\d:]+', rf"\g<1>00:00:{int(total):02d}", html, count=1)  # the hero's file only
    html = re.sub(r'aria-valuetext="([\d:]+) of [\d:]+"', rf'aria-valuetext="\1 of {clock(total)}"', html)
    open(HTML, "w", encoding="utf-8").write(html)
    print(f"{OUT}: {total:.2f} s, {os.path.getsize(OUT) // 1024} KB")
    for (a, b), text in zip(spans, LINES):
        print(f"  {a:6.2f}-{b:6.2f}  {text}")


if __name__ == "__main__":
    main()
