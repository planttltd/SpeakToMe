<p align="center">
  <img src="assets/icon.png" width="128" alt="SpeakToMe icon">
</p>

<h1 align="center">SpeakToMe</h1>

<p align="center">
  Select text anywhere on your Mac. Press <b>⌥ Esc</b>. A natural voice reads it to you.<br>
  Free, open source, and completely offline — nothing you read ever leaves your machine.
</p>

<p align="center">
  <img src="assets/transport.png" width="640" alt="The SpeakToMe transport pill reading a page, with the follow-along underline">
</p>

Reading long text on a screen is hard for a lot of people. macOS ships a read-aloud
voice, but it sounds like a robot from 2009. The good neural voices live behind
cloud APIs and subscriptions. SpeakToMe closes that gap: a local neural voice
([Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) on Apple's
[MLX](https://github.com/ml-explore/mlx)), running on your own GPU, wired into a
proper macOS citizen — Liquid Glass UI, menu-bar only, one keystroke.

## What you get

- **⌥ Esc anywhere.** Reads the current selection; press again to stop. It replaces
  the built-in macOS speak-selection shortcut rather than fighting it.
- **A Liquid Glass transport** that appears next to your cursor: staggered waveform,
  ±15 s skips, play/pause, and a speed control (0.75–2×) that morphs the pill into a
  slider. Speed changes are real-time time-stretching — pitch stays put.
- **Follow-along underline.** A thin blue line glides word-by-word under the text as
  it's read, in apps that expose text geometry over Accessibility (Notes, Mail,
  TextEdit, Pages…). Apps that don't (Safari pages, Electron apps like Notion) still
  read fine — just without the underline.
- **A clean, level voice.** Default is `am_michael` — warm, trustworthy, zero
  TikTok energy. Two more male voices are a flag away.
- **Nothing running hot.** The voice engine is spawned on first use and shut down
  after a few idle minutes. Parked in your menu bar, the app costs a key listener
  and nothing else. Synthesis is sentence-paced, so the GPU works in short quiet
  bursts instead of one fan-spinning slab.

## Requirements

- Apple Silicon Mac, **macOS 26** (the UI is built on Liquid Glass APIs)
- Xcode (for `swiftc` and the icon compiler) — free from the App Store
- ~2 GB of disk for the voice engine and model, installed on first launch

## Install

There's no notarized download — this is a free project and Apple charges $99/year
for the stamp. You build it yourself in about a minute, which also means the binary
on your Mac came from code you can read:

```bash
git clone https://github.com/planttltd/SpeakToMe.git
cd SpeakToMe
bash build.sh
open /Applications/SpeakToMe.app
```

First launch opens a small setup window that does two things:

1. **Installs the voice engine** — a private Python 3.12 runtime (via a bundled
   [uv](https://github.com/astral-sh/uv)) into `~/Library/Application Support/SpeakToMe`,
   plus the Kokoro model. One time, a few minutes, all local afterwards.
2. **Asks for Accessibility permission** — that's how it reads your selection and
   hears ⌥ Esc. The window detects the grant and closes itself.

Then it's just the waveform glyph in your menu bar. Select text, press ⌥ Esc.

### If you plan to hack on it

macOS forgets the Accessibility grant every time an ad-hoc-signed app is rebuilt.
Run this once and rebuilds keep the permission:

```bash
bash setup-signing.sh
```

It creates a local self-signed code-signing identity (nothing leaves your machine)
and `build.sh` picks it up automatically.

## How it works

```
⌥Esc ─▶ CGEvent tap (swallows the key)
         └▶ selection via AXUIElement — no clipboard hijack
             └▶ split into sentences ─▶ synth one sentence ahead of playback
                 │                        └▶ local Kokoro daemon (127.0.0.1, app-owned)
                 └▶ AVAudioEngine + time-pitch ─▶ transport pill + gliding underline
```

Two processes. The Swift app owns everything you see and touch; a small Python
daemon holds the model warm in unified memory and turns sentences into PCM. The app
spawns it, health-checks it, and kills it when idle. Word timing for the underline
is estimated from sentence audio length distributed by character count — Kokoro
doesn't emit word timestamps, and this turns out to be plenty.

## Voices

| Voice | Character |
|-------|-----------|
| `am_michael` | American male, warm and level — default |
| `am_fenrir` | American male, deeper |
| `bm_george` | British male |

Change the default in [`sidecar/serve.py`](sidecar/serve.py), or try one out
against the running engine:

```bash
~/Library/Application\ Support/SpeakToMe/.venv/bin/python \
  /Applications/SpeakToMe.app/Contents/Resources/serve.py --voice bm_george --speed 0.9
```

## Honest limitations

- The follow-along underline needs the source app to expose text ranges over
  Accessibility. Safari web pages and Electron apps don't, so there it reads
  without the underline. That's a platform boundary, not a missing feature —
  even Apple's own highlighter can't do it there.
- Neural TTS takes a few hundred milliseconds to produce the first sentence.
  Sentence-pacing hides most of it; it will never be literally instant.
- English-focused for now — Kokoro has other languages, but the pipeline is wired
  for `en`.

## Repo map

| Path | What |
|------|------|
| `app/` | Swift: menu bar, hotkey tap, AX capture, audio engine, transport, underline, onboarding |
| `sidecar/serve.py` | The voice daemon: sentence in, float32 PCM out |
| `AppIcon.icon/` | Liquid Glass icon source (compiled by `actool`) |
| `build.sh` | Builds straight into `/Applications` — no Xcode project |
| `setup-signing.sh` | Optional: stable local signing so rebuilds keep permissions |

## License

[MIT](LICENSE). Do what you like with it; a link back is appreciated.

The Kokoro model weights are Apache-2.0, by [hexgrad](https://huggingface.co/hexgrad).
Speech synthesis runs on [mlx-audio](https://github.com/Blaizzy/mlx-audio).
