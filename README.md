# Wavesweb Transcribe

*Voice in. Text out.* Native macOS speech-to-text, completely on-device.

[Website](https://transcribe.wavesweb.nl) · [Use cases](https://transcribe.wavesweb.nl/use-cases/) · [Journal](https://transcribe.wavesweb.nl/journal/) · [Download](https://github.com/loneborz/wavesweb-transcribe/releases/latest)

<img src="docs/images/hero-transcript.png" alt="The transcript of Project Kickoff in Wavesweb Transcribe: a player, a search for timeline with 3 matches highlighted, timestamped lines with the one at 0:22 playing, bookmark 1 at 0:25 between the lines, and the library's pinned transcripts and folders in the sidebar." width="970">

- **On-device Whisper.** Whisper Large V3 Turbo runs on your Mac after a one-time model download in Settings. Apple's own on-device recognition is built in as well.
- **Mic and app audio together.** Record your microphone, one app's audio, or both, with a live line per source and bookmarks while you record.
- **Queue with a waveform.** Drop in audio or video; each file waits with a large waveform you can play and scrub before you choose its language.
- **Your own folders.** Pin, archive and file transcripts into folders that are real folders in Finder. No database, no import.
- **Markdown files you keep.** Every transcript is timestamped Markdown; click any line to play the recording from there.

## Download

Get it at [transcribe.wavesweb.nl](https://transcribe.wavesweb.nl/) or from the [latest release on GitHub](https://github.com/loneborz/wavesweb-transcribe/releases/latest). Needs macOS 26 or later on Apple silicon (no Intel or universal build). The DMG and the app are signed with Developer ID and notarized by Apple: open the DMG, drag the app to Applications and open it from there.

`WaveswebTranscribe-0.11.0.dmg`, 2.6 MB, SHA-256 `da323d025c7915eac5ba3182c98c2f8afce1a78b7b6ec3a17949a906bae716f9`.

## Your files

Every transcript gets a folder of its own inside the output folder you choose (shown in the sidebar footer):

```text
Meetings/
  Weekly Product Review/
    Weekly Product Review.md           the transcript
    Weekly Product Review.m4a          the recording (recordings only)
    Weekly Product Review.timing.json  the recognizer's timing, for playback
    entry.json                         created, pinned, archived
    bookmarks.json                     your bookmarks (recordings with bookmarks only)
    notes.rtf                          your own notes (only if you write any)
```

- The Markdown is ordered by audio time and grouped by minute. Its header names the source, duration, language, and the engine and model that wrote it. The app does not summarize, index, rewrite or clean up what was said.
- Settings can start new transcripts with a YAML block for Obsidian and other Markdown tools. It is off by default. Copy puts the whole Markdown on the clipboard without that block.
- Existing files are never overwritten. A taken name becomes `Name 2`.
- The library is a scan of the output folder and the folders directly inside it. Nothing is imported and no database is created; your own folders are real folders in Finder.
- When the recording is saved beside its transcript, Review shows a player: click a timestamp or any timed line to play from there, and the current line follows playback.

## Network

Recording, transcription, audio extraction from video and playback all happen on your Mac. The app goes online for one thing: the Whisper model (about 1.6 GB), downloaded once from Hugging Face when you click Download in Settings, with every file checked against a pinned SHA-256. If you use Apple's engine, macOS manages its language assets.

## Known limits

- Timing follows the recognizer and is not guaranteed to be exact. Whisper can now and then drop casing or punctuation for a stretch.
- Long files work, but multi-hour transcription has not been validated in the app yet.
- Closing or quitting asks before it ends a recording. After a crash or force quit, the recording is recovered at the next launch; up to its last ten seconds can be lost.

Found another one, or have an idea? Email [info@wavesweb.nl](mailto:info@wavesweb.nl) or [open an issue](https://github.com/loneborz/wavesweb-transcribe/issues).

## Build from source

```bash
git clone https://github.com/loneborz/wavesweb-transcribe.git
cd wavesweb-transcribe
swift test
```

This runs the tests and needs no signing. To build the app, open `LocalTranscriber.xcodeproj` in Xcode and replace the Wavesweb team with your own under Signing & Capabilities (you need an Apple Development certificate). Then `scripts/dev.sh run` builds and opens Wavesweb Transcribe Dev.

Released under the [MIT License](LICENSE). Wavesweb Transcribe is a free, independent Wavesweb Labs project, maintained without guaranteed support or a fixed release schedule. Issues and ideas are welcome; new features are considered when they fit the product's scope.
