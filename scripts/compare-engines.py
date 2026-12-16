#!/usr/bin/env python3
"""Measures long recordings and transcriptions from outside the app (LTR-34, LTR-80).

  compare-engines.py compare WHISPER.timing.json APPLE.timing.json AUDIO.m4a
      Where one engine has speech and the other has none, where there is sound but
      neither has text, and where the last word ends against the audio's length.
  compare-engines.py memory [--log FILE.csv]
      Run beside a recording or transcription in Wavesweb Transcribe Dev; Ctrl-C stops
      it and prints the peaks.
  compare-engines.py test

Prints times, word counts and levels only, never transcript text. Needs nothing but
Python 3 and macOS (afconvert, footprint, ps, lsof).
"""
import argparse, array, json, math, os, subprocess, sys, tempfile, time, wave

STEP = 0.1  # seconds per level measurement


def clock(seconds):
    s = max(0, int(round(seconds)))
    return f"{s // 3600}:{s // 60 % 60:02}:{s % 60:02}"


# ---- compare

def load(path):
    """The sidecar and its words as (start, end) in seconds, in time order."""
    with open(path, encoding="utf-8") as f:
        sidecar = json.load(f)
    words = []
    for result in sidecar["results"]:
        for unit in result["units"]:
            if unit["kind"] == "punctuation" or not unit["text"].strip():
                continue
            start = unit.get("startSeconds", result.get("startSeconds"))
            end = unit.get("endSeconds", result.get("endSeconds"))
            if start is None or end is None or end < start:
                continue
            # A word that an engine stretches over a pause must not hide that pause.
            words.append((start, min(end, start + 2) if unit["kind"] == "word" else end))
    return sidecar, sorted(words)


def holes(words, length, shortest):
    """Stretches of at least `shortest` seconds without a word, the start and end included."""
    found, last = [], 0.0
    for start, end in words:
        if start - last >= shortest:
            found.append((last, start))
        last = max(last, end)
    if length - last >= shortest:
        found.append((last, length))
    return found


def inside(words, start, end):
    return [w for w in words if start <= (w[0] + w[1]) / 2 < end]


def overlaps(a, b, shortest):
    both = ((max(x[0], y[0]), min(x[1], y[1])) for x in a for y in b)
    return [(s, e) for s, e in both if e - s >= shortest]


def levels(audio):
    """Peak level in dBFS per STEP, and the length in seconds."""
    with tempfile.TemporaryDirectory() as folder:
        wav = os.path.join(folder, "audio.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@8000", "-c", "1", audio, wav], check=True)
        with wave.open(wav) as f:
            size, result = int(f.getframerate() * STEP), []
            length = f.getnframes() / f.getframerate()
            while True:
                data = array.array("h", f.readframes(size))
                if not data:
                    return result, length
                peak = max(max(data), -min(data))
                result.append(20 * math.log10(peak / 32768) if peak else -90.0)


def loud_share(level, threshold, start, end):
    part = level[int(start / STEP):max(int(end / STEP), int(start / STEP) + 1)]
    return sum(x >= threshold for x in part) / len(part) if part else 0.0


def compare(args):
    (first, a), (second, b) = load(args.whisper), load(args.apple)
    names = [first["engine"]["transcriber"], second["engine"]["transcriber"]]
    level, length = levels(args.audio)
    # Sound: clearly above the quietest tenth of the recording.
    quiet = sorted(level)[len(level) // 10] if level else -90.0
    threshold = args.level if args.level is not None else min(-20.0, max(-50.0, quiet + 10))
    if names[0] == names[1]:
        print(f"WARNING: both files are from {names[0]}.")
    for name, sidecar in zip(names, (first, second)):
        if abs((sidecar.get("durationSeconds") or length) - length) > 1:
            print(f"WARNING: {name} was made from audio of {clock(sidecar['durationSeconds'])}, not {clock(length)}.")

    loud = [i for i, x in enumerate(level) if x >= threshold]
    print(f"Audio {clock(length)} ({length:.2f} s); sound is {threshold:.0f} dBFS or louder, the last at {clock((loud[-1] + 1) * STEP) if loud else '-'}")
    print("\nEND OF THE LAST WORD")
    for name, words in zip(names, (a, b)):
        end = max((e for _, e in words), default=0)
        print(f"  {name:<26}{clock(end)}  {length - end:8.2f} s before the end   {len(words)} words")

    gaps = [holes(w, length, args.gap) for w in (a, b)]
    total = 0
    for me, other in ((0, 1), (1, 0)):
        rows = []
        for start, end in gaps[me]:
            missed = inside((a, b)[other], start, end)
            if len(missed) >= args.words:
                rows.append((missed[0][0], missed[-1][1], len(missed)))
        total += len(rows)
        print(f"\n{names[me]} HAS NOTHING, {names[other]} HAS SPEECH: {len(rows)} stretches, {sum(e - s for s, e, _ in rows):.0f} s")
        for start, end, count in rows:
            print(f"  {clock(start)} - {clock(end)}  {end - start:6.1f} s  {count:4} words  sound {loud_share(level, threshold, start, end):4.0%}")

    neither = [(s, e) for s, e in overlaps(*gaps, args.gap) if loud_share(level, threshold, s, e) >= 0.3]
    print(f"\nSOUND, BUT NEITHER HAS TEXT: {len(neither)} stretches (speech, music or noise)")
    for start, end in neither:
        print(f"  {clock(start)} - {clock(end)}  {end - start:6.1f} s  sound {loud_share(level, threshold, start, end):4.0%}")
    print("\nListen to each stretch: an engine can also invent words.")
    return total, len(neither)


# ---- memory

def output(*command):
    return subprocess.run(command, capture_output=True, text=True).stdout


def megabytes(text):
    value, unit = text.split()[:2]
    return float(value) * {"B": 1 / 1048576, "KB": 1 / 1024, "MB": 1, "GB": 1024}[unit]


def memory(args):
    pids = output("pgrep", "-x", "LocalTranscriberDev").split()
    if len(pids) != 1:
        sys.exit("Open Wavesweb Transcribe Dev first (exactly one).")
    log = open(args.log, "a", encoding="utf-8") if args.log else None
    if log and log.tell() == 0:
        log.write("time,app_mb,apple_speech_mb,capture_mb\n")
    peaks, began = [0.0, 0.0, 0.0], time.time()
    print("Measuring every 2 s. Ctrl-C stops.")
    try:
        while True:
            app = [l.split(":")[1].strip() for l in output("footprint", "-p", pids[0]).splitlines() if l.strip().startswith("phys_footprint:")]
            if not app:
                print("The app has quit.")
                break
            # Apple Speech works in a system process, not in the app.
            daemon = max((int(l.split(None, 1)[0]) / 1024 for l in output("ps", "-axo", "rss=,comm=").splitlines()
                          if l.endswith("/localspeechrecognition")), default=0)
            size, capture = 0, 0.0
            for line in output("lsof", "-p", pids[0], "-Fsn").splitlines():
                if line[0] == "f":
                    size = 0
                elif line[0] == "s":
                    size = int(line[1:])
                elif line[0] == "n" and "/LocalTranscriber-recording/" in line:
                    capture = max(capture, size / 1048576)
            now = [megabytes(app[0]), daemon, capture]
            peaks = [max(p, n) for p, n in zip(peaks, now)]
            if log:
                log.write(time.strftime("%Y-%m-%d %H:%M:%S") + "".join(f",{n:.1f}" for n in now) + "\n")
                log.flush()
            time.sleep(2)
    except KeyboardInterrupt:
        pass
    print(f"\nMeasured {clock(time.time() - began)}. Peaks: app {peaks[0]:.0f} MB, Apple Speech process {peaks[1]:.0f} MB, capture on disk {peaks[2]:.0f} MB")


# ---- test

def test(_):
    """60 s: a tone at 0-20, 30-40 and 45-55 s. Whisper misses 10-20, both miss 45-55."""
    with tempfile.TemporaryDirectory() as folder:
        def path(name): return os.path.join(folder, name)
        with wave.open(path("a.wav"), "w") as f:
            f.setnchannels(1), f.setsampwidth(2), f.setframerate(8000)
            on = lambda t: t < 20 or 30 <= t < 40 or 45 <= t < 55
            f.writeframes(array.array("h", (int(9000 * math.sin(i)) if on(i / 8000) else 0 for i in range(480000))).tobytes())

        def sidecar(name, engine, ranges):
            units = [{"text": " SECRET", "kind": "word", "startSeconds": s + i / 2, "endSeconds": s + i / 2 + .4}
                     for s, e in ranges for i in range((e - s) * 2)]
            units.append({"text": ".", "kind": "punctuation", "startSeconds": 59, "endSeconds": 59})
            with open(path(name), "w") as f:
                json.dump({"engine": {"name": engine, "transcriber": engine}, "durationSeconds": 60, "results": [{"units": units}]}, f)
        sidecar("w.json", "Whisper", [(0, 10), (30, 40)])
        sidecar("p.json", "Apple", [(0, 20), (30, 40)])
        _, words = load(path("w.json"))
        assert [(round(s), round(e)) for s, e in holes(words, 60, 3)] == [(10, 30), (40, 60)]
        printed, stdout = path("out"), sys.stdout
        with open(printed, "w") as sys.stdout:
            found = compare(argparse.Namespace(whisper=path("w.json"), apple=path("p.json"), audio=path("a.wav"), gap=3, words=3, level=None))
        sys.stdout = stdout
        text = open(printed).read()
        assert found == (1, 1), text
        assert "0:00:10 - 0:00:20" in text and "0:00:40 - 0:01:00" in text and "SECRET" not in text, text
        assert megabytes("2 GB") == 2048 and megabytes("512 KB") == 0.5
    print("ok")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    c = commands.add_parser("compare")
    c.add_argument("whisper"), c.add_argument("apple"), c.add_argument("audio")
    c.add_argument("--gap", type=float, default=3, help="shortest stretch without words, in seconds (3)")
    c.add_argument("--words", type=int, default=3, help="fewest words the other engine must have there (3)")
    c.add_argument("--level", type=float, help="dBFS from which audio counts as sound (measured by default)")
    c.set_defaults(run=compare)
    m = commands.add_parser("memory")
    m.add_argument("--log", help="also append every measurement to this CSV file")
    m.set_defaults(run=memory)
    commands.add_parser("test").set_defaults(run=test)
    arguments = parser.parse_args()
    arguments.run(arguments)
