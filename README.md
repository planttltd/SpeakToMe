<p align="center">
  <img src="assets/icon.png" width="128" alt="SpeakToMe icon">
</p>

<h1 align="center">SpeakToMe</h1>

<p align="center">
  Select text anywhere on your Mac. Press <b>⌥ Esc</b>. A natural voice reads it to you.<br>
  Free, open source, and fully offline. Nothing you read ever leaves your machine.
</p>

<p align="center">
  <img src="assets/transport.png" width="640" alt="The SpeakToMe transport pill reading a page, with the follow-along underline">
</p>

Reading long text on a screen is hard for a lot of people. macOS ships a read-aloud
voice, but it sounds like a robot from 2009. The good neural voices live behind cloud
APIs and subscriptions. SpeakToMe closes that gap: a local neural voice
([Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) on Apple's
[MLX](https://github.com/ml-explore/mlx)) running on your own GPU, wired into a proper
macOS citizen with a Liquid Glass UI, menu-bar only, one keystroke.

## What you get

- **⌥ Esc anywhere.** Reads the current selection; press again to stop. It replaces
  the built-in macOS speak-selection shortcut rather than fighting it.
- **A Liquid Glass transport** that appears next to your cursor: staggered waveform,
  15-second skips, play/pause, and a speed control (0.75 to 2×) that morphs the pill
  into a slider. Speed is real-time time-stretching, so the pitch stays put.
- **A follow-along underline.** A thin blue line glides word by word under the text
  as it's read, in apps that expose text geometry over Accessibility (Notes, Mail,
  TextEdit, Pages). Apps that don't, like Safari pages and Electron apps, still read
  fine, just without the underline.
- **A clean, level voice.** The default `am_michael` is warm and trustworthy, with
  zero TikTok energy. Twenty-one more, American and British, are one click away in
  Preferences - picking one reads you a sample.
- **Nothing running hot.** The voice engine spawns on first use and unloads when you
  stop using it, on your schedule: anything from 10 seconds to never. Parked in your
  menu bar, the app costs a key listener and nothing else. Synthesis is
  sentence-paced, so the GPU works in short quiet bursts instead of one fan-spinning
  slab.

## Requirements

- Apple Silicon Mac on **macOS 26** (the UI is built on Liquid Glass APIs)
- Xcode, for `swiftc` and the icon compiler, free from the App Store
- About 1.5 GB of disk for the voice engine and model, installed on first launch

## Install

There is no notarized download. This is a free project, and Apple charges $99/year
for the stamp. You build it yourself in about a minute, which also means the binary
on your Mac came from code you can read:

```bash
git clone https://github.com/planttltd/SpeakToMe.git
cd SpeakToMe
bash build.sh
open /Applications/SpeakToMe.app
```

First launch opens a small setup window that does two things:

1. **Installs the voice engine.** A private Python 3.12 runtime (via a bundled
   [uv](https://github.com/astral-sh/uv)) into `~/Library/Application Support/SpeakToMe`,
   plus the Kokoro model. One time, a few minutes, all local afterwards.
2. **Asks for Accessibility permission.** That is how it reads your selection and
   hears ⌥ Esc. The window detects the grant and closes itself.

Then it's just the waveform glyph in your menu bar. Select text, press ⌥ Esc.

### If you plan to hack on it

macOS forgets the Accessibility grant every time an ad-hoc-signed app is rebuilt.
Run this once and rebuilds keep the permission:

```bash
bash setup-signing.sh
```

It creates a local self-signed code-signing identity (nothing leaves your machine),
and `build.sh` picks it up automatically.

## How it works

```
Option-Esc
  -> CGEvent tap swallows the key
  -> read the selection via Accessibility (no clipboard hijack)
  -> split into sentences, synthesize one ahead of playback
       -> local Kokoro daemon on 127.0.0.1, spawned and owned by the app
  -> AVAudioEngine + time-pitch drive the transport pill and gliding underline
```

Two processes. The Swift app owns everything you see and touch; a small Python daemon
holds the model warm in unified memory and turns sentences into PCM. The app spawns
it, health-checks it, and kills it when idle. Word timing for the underline is
estimated from each sentence's audio length, split across its words by character
count. Kokoro doesn't emit word timestamps, and this turns out to be plenty.

## Voices

Open **Preferences** from the menu bar and pick one - it reads a sample as you go.
Twenty-two of Kokoro's English voices are listed, American and British, male and
female. `am_michael` is the default: warm, level, no theatrics. `am_fenrir` is
deeper, `bm_george` has the most gravitas.

Voice packs are ~500 KB each and download the first time you choose one, then stay
cached. Everything after that is offline.

Preferences also holds **Launch at login** and how long the voice stays loaded
between reads. Loaded, a read starts instantly; unloaded, the next one spends about
a second and a half warming up and gives ~600 MB back in the meantime. Idle, the
engine costs memory and no CPU at all - so the slider is a memory-for-latency dial,
not a battery one.

## Repo map

| Path | What |
|------|------|
| `app/` | Swift: menu bar, preferences, hotkey tap, AX capture, audio engine, transport, underline, onboarding |
| `sidecar/serve.py` | The voice daemon: sentence in, float32 PCM out |
| `AppIcon.icon/` | Liquid Glass icon source, compiled by `actool` |
| `build.sh` | Builds straight into `/Applications`, no Xcode project |
| `setup-signing.sh` | Optional: stable local signing so rebuilds keep permissions |

## License

[MIT](LICENSE). Do what you like with it; a link back is appreciated.

The Kokoro model weights are Apache-2.0, by [hexgrad](https://huggingface.co/hexgrad).
Speech synthesis runs on [mlx-audio](https://github.com/Blaizzy/mlx-audio).
