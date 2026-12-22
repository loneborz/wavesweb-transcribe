# Wavesweb Transcribe

*Voice in. Text out.* Local transcription for Mac.

For client calls, interviews and coaching sessions that should stay private. Record any conversation on your Mac or drop in a media file, and get clean, searchable text in your own folders. Nothing is uploaded.

[Website](https://transcribe.wavesweb.nl) · [Use cases](https://transcribe.wavesweb.nl/use-cases/) · [Journal](https://transcribe.wavesweb.nl/journal/) · [Download](https://github.com/loneborz/wavesweb-transcribe/releases/latest)

<img src="docs/images/hero-transcript.png" alt="The transcript of Project Kickoff in Wavesweb Transcribe: a player, a search for timeline with 3 matches highlighted, timestamped lines with the one at 0:22 playing, bookmark 1 at 0:25 between the lines, and the library's pinned transcripts and folders in the sidebar." width="972">

- **Your choice of engine, all on your Mac.** We recommend Cohere Transcribe 2 for accuracy, especially in Dutch and in long conversations: the full 2B model, or 450M Nano. Whisper Large V3 Turbo covers all 17 languages and messy audio. Both are a one-time download in Settings. Apple Speech is the built-in default and works right away, with no model to download.
- **17 languages.** You choose one per file. Cohere supports 14 (not Russian, Swedish or Turkish), Whisper all 17, and Apple Speech the ones your macOS offers.
- **Mic and app audio together.** Record your microphone, one app's audio, or both, with a live line per source and bookmarks while you record.
- **Live.** Speak into your microphone and read along. Stop saves the text as the transcript, with its audio. Live always uses Apple Speech, which can miss words, especially in Dutch; Re-transcribe runs the recording again with another engine.
- **Queue with a waveform.** Drop in audio or video; each file waits with a large waveform you can play and scrub before you choose its language.
- **Your own folders.** Pin, archive and file transcripts into folders that are real folders in Finder, all from the sidebar. No database, no import.
- **Names that say something.** A new Dutch or English recording you didn't name gets a short title from Apple's on-device model, if Apple Intelligence is on. One switch in Settings turns it off.
- **Once more, with another engine.** Re-transcribe runs a saved recording again with another engine or language. Title, audio, notes and bookmarks stay.
- **Markdown files you keep.** Every transcript is timestamped Markdown; click any line to play the recording from there.

## Download

Get it at [transcribe.wavesweb.nl](https://transcribe.wavesweb.nl/) or from the [latest release on GitHub](https://github.com/loneborz/wavesweb-transcribe/releases/latest). Needs macOS 26 or later on Apple silicon (no Intel or universal build). The DMG and the app are signed with Developer ID and notarized by Apple: open the DMG, drag the app to Applications and open it from there.

`WaveswebTranscribe-0.12.0.dmg`, 4.3 MB, SHA-256 `4280dadc96eac8f82863da2e7c0dfca468e96eaeb1817211e1b8f9bf7cb6b20e`.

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

- The Markdown is ordered by audio time and grouped by minute. Its header names the source, duration, language, and the engine and model that wrote it. The app does not summarize, index, rewrite or clean up what was said. An automatic title renames the files, never the text in them.
- Settings can start new transcripts with a YAML block for Obsidian and other Markdown tools. It is off by default. Copy puts the whole Markdown on the clipboard without that block, followed by your bookmarks and notes if there are any.
- Existing files are never overwritten: a taken name becomes `Name 2`. The one exception is Re-transcribe, when you ask for it: the new transcript takes the place of the old one, which goes to the Trash first.
- The library is a scan of the output folder and the folders directly inside it. Nothing is imported and no database is created; your own folders are real folders in Finder.
- When the recording is saved beside its transcript, Review shows a player: click a timestamp or any timed line to play from there, and the current line follows playback.

## Network

Recording, transcription, audio extraction from video and playback all happen on your Mac. The app goes online for one thing: a speech model, downloaded once from Hugging Face when you click Download in Settings, with every file checked against a pinned SHA-256. Cohere Transcribe 2 is about 2.2 GB, Nano 0.9 GB and Whisper 1.6 GB. For Apple Speech, macOS manages the language files.

## Known limits

- Timing follows the recognizer and is not guaranteed to be exact. Whisper can now and then drop casing or punctuation for a stretch.
- Cohere Transcribe 2 needs a lot of memory. On a Mac with 16 GB or less, choose Nano.
- Live listens to the microphone only, not to an app.
- Recordings of several hours have not been proven yet, so test one first.
- Apple Speech can miss words in Dutch conversations. Cohere Transcribe 2 is the better choice there.
- Closing or quitting asks before it ends a recording. After a crash or force quit, the recording is recovered at the next launch; up to its last ten seconds can be lost.

Found another one, or have an idea? Email [info@wavesweb.nl](mailto:info@wavesweb.nl) or [open an issue](https://github.com/loneborz/wavesweb-transcribe/issues).

## Build from source

```bash
git clone https://github.com/loneborz/wavesweb-transcribe.git
cd wavesweb-transcribe
swift test
```

This runs the tests and needs no signing. To build the app, open `LocalTranscriber.xcodeproj` in Xcode and replace the Wavesweb team with your own under Signing & Capabilities (you need an Apple Development certificate). Then `scripts/dev.sh run` builds and opens Wavesweb Transcribe Dev.

Released under the [MIT License](LICENSE). Wavesweb builds and maintains the app independently. If something doesn't work, email [info@wavesweb.nl](mailto:info@wavesweb.nl). Issues and ideas are welcome; new features are considered when they fit the product's scope.
