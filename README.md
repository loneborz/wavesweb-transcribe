# Wavesweb Transcribe

*Voice in. Text out.* Native macOS speech-to-text, completely on-device.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/record-dark.png">
  <img src="docs/images/record-light.png" alt="Wavesweb Transcribe recording the microphone and Spotify at once: a live line for each source under Voice in. Text out., with the timer, one bookmark and Stop, and the library's pinned transcripts and folders in the sidebar." width="1151" height="755">
</picture>

- **On-device Whisper.** Whisper Large V3 Turbo runs on your Mac after a one-time model download in Settings. Apple's own on-device recognition is built in as well.
- **Mic and app audio together.** Record your microphone, one app's audio, or both, with a live line per source and bookmarks while you record.
- **Queue with a waveform.** Drop in audio or video; each file waits with a large waveform you can play and scrub before you choose its language.
- **Your own folders.** Pin, archive and file transcripts into folders that are real folders in Finder. No database, no import.
- **Markdown files you keep.** Every transcript is timestamped Markdown; click any line to play the recording from there.

## Download

Get it at [transcribe.wavesweb.nl](https://transcribe.wavesweb.nl/) or from the [latest release on GitHub](https://github.com/loneborz/wavesweb-transcribe/releases/latest). Needs macOS 26 or later on Apple silicon; the DMG is signed and notarized by Apple.

## Build from source

```bash
git clone https://github.com/loneborz/wavesweb-transcribe.git
cd wavesweb-transcribe
scripts/dev.sh run
```

Released under the [MIT License](LICENSE).
