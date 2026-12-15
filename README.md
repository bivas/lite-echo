<p align="center"><img src="docs/screenshots/main-professional.png" alt="LiteEcho main window: a queue of recordings being transcribed, with language and speaker options in the sidebar" width="860"></p>

# LiteEcho

**Local transcription with speaker labels for macOS.** Drop in a recording, or record one in the
app, and get a clean,
browser-ready HTML transcript showing who said what. It uses Whisper large-v3-turbo for speech and
pyannote community-1 for speakers, and runs entirely on your Mac.

- A native SwiftUI app with a queue, progress per stage, a menu bar item and notifications
- Record from the app or the menu bar: microphone, computer audio, or both, transcribed when you stop
- A `liteecho` command-line tool, using the same engine and the same models
- 100 languages with auto-detect, and tuned prompts for 66 of them
- Speaker presets (Solo, Conversation, Meeting) or an exact count or range
- Import straight from Apple's Voice Memos, with titles, dates and folders, and optional auto-import
- Five themes; transcripts open in your default browser

## Screenshots

| | |
|---|---|
| ![Main window, Cyberpunk theme](docs/screenshots/main-cyberpunk.png) | ![Main window, Lite Lime theme](docs/screenshots/main-lime.png) |
| ![Main window, Echo Mint theme](docs/screenshots/main-mint.png) | ![Main window, Paper Studio theme](docs/screenshots/main-paper.png) |
| ![Preferences: Appearance](docs/screenshots/preferences-appearance.png) | ![Preferences: Models](docs/screenshots/preferences-models.png) |
| ![Preferences: command-line tool](docs/screenshots/preferences-cli.png) | ![Menu bar panel](docs/screenshots/menubar-panel.png) |
| ![Recording in progress](docs/screenshots/recording-professional.png) | ![Recording in progress, Cyberpunk theme](docs/screenshots/recording-cyberpunk.png) |
| ![Preferences: Recording](docs/screenshots/preferences-recording.png) | ![Menu bar panel while recording](docs/screenshots/menubar-recording.png) |

![First run: setting up the models](docs/screenshots/setup-models.png)

## Requirements

- macOS 14+ on Apple Silicon (arm64)
- About 1.6 GB of models: Whisper large-v3-turbo, and pyannote community-1 for speakers

## Install

1. Download `LiteEcho-<version>.dmg` from the latest [release](../../releases).
2. Open it and drag **LiteEcho** onto **Applications**.
3. Open LiteEcho. If the build isn't notarized, macOS blocks the first open:
   - On macOS 15 and later, go to System Settings › Privacy & Security and click **Open Anyway**
     next to "LiteEcho was blocked".
   - On macOS 14, right-click the app and choose **Open**.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/LiteEcho.app`
4. First-run setup installs the engine and sets up the two models.

Each release also has a `.zip` of the app and a `.sha256` checksum for each download.

## Using the app

**First launch:** the app asks before installing its engine (about 1 GB, once) into
`~/Library/Application Support/LiteEcho/engine`. It builds the engine from the pinned requirements and
the wheel bundled in the app. Then, for each model, you choose:

- download it into LiteEcho's folder, or
- point at a folder you already have. Every file is checksum-verified before it is used.

**Using it:**

- **Language:** a searchable list of all 100 Whisper languages, with Auto-detect and your two most
  recent picks one click away. Languages marked *Tuned* come with a LiteEcho prompt for punctuation
  and style.
- **Speakers:** Auto, Solo (1), Conversation (2) or Meeting (3–8). *Custom number…* gives an exact
  count or a range.
- **Results:** transcripts are saved as HTML next to the audio, or in a folder you choose, and open in
  your default browser. To rename speakers, use *Rename Speakers…* in the context menu of a finished
  row.
- **Recording:** click **Start a new recording** beside the drop zone (the menu under it picks the
  source), press **Record** in the toolbar, choose *Start Recording* in the File menu, or start it
  from the menu bar. While it runs, a card with the timer, a live level meter, **Pause**,
  **Discard** and **Stop** takes the place of the drop zone, and the menu bar icon becomes a wave in
  your theme's colours with the elapsed time.
  - **What it records:** the microphone by default. In Preferences › Recording you can switch to
    computer audio (all apps, or one app such as Zoom) or **Both**, which mixes your voice and the
    computer's sound into one file. The menu bar also has a *Record from* choice.
  - **Permissions:** macOS asks for Microphone access the first time. Computer audio needs a separate
    approval in System Settings › Privacy & Security › Screen & System Audio Recording; on a managed
    Mac an administrator may have to allow it. After allowing it, quit and reopen LiteEcho.
  - **Where it's saved:** `~/Documents/LiteEcho Recordings` as M4A by default, named
    `Recording 2026-12-08 14.32`. You can pick another folder, a date-only name, or WAV. An existing
    file is never overwritten.
  - **When it stops:** by default the recording joins the queue and is transcribed. Choose *Wait for
    me* instead and it waits on hold, with **Transcribe** and discard buttons, and a notification you
    can start it from.
  - **Renaming:** click a recording's name in the queue. The recording and its transcript are renamed
    together, and a name that's already taken (by a file, or by another file in the queue) is refused.
  - **Shortcut:** none by default. You can set a global one in Preferences › Recording.
- **Voice Memos:** *Import from Voice Memos…* (by the drop zone, in File (⇧⌘I) or in the menu bar)
  lists your memos with title, date, length and folder.
  - Pick the ones to transcribe. Memos you've already imported are skipped.
  - LiteEcho needs **Full Disk Access** for this (System Settings › Privacy & Security). It only reads
    Voice Memos and never changes it.
  - Transcripts go to `~/Documents/LiteEcho Transcripts`; you can change that in Preferences › Voice Memos.
  - The same tab can add new memos to the queue automatically.
  - Without the permission, you can still drag memos onto LiteEcho, but you get the audio only.
- **Preferences** (gear button at the top right, or ⌘,):
  - Appearance: five themes (Professional, Cyberpunk, Lite Lime, Echo Mint, Paper Studio)
  - Recording: what to record, the microphone, a shortcut, where recordings go, and whether they're
    transcribed right away
  - Model locations
  - Voice Memos: access, where transcripts are saved, automatic import
  - The Hugging Face token, kept in the Keychain
  - The command-line tool, with a check of whether `liteecho` is on your PATH

## Command-line tool

```bash
uv sync
uv run liteecho INPUT [--output-folder DIR] [--language auto|CODE] [--speakers auto|N] \
                      [--min-speakers N] [--max-speakers N]
```

It writes `<output-folder>/<input stem>.html`; by default that is next to the input. Input is anything
FFmpeg can decode (m4a, mp3, wav, mp4, mov, …).

**Options:**

- `--language`: `auto` (default), any of the 100 Whisper language codes, or an English name (`Hebrew`)
- `--speakers`: `auto` or an exact number (1–20)
- `--min-speakers` / `--max-speakers`: a range for the speaker count. You can't combine it with an
  exact number.
- `--whisper-dir`, `--pyannote-dir`: the folder of one model (env: `LITEECHO_WHISPER_DIR`,
  `LITEECHO_PYANNOTE_DIR`)
- `--models-dir`: a models folder holding both (env: `LITEECHO_MODELS`)
- `--events jsonl`: no progress bars. Stdout carries only JSON lines (`stage`, `speakers`,
  `language`, `done`, `error`); logs stay on stderr.

**Where models come from:** each model is resolved separately, in this order:

1. its own folder (`--whisper-dir` or `--pyannote-dir`)
2. `--models-dir`
3. the cache at `~/Library/Application Support/LiteEcho/models` (`LITEECHO_CACHE` overrides)

### Getting the models

```bash
liteecho fetch-models                 # download into the cache, checking every file's SHA-256
liteecho fetch-models --from DIR      # or import from a local folder, with the same checks
```

The speaker model (`pyannote/speaker-diarization-community-1`) is free but gated. Accept its terms on
[its Hugging Face page](https://huggingface.co/pyannote/speaker-diarization-community-1), then run
`hf auth login` or set `HF_TOKEN`. Use `--only whisper|pyannote` to fetch one model, and `--force` to
download again.

### Other commands

```
liteecho engine-info --json [--verify] [--whisper-dir DIR] [--pyannote-dir DIR]
liteecho rename-speakers FILE.html --map S1=Dana --map S2=Avi [--events jsonl]
liteecho voice-memos list [--json]
liteecho voice-memos import ID [--output-folder DIR] [transcribe options]
```

- **`engine-info`** prints:
  - the engine version and package versions
  - where each model resolves (`custom`, `cache` or `missing`) and, with `--verify`, whether its
    files match the pinned checksums
  - the supported languages
- **`rename-speakers`** sets the display name for a speaker ID. Names are trimmed and sanitised, then
  escaped, and the file is replaced atomically.
- **`voice-memos`** lists and imports recordings from Apple's Voice Memos. It reads a private copy of the
  library and never writes to it. Your terminal app needs Full Disk Access for this.
- **Stopping:** SIGTERM stops a running job like Ctrl-C: workers end, temp files are removed, and the
  exit code is 143.

## Transcript format

Each transcript is one self-contained, well-formed HTML file with no scripts. Its Content Security
Policy blocks all scripts and external loads. Metadata sits in `liteecho:*` meta tags, and each turn
of speech is a `<section class="turn" data-speaker="S1">`. Right-to-left languages, dark mode and
printing are supported. The full contract is in [docs/transcript-format.md](docs/transcript-format.md).

## Development

To build from source, run the tests or make a release, see [DEVELOPMENT.md](DEVELOPMENT.md).

## License

[Apache-2.0](LICENSE).
