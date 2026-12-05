<p align="center">
  <img src="Resources/AppIcon.svg" width="128" height="128" alt="RadioType icon: a dark key with five white voice bars and a red light in its top left corner">
</p>

<h1 align="center">RadioType</h1>

<p align="center">
  <b>Offline push-to-talk dictation for Mac.</b><br>
  Hold a key, speak, and release the key. The app types the words where your cursor is.
</p>

<p align="center">
  <a href="https://github.com/pentecton/radiotype/releases/latest/download/RadioType-macos-arm64.zip">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/download-dark.svg">
      <img src="docs/images/download-light.svg" width="240" height="56" alt="Download for Mac: Apple Silicon, macOS 15 or newer">
    </picture>
  </a><br>
  <sub><a href="#check-a-release">Check the download before you open it</a> · <a href="https://github.com/pentecton/radiotype/releases">All versions</a></sub>
</p>

<p align="center">
  <img src="docs/images/badges/macos.svg" alt="macOS 15+">
  <img src="docs/images/badges/apple-silicon.svg" alt="Apple Silicon: M1+ only">
  <img src="docs/images/badges/swift.svg" alt="Swift 5.9">
  <img src="docs/images/badges/network.svg" alt="Network: model download, version check">
  <img src="docs/images/badges/dependencies.svg" alt="Dependencies: 1 pinned">
  <img src="docs/images/badges/source.svg" alt="Source: 15 Swift files">
</p>

<p align="center">
  <a href="#why-radiotype-exists">Why</a> ·
  <a href="#what-radiotype-does-not-do">What it does not do</a> ·
  <a href="#check-a-release">Check a release</a> ·
  <a href="#install">Install</a> ·
  <a href="#use">Use</a> ·
  <a href="#audit-it-in-30-minutes">Audit</a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="SECURITY.md">Security</a>
</p>

<p align="center">
  <img src="docs/images/island.gif" alt="Animation: a black island unfolds sideways from the MacBook notch showing a red dot and moving red voice bars, turns to a blue spinner and a blue wave, folds back into the notch. In a note titled 'Things I said out loud today', under 'Our Wi-Fi password is hunter2.', the dictated line appears: 'Relax, that never left this Mac.'" width="960">
</p>

<p align="center">
  <sub>The animation comes from the design mockup. It shows the look of the app, but it is not a recording of the app.</sub>
</p>

## Why RadioType exists

A dictation app hears your microphone and types into every app that you use.
Dictation apps also tend to grow: plugins, cloud models, assistants, meeting
recorders. Each addition gets the same two permissions.

RadioType does only dictation, and it does it on your Mac.

- **Your voice stays on your Mac.** [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
  turns speech into text on your Mac.
- **Small enough to read.** About 2,600 lines of code in sixteen Swift files,
  and one pinned dependency.
- **Tests enforce the rules.** In the table below, "the source check" is a test.
  It fails the build if the source breaks that rule.

## What RadioType does not do

| RadioType… | How you know |
|---|---|
| **Does not upload** your voice or text | Two files hold all the network code. One can fetch only the two pinned speech models, each when you click Download. The other reads only the number of the latest version. |
| **Does not send** telemetry, analytics or crash reports | The app does not contain code for them. |
| **Does not update** itself | The app does not download software. Once a day it asks github.com for the number of the latest version and shows it. You can switch this off. |
| **Does not need** an account or the cloud | One model file does all the work. The app checks its SHA-256 at every launch. |
| **Does not write** recordings to disk | Audio and text stay in memory. The app overwrites its recording with zeros after use. The source check bans file writes. |
| **Does not keep** a history or logs | The app does not store transcripts. A normal build does not contain logging code. |
| **Does not listen** in the background | The microphone opens when you press the key. It closes when the dictation ends. |
| **Does not log** your keys | The app sees modifier keys only. The source check bans key-down monitors and event taps. |
| **Does not read** the screen or the clipboard | The app never asks for Screen Recording. It reads only where the front window is, to place the island. The source check bans the clipboard. |
| **Does not type** into password fields | The app checks the field before it types. [One gap is known](docs/GUIDE.md#status--known-limits). |
| **Does not run** plugins or scripts | The source check bans child processes and loaded code. |

The source check is `SourcePolicyTests`. It runs on every push and in every
release build. [docs/AUDIT.md](docs/AUDIT.md#what-the-policy-checks-enforce)
lists every rule.

> [!NOTE]
> The source check is not a sandbox, and it does not cover whisper.cpp.
> [SECURITY.md](SECURITY.md) gives the threat model and the limits, and
> describes what macOS itself may write to disk. If you trust Apple's speech
> stack, built-in Dictation is the lower-risk choice.

## One job, on purpose

RadioType will not get these features:

- Plugins or scripting.
- Cloud models or accounts.
- An assistant that rewrites your words.
- Meeting recording or transcription of files.
- A history of what you said.

The rule for each change: you must still be able to audit the app in 30 minutes.

## Check a release

Check a download before you open it. The notes of each release show these
commands with the file names of that release.

Download `RadioType-macos-arm64.zip` and `RadioType-macos-arm64.zip.sha256`
from the same release into a new, empty folder, and open Terminal in that
folder. Every release uses these names, so an older download in the same
folder could be the file that you check.

**Step 1. With the tools of macOS:**

```sh
shasum -a 256 -c RadioType-macos-arm64.zip.sha256
unzip -q RadioType-macos-arm64.zip
spctl --assess --type execute -vv RadioType.app
```

The output must hold these lines:

```
RadioType-macos-arm64.zip: OK
RadioType.app: accepted
source=Notarized Developer ID
origin=Developer ID Application: <name of the signer> (<team ID>)
```

**Step 2. With the GitHub CLI (`gh`).** Set the version of the release, as
its page shows it, without the `v`:

```sh
version=1.0.0
gh release verify-asset "v$version" RadioType-macos-arm64.zip --repo pentecton/radiotype
gh attestation verify RadioType-macos-arm64.zip --repo pentecton/radiotype \
  --signer-workflow pentecton/radiotype/.github/workflows/release.yml
```

Each command must report that the verification succeeded.

| Check | What it tells you |
|---|---|
| `shasum` | The download is complete. |
| `spctl` | Who signed the app, and that Apple scanned it. |
| `gh release verify-asset` | This file is the file that was published under this tag. |
| `gh attestation verify` | The release workflow of this repository built the file, and from which commit. |

> [!IMPORTANT]
> These checks do not prove that the code is safe. They tell you who signed
> the file, where it was built, and that it did not change. To judge the code,
> [read it](#audit-it-in-30-minutes).

[SECURITY.md](SECURITY.md#verify-things-by-hand) has more checks.

## Install

RadioType needs an Apple Silicon Mac (M1 or later) with macOS 15 or newer,
and about 600 MB of disk space. It does not run on Intel Macs.

Download
[`RadioType-macos-arm64.zip`](https://github.com/pentecton/radiotype/releases/latest/download/RadioType-macos-arm64.zip)
(the latest version), [check it](#check-a-release), and move `RadioType.app`
to `/Applications`.

With Homebrew:

```sh
brew install --cask pentecton/tap/radiotype
```

You can also [build from source](#build-from-source).

At the first launch, a setup window asks for three things:

1. **Microphone** access.
2. **Accessibility** access. The app needs it to see the trigger key and to
   type the text. macOS 27 names it "Device Control and Data Access", and
   macOS 27.3 names it "System & App Protection Override".
3. **The speech model.** Parakeet (668 MB, faster, 25 European languages) is
   selected. Whisper (574 MB, slower, 99 languages) is the other choice. The app
   downloads the file and checks it against its pinned SHA-256. You can switch
   later under Speech Model in the menu.

The window also holds the switch of the daily update check.

## Use

| To… | Do this |
|---|---|
| Dictate | Hold Right Option, speak, and release the key. |
| Dictate hands-free | Double-tap the key and speak. Press the key again to stop. |
| Send a chat message | Turn on "Press Return After Typing" in the menu. Turn it off before you dictate into a terminal. |
| Keep music out of the recording | Under Additional Options, set While Dictating to Lower Volume or Mute. The sound comes back when you stop. |
| Change the trigger key | Choose Right Command, Right Control, Right Shift or fn (Globe) in the menu. |
| Set the language | The app detects the language. If it guesses wrong, set Spoken Language in the menu. |

The text appears after you stop, not while you speak. In a dictation longer
than about 5 minutes, the app types each part of about 5 minutes while you
keep speaking.

[docs/GUIDE.md](docs/GUIDE.md) has the details: requirements, updates, the
model, known limits, and why the trigger must be a modifier key.

## Build from source

You need the Xcode command line tools (Swift 5.9 or newer) and CMake
(`brew install cmake`).

```sh
git clone --recursive https://github.com/pentecton/radiotype && cd radiotype
scripts/bundle.sh          # checks the whisper.cpp pin, builds whisper.cpp, builds and signs dist/RadioType.app
open dist/RadioType.app
```

[docs/AUDIT.md](docs/AUDIT.md#build-from-source) describes development
builds, signing and the tests.

## Audit it in 30 minutes

1. Read the sixteen files in `Sources/RadioType/`.
   [docs/AUDIT.md](docs/AUDIT.md#how-to-audit-this-in-30-minutes) gives the
   order and one line for each file.
2. Read `Tests/RadioTypeTests/SourcePolicyTests.swift`, which enforces the rules.
3. Read `scripts/bundle.sh`, which builds the app.

## RadioType and built-in Dictation

| | Built-in Dictation | RadioType |
|---|---|---|
| Speech model and code | Apple's, not published | Published, pinned by SHA-256 |
| Server use | In documented cases | The model download that you start, and one request a day for the latest version number |
| Accessibility grant | Not needed | Needed |
| Text appears | While you speak | After you stop |

If you trust Apple's speech stack, built-in Dictation is the lower-risk
choice. [docs/GUIDE.md](docs/GUIDE.md#how-it-differs-from-built-in-dictation)
has the full comparison.

## The name

You use the app like a walkie-talkie: hold the key, speak, release the key.
But this radio does not transmit. Your voice goes to whisper.cpp on your Mac,
and the text goes to your cursor.

## Security and licence

[SECURITY.md](SECURITY.md) gives the threat model and tells you how to report a vulnerability.
The project accepts bug reports. It does not accept code or feature requests. [CONTRIBUTING.md](CONTRIBUTING.md) tells you why.

Copyright 2026 Pentecton Sp. z o.o. RadioType is under the Apache License 2.0.
See [LICENSE](LICENSE) and [NOTICE](NOTICE). In short:

- You may use, change and share the app and its code, also for commercial purposes.
- If you share a changed version, you must say which files you changed, and keep
  the copyright notices and the NOTICE file.
- The licence does not give you the right to use the name RadioType or its icon for a changed version.

whisper.cpp is built into the app. It is under the MIT licence
(`Vendor/whisper.cpp/LICENSE`). The app holds its own licence text, that of
whisper.cpp and the NOTICE in `RadioType.app/Contents/Resources/`.

The app does not include a speech model. It downloads the one you choose:
Parakeet TDT 0.6B v3 by NVIDIA (CC-BY-4.0) or Whisper large-v3-turbo by OpenAI (MIT).
