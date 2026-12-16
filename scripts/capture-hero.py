#!/usr/bin/env python3
"""Shoots the website's hero captures: 4 steps x light and dark, from one demo library.

  scripts/capture-hero.py                       all 8, into website/assets/app/
  scripts/capture-hero.py read                  one step (record, review, read, note), light and dark
  scripts/capture-hero.py read light --out DIR  one capture, somewhere else
  scripts/capture-hero.py --readme              docs/images/hero-transcript.png, from the dark Read capture (opens no app)

The windows are the real Debug app, opened in a fixed state (LocalTranscriber/DemoScene.swift)
through scripts/dev.sh run. The demo library is rebuilt in build/hero-demo/ on every run: a
conversation spoken by two macOS voices, and a transcript whose times are measured from that
audio. Your own library is not opened and the Dev app's preferences are put back.

Needs a Retina display, cwebp (brew install webp), and Screen Recording permission for the
terminal. Keep the pointer off the window while it runs (about four minutes).
"""
import argparse, array, base64, hashlib, json, math, os, plistlib, random, shutil, struct, subprocess, sys, tempfile, time, wave
from datetime import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEMO = os.path.join(ROOT, "build", "hero-demo")
LIBRARY = os.path.join(DEMO, "Transcriptions")
DOMAIN = "nl.wavesweb.LocalTranscriberDev"
DEV_APP = os.path.expanduser("~/Applications/Wavesweb Transcribe Dev.app/Contents/MacOS/LocalTranscriberDev")
STEPS = ["record", "review", "read", "note"]
FILES = {"record": "hero-record", "review": "hero-review", "read": "hero-transcript", "note": "hero-note"}

# The window: the app's smallest width, and the least height at which every step is calm.
WIDTH, HEIGHT = 830, 520

# The story. "me" is the microphone, "them" the call in Safari.
TITLE, CREATED, LENGTH = "Project Kickoff", "2026-12-07T10:30:00+01:00", 140.3
BOOKMARK_AFTER = "That's a realistic timeline"   # ⌘B as this line ends; the answer follows at once
PLAYING = "That's a realistic timeline"          # where the playhead rests in Read and Note
QUERY = "timeline"
VOICES = {"me": ("Samantha", 152, 0.95), "them": ("Daniel", 156, 0.6)}
LINES = [
    ("me", "Alright, I think everyone is here, so let's get started."),
    ("me", "Today I'd like to agree on the scope, the timeline and the budget."),
    ("them", "Sounds good, because the new website has to be live before our spring campaign."),
    ("me", "And when does the campaign start?"),
    ("them", "On March 2, so that gives us about twelve weeks."),
    ("me", "That's a realistic timeline if we keep the first version small."),
    ("them", "Then let's start with five pages and move the online shop to phase two."),
    ("me", "In that case the timeline is simple: design in January and build in February."),
    ("them", "When do you need our texts and photos?"),
    ("me", "By January 8, so the design doesn't have to wait."),
    ("them", "Okay, Priya will collect everything and put it in a shared folder."),
    ("them", "Can we see something before the build starts?"),
    ("me", "Yes, you'll get two designs at the end of January, and we choose one together."),
    ("them", "Nice. I'd like our sales team to look at them as well."),
    ("me", "Good point. Let's plan an hour with them in the last week of January."),
    ("me", "Then the budget."),
    ("me", "We estimated eighteen thousand for phase one, including testing."),
    ("them", "That works, but I'd like to keep ten percent aside for surprises."),
    ("me", "Good idea. I'll put that in the proposal as a separate line."),
    ("them", "And what happens after the launch?"),
    ("me", "We stay available for a month to fix small things. That's included."),
    ("them", "Who is our contact person during the project?"),
    ("me", "That's me for the planning, and Tom for anything about the design."),
    ("them", "Could we also have a short check-in every week?"),
    ("me", "Let's do Tuesdays at ten, fifteen minutes."),
    ("them", "Tuesdays work for us. I'll invite Priya too."),
    ("me", "So, to recap. Five pages in phase one, live before March 2."),
    ("me", "You'll have the proposal and the planning by Thursday."),
    ("them", "And you'll have our texts and photos by January 8."),
    ("me", "Then I think we have a plan."),
    ("them", "Thank you, this was really helpful."),
    ("me", "Thanks everyone. Talk to you on Tuesday."),
]
NOTES = [("Decisions", ["Five pages in phase one", "Online shop in phase two", "Live before March 2", "10% of the budget in reserve"]),
         ("Follow-ups", ["Proposal by Thursday", "Texts and photos by January 8 (Priya)", "Designs to sales, end of January", "Check-in on Tuesdays at 10"])]

# (folder or None for Recent, title, created, seconds, pinned)
OTHERS = [
    # Pinned, and not in a folder: beside a folder's name the 190 pt sidebar cuts off the length.
    (None, "Client Interview — Maya", "2026-12-03T14:00:00+01:00", 3252, True),
    ("Interviews", "Portrait of a Baker", "2026-11-26T10:00:00+01:00", 2710, False),
    (None, "Morning Walk Notes", "2026-12-07T07:45:00+01:00", 252, False),
    ("Meetings", "Budget Review", "2026-12-02T09:00:00+01:00", 1930, False),
    ("Lectures", "Introduction to Economics", "2026-12-01T13:15:00+01:00", 4815, False),
    ("Voice Notes", "Ideas for the Weekend", "2026-11-28T18:20:00+01:00", 95, False),
]
ICONS = {"Meetings": ("person.2.fill", "wine"), "Interviews": ("quote.bubble.fill", "slate"),
         "Lectures": ("graduationcap.fill", "ochre"), "Voice Notes": ("mic.fill", "sage")}

ENGINE = "openai_whisper-large-v3-v20240930_turbo"
RATE, LEVEL_INTERVAL = 22050, 0.055


def run(*cmd, **kw):
    done = subprocess.run(cmd, capture_output=True, **kw)
    if done.returncode:
        sys.exit(f"{cmd[0]} failed: {str(done.stderr or done.stdout)[-2000:]}")
    return done.stdout


def swift(code, *args):
    return run("swift", "-", *args, input=code, text=True).strip()


def clock(seconds):
    s = int(seconds)
    return f"{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}"


def line_with(text):
    return next(i for i, (_, line) in enumerate(LINES) if line.startswith(text))


# --- the demo library -------------------------------------------------------

def speak():
    """The conversation as two tracks, and the sentences with their measured times."""
    clips = []
    varied = random.Random(7)   # nobody speaks every line equally loud
    with tempfile.TemporaryDirectory() as tmp:
        for i, (who, text) in enumerate(LINES):
            voice, pace, gain = VOICES[who]
            path = os.path.join(tmp, f"{i}.wav")
            run("say", "-v", voice, "-r", str(pace), "-o", path, f"--data-format=LEI16@{RATE}", text)
            with wave.open(path) as w:
                samples = array.array("h", w.readframes(w.getnframes()))
            heard = [k for k, v in enumerate(samples) if abs(v) > 200]
            gain *= varied.uniform(0.6, 1.0)
            clips.append(array.array("h", (int(v * gain) for v in samples[heard[0]:heard[-1]])))
    lead = 0.5
    # Some answers come at once, others after a thought; together they fill LENGTH.
    pauses = [varied.uniform(0.4, 1.6) for _ in clips]
    pauses[line_with(BOOKMARK_AFTER)] = 0.05
    pauses[-1] = 0
    gap = (LENGTH - 1.2 - lead - sum(map(len, clips)) / RATE) / sum(pauses)
    if not 0.25 <= gap <= 1.2:
        sys.exit(f"the conversation doesn't fit {LENGTH} s (pauses of {gap:.2f} s): change LENGTH, LINES or the pace")
    # Both rooms have a quiet tone of their own.
    tone = [int(varied.gauss(0, 330)) for _ in range(RATE * 5)]
    n = int(LENGTH * RATE)
    tracks = {who: array.array("h", (tone * (n // len(tone) + 1))[:n]) for who in VOICES}
    spans, at = [], lead
    for (who, _), clip, pause in zip(LINES, clips, pauses):
        first = int(at * RATE)
        tracks[who][first:first + len(clip)] = array.array("h", (
            max(-32768, min(32767, a + b)) for a, b in zip(tracks[who][first:first + len(clip)], clip)))
        spans.append((at, at + len(clip) / RATE))
        at += len(clip) / RATE + pause * gap
    return tracks, spans


def sentences(spans):
    """The review lines: one per sentence, a line's time shared by length."""
    out = []
    for (_, text), (start, end) in zip(LINES, spans):
        parts = [p.strip() for p in text.replace(". ", ".|").split("|")]
        at = start
        for part in parts:
            stop = at + (end - start) * len(part) / sum(map(len, parts))
            out.append((part, round(at, 2), round(stop, 2)))
            at = stop
    return out


def levels(tracks):
    """What the app's meters would read: the microphone also hears the call from the speakers."""
    n = int(LEVEL_INTERVAL * RATE)

    def meter(samples):
        values = []
        for k in range(0, len(samples) - n, n):
            rms = math.sqrt(sum(v * v for v in samples[k:k + n]) / n) / 32768
            values.append(round(min(max(1 + 20 * math.log10(rms) / 50, 0), 1), 3) if rms > 0 else 0)
        return values
    microphone = array.array("h", (int(a + b * 0.2) for a, b in zip(tracks["me"], tracks["them"])))
    return {"interval": LEVEL_INTERVAL, "microphone": meter(microphone), "app": meter(tracks["them"])}


def write(path, data):
    with open(path, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())


def entry(folder, title, created, seconds, lines, pinned=False):
    path = os.path.join(LIBRARY, *([folder] if folder else []), title)
    os.makedirs(path)
    created = datetime.fromisoformat(created)
    meta = {"schemaVersion": 1, "createdAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(created.timestamp()))}
    if pinned:
        meta["pinned"] = True
    write(os.path.join(path, "entry.json"), json.dumps(meta))
    if lines is None:
        return path
    body, minute = "", None
    for text, start, _ in lines:
        if int(start // 60) != minute:
            minute = int(start // 60)
            body += f"\n\n### {clock(start)}\n\n{text}"
        else:
            body += " " + text
    markdown = (f"# {title}\n\n**Source:** `{title}.m4a`  \n**Duration:** {clock(round(seconds))}  \n**Language:** en-US  \n"
                f"**Engine:** WhisperKit  \n**Transcriber:** {ENGINE}\n\n## Transcript{body}\n").encode()
    write(os.path.join(path, f"{title}.md"), markdown)
    sidecar = {
        "schemaVersion": 1, "markdown": {"fileName": f"{title}.md", "sha256": hashlib.sha256(markdown).hexdigest()},
        "engine": {"name": "WhisperKit", "transcriber": ENGINE}, "locale": "en-US", "durationSeconds": seconds,
        "timingGranularity": "segment",
        "results": [{"startSeconds": a, "endSeconds": b, "units": [{"text": t, "kind": "segment"}]} for t, a, b in lines]}
    write(os.path.join(path, f"{title}.timing.json"), json.dumps(sidecar))
    return path


def rtf():
    body = "\\par\n\\par\n".join(
        "\\b " + head + "\\b0\\par\n" + "\\par\n".join("\\bullet  " + item for item in items) for head, items in NOTES)
    return "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 " + body + "}"


def build_library():
    """Returns a function that puts Project Kickoff in the state a step needs, and its moments."""
    shutil.rmtree(DEMO, ignore_errors=True)
    os.makedirs(LIBRARY)
    tracks, spans = speak()
    mix = array.array("h", (max(-32768, min(32767, a + b)) for a, b in zip(tracks["me"], tracks["them"])))
    recording = os.path.join(DEMO, "recording.wav")
    with wave.open(recording, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(mix.tobytes())
    audio = os.path.join(DEMO, "recording.m4a")
    run("afconvert", "-f", "m4af", "-d", "aac", "-b", "64000", recording, audio)
    write(os.path.join(LIBRARY, ".levels.json"), json.dumps(levels(tracks)))
    for folder, title, created, seconds, pinned in OTHERS:
        entry(folder, title, created, seconds, [("Okay, let's begin.", 0.4, 2.0)], pinned)

    lines = sentences(spans)
    marked = spans[line_with(BOOKMARK_AFTER)]
    bookmark = int((marked[1] - 0.1) * 1000)

    def prepare(step):
        shutil.rmtree(os.path.join(LIBRARY, "Meetings", TITLE), ignore_errors=True)
        if step == "record":
            return
        path = entry("Meetings", TITLE, CREATED, LENGTH, None if step == "review" else lines)
        shutil.copy(audio, os.path.join(path, f"{TITLE}.m4a"))
        write(os.path.join(path, "bookmarks.json"), json.dumps({
            "schemaVersion": 1, "recordingID": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
            "bookmarks": [{"number": 1, "milliseconds": bookmark}]}))
        if step != "review":
            write(os.path.join(path, "notes.rtf"), rtf())
    # The live lines show the last 2.6 seconds: half of it the end of one line, half the answer.
    moments = {"bookmark": bookmark, "recording": spans[line_with(BOOKMARK_AFTER) + 1][0] + 1.25,
               "playhead": spans[line_with(PLAYING)][0] + 1.0}
    for text, start, end in lines:
        print(f"  {start:6.2f}-{end:6.2f}  {text}")
    print("  moments:", {k: round(v, 2) for k, v in moments.items()})
    return prepare, moments


# --- the app ------------------------------------------------------------------

def data_argument(data):
    return "<" + data.hex() + ">"


def launch(step, look, moments, library_bookmark, since):
    icons = {"byLibrary": {LIBRARY: {name: {"glyph": {"symbol": {"_0": s}}, "tint": t} for name, (s, t) in ICONS.items()}}}
    folders = {name: os.path.join(LIBRARY, name) for name in ICONS}
    opened = ["Meetings"] if step in ("read", "note") else []
    quoted = lambda names: "(" + ",".join(f'"{folders[n]}"' for n in names) + ")"
    arguments = {
        "demoScene": step, "demoLibrary": data_argument(library_bookmark), "demoTitle": TITLE, "demoHeight": HEIGHT,
        "demoSince": since, "demoBookmark": moments["bookmark"], "demoPlayhead": moments["playhead"],
        "demoQuery": QUERY if step == "read" else "",
        # Ordinary preferences, for this launch only.
        "appearance": look, "transcriptionEngine": "whisper", "showsLiveWaveform": "YES", "reviewTextSize": "medium",
        "reviewShowsLineTimestamps": "YES", "reviewShowsNotes": "YES" if step == "note" else "NO",
        "folderIcons": data_argument(json.dumps(icons).encode()),
        "sidebarExpandedFolders": quoted(opened), "sidebarCollapsedFolders": quoted([n for n in folders if n not in opened]),
        "AppleLocale": "en_GB", "AppleLanguages": "(en)", "AppleShowScrollBars": "WhenScrolling",
        "ApplePersistenceIgnoreState": "YES",
    }
    flat = [part for key, value in arguments.items() for part in (f"-{key}", str(value))]
    run(os.path.join(ROOT, "scripts", "dev.sh"), "run", *flat)


WINDOWS = """
import CoreGraphics
import Foundation
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in all where "\\(w[kCGWindowOwnerPID as String]!)" == CommandLine.arguments.last && w[kCGWindowLayer as String] as? Int == 0 {
    let b = w[kCGWindowBounds as String] as! [String: Double]
    print(w[kCGWindowNumber as String]!, Int(b["Width"]!), Int(b["Height"]!))
}
"""
BOOKMARK = """
import Foundation
print(try URL(fileURLWithPath: CommandLine.arguments.last!).bookmarkData().base64EncodedString())
"""


# The README's image: one capture, pixel for pixel, on the website's hero background.
README_HERO = """
import AppKit
let paths = CommandLine.arguments.suffix(2).map { URL(fileURLWithPath: $0) }
let source = CGImageSourceCreateWithURL(paths[0] as CFURL, nil)!
let window = CGImageSourceCreateImageAtIndex(source, 0, nil)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
let padding = 140
let canvas = CGRect(x: 0, y: 0, width: window.width + 2 * padding, height: window.height + 2 * padding)
let frame = CGRect(x: padding, y: padding, width: window.width, height: window.height)
let c = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// styles.css: --card-line as the hairline, --paper-deep inside it. The corners stay transparent.
c.addPath(rounded(canvas, 40)); c.setFillColor(color(0xd4c9bd)); c.fillPath()
c.addPath(rounded(canvas.insetBy(dx: 2, dy: 2), 38)); c.setFillColor(color(0xe8e2d9)); c.fillPath()
// The shadows fall from a shape just inside the window, so its own corners stay clean.
for (y, blur, alpha) in [(-4, 12, 0.14), (-28, 80, 0.34)] as [(CGFloat, CGFloat, CGFloat)] {
    c.setShadow(offset: CGSize(width: 0, height: y), blur: blur, color: color(0x2d2023, alpha))
    c.addPath(rounded(frame.insetBy(dx: 2, dy: 2), 36)); c.setFillColor(color(0x171214)); c.fillPath()
}
c.setShadow(offset: .zero, blur: 0, color: nil)
c.interpolationQuality = .none
c.draw(window, in: frame)
let png = CGImageDestinationCreateWithURL(paths[1] as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(png, c.makeImage()!, nil)
if !CGImageDestinationFinalize(png) { fatalError("could not write the PNG") }
"""


def dev_pids():
    found = subprocess.run(["pgrep", "-x", "LocalTranscriberDev"], capture_output=True, text=True).stdout.split()
    return [p for p in found if subprocess.run(["ps", "-o", "comm=", "-p", p], capture_output=True, text=True).stdout.strip() == DEV_APP]


def shoot(path):
    pid, = dev_pids()
    for _ in range(5):   # macOS may still be zooming the window open
        windows = [line.split() for line in swift(WINDOWS, pid).splitlines()]
        if len(windows) == 1 and windows[0][1:] == [str(WIDTH), str(HEIGHT)]:
            break
        time.sleep(1)
    else:
        sys.exit(f"expected one window of {WIDTH} x {HEIGHT} points, found {windows}")
    return lambda: run("screencapture", "-x", "-o", "-l", windows[0][0], path)


def size(png):
    with open(png, "rb") as f:
        return struct.unpack(">II", f.read(24)[16:])


def in_front():
    return b"nl.wavesweb.LocalTranscriberDev" in run("lsappinfo", "info", "-only", "bundleid", run("lsappinfo", "front").strip())


def capture(step, look, moments, library_bookmark, path, tries=3):
    # The clock is set so that the moment to show comes a little after the window opened.
    since = 0
    if step == "record":
        since = time.time() + 30 - moments["recording"]
    launch(step, look, moments, library_bookmark, since)
    time.sleep(3)   # layout, audio, peaks
    take = shoot(path)
    if step == "record":
        wait = since + moments["recording"] - time.time()
        if wait < 0:
            return capture(step, look, moments, library_bookmark, path, tries)   # a slow first build
        time.sleep(wait)
    active = in_front()
    take()
    if not (active and in_front()):   # an inactive window is grey
        if tries == 1:
            sys.exit("another app keeps coming to the front; leave the Mac alone while this runs")
        return capture(step, look, moments, library_bookmark, path, tries - 1)
    if size(path) != (2 * WIDTH, 2 * HEIGHT):
        sys.exit(f"{path} is {size(path)} pixels, not {2 * WIDTH} x {2 * HEIGHT}: is there a Retina display?")
    # From the display's own profile to the one every browser assumes.
    run("sips", "--matchTo", "/System/Library/ColorSync/Profiles/sRGB Profile.icc", path)


# --- main ---------------------------------------------------------------------

def restore(saved):
    """Puts the Dev app's preferences back as they were, and opens it as usual."""
    for pid in dev_pids():
        os.kill(int(pid), 15)
    time.sleep(2)
    before = plistlib.loads(saved)
    now = plistlib.loads(run("defaults", "export", DOMAIN, "-"))
    for key in now.keys() - before.keys():
        run("defaults", "delete", DOMAIN, key)
    if now != before:
        run("defaults", "import", DOMAIN, "-", input=saved)
    left = plistlib.loads(run("defaults", "export", DOMAIN, "-"))
    print("preferences:", "as before" if left == before else f"NOT restored, backup in {DEMO}/preferences.plist")
    run(os.path.join(ROOT, "scripts", "dev.sh"), "run")


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("step", nargs="?", choices=STEPS)
    options.add_argument("look", nargs="?", choices=["light", "dark"])
    options.add_argument("--out", default=None, help="another folder for the images")
    options.add_argument("--readme", action="store_true", help="the README's image instead, from the website's dark Read capture")
    o = options.parse_args()
    if o.readme:
        final = os.path.join(o.out or os.path.join(ROOT, "docs", "images"), "hero-transcript.png")
        swift(README_HERO, os.path.join(ROOT, "website", "assets", "app", "hero-transcript-dark.webp"), final)
        print(f"{final}: {size(final)[0]} x {size(final)[1]}, {os.path.getsize(final) / 1024:.0f} KB")
        return
    if not shutil.which("cwebp"):
        sys.exit("cwebp is missing: brew install webp")
    # A Dev app at work holds the Mac awake with one of these reasons (Recorder, BatchQueue).
    awake = run("pmset", "-g", "assertions", text=True)
    if any(f"pid {p}(" in line and ("Recording" in line or "Transcribing" in line) for p in dev_pids() for line in awake.splitlines()):
        sys.exit("the Dev app is recording or transcribing: try again when it is done")

    steps = [o.step] if o.step else STEPS
    out = o.out or os.path.join(ROOT, "website", "assets", "app")
    os.makedirs(out, exist_ok=True)
    print("Building the demo library")
    prepare, moments = build_library()
    library_bookmark = base64.b64decode(swift(BOOKMARK, LIBRARY))
    saved = run("defaults", "export", DOMAIN, "-")
    write(os.path.join(DEMO, "preferences.plist"), saved)
    try:
        for step in steps:
            for look in [o.look] if o.look else ["light", "dark"]:
                prepare(step)
                png = os.path.join(DEMO, f"{FILES[step]}-{look}.png")
                capture(step, look, moments, library_bookmark, png)
                final = os.path.join(out, f"{FILES[step]}-{look}.webp")
                run("cwebp", "-quiet", "-lossless", "-z", "9", "-metadata", "none", png, "-o", final)
                print(f"{final}: {size(png)[0]} x {size(png)[1]}, {os.path.getsize(final) / 1024:.0f} KB"
                      f" (PNG {os.path.getsize(png) / 1024:.0f} KB)", flush=True)
    finally:
        restore(saved)


if __name__ == "__main__":
    main()
