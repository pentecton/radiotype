# Build and audit RadioType

RadioType is small so that you can read all of it. This file tells you how:

- [Build from source](#build-from-source)
- [How to audit this in 30 minutes](#how-to-audit-this-in-30-minutes)
- [What the policy checks enforce](#what-the-policy-checks-enforce)
- [Releasing (maintainers)](#releasing-maintainers)

[SECURITY.md](../SECURITY.md) gives the threat model.

## Build from source

You need the Xcode command line tools (Swift 5.9 or newer) and CMake
(`brew install cmake`).

```
git clone --recursive https://github.com/pentecton/radiotype && cd radiotype
scripts/bundle.sh                 # checks the whisper.cpp pin, builds whisper.cpp, builds and signs dist/RadioType.app
                                  # (add --dev for a development build that logs; see below)
open dist/RadioType.app
```

The setup window of the app downloads the model.

The `Makefile` wraps these commands. `make` lists the commands.
`make dev reset-permissions run` does these steps:

1. It builds a development app.
2. It clears the old Microphone and Accessibility grants of that app. An ad
   hoc build orphans these grants (see below).
3. It opens the app the way Finder does.

A normal build does not contain logging code. `scripts/bundle.sh --dev` builds
a development app. That app writes state names, error codes and sound levels
to the system log. It never writes audio or words. You can read the log in
Console under the subsystem `RadioType`. Its menu says "Development build:
logging on". You cannot use `--dev` together with `--notarize`. `bundle.sh`
checks every normal build. It fails if the binary imports a logging function or
holds development-log text.

`bundle.sh` signs ad hoc by default. An ad hoc signature changes with every
build. Thus, after a rebuild, macOS may ask you to grant Accessibility again.
To use your own certificate, set `SIGN_IDENTITY` (and `BUNDLE_ID`) in
`scripts/config.sh` or in the environment. `swift test --arch arm64` runs the
unit tests. Run it after `scripts/build-whisper.sh`. The model tests skip
themselves unless a model is installed.

## How to audit this in 30 minutes

Read the files in `Sources/RadioType/` in this order.

| File | What it does |
|---|---|
| `Settings.swift` | The stored settings (trigger key, language, double-tap for hands-free, press Return after typing, sound while dictating), the chosen speech model and whether Parakeet was offered once to a Whisper user, the stored values of the update check, the sound change in force during a dictation, the table of trigger keys, the two allowed model files (Parakeet and Whisper) with their sizes and SHA-256, the rule that picks the model at the first launch after an update, and every link in the app, written out in full. |
| `Permissions.swift` | Microphone and Accessibility status, the name that System Settings gives Accessibility on this macOS version, the model status text, the titles of the Speech Model and Spoken Language menus, the menu's status line and its symbol, the menu bar icon with its dot for a newer version (blue, or plain with Differentiate Without Color or Increase Contrast), and the short reason that the island shows when a dictation cannot start or finish. |
| `ModelDownload.swift` | The network code of the model download. It downloads the pinned model from Hugging Face. It follows redirects only to Hugging Face over HTTPS. It installs the file only if its size and SHA-256 match. |
| `UpdateCheck.swift` | The network code of the update check, and its rules. One `HEAD` request for the latest-release page of the project. It does not follow the redirect and reads only its address. It accepts only a `302` to a tag `v<version>` of the same project. It also holds when a check is due (once a day, with the switch on, after the setup window showed the switch) and what the app knows about updates. It does not download anything. |
| `SetupWindow.swift` | The setup window, written in SwiftUI: Microphone, Accessibility and Speech model (the choice of Parakeet or Whisper, and the one-time offer of Parakeet to a Whisper user), and the switch of the daily update check. A finished step shows a green tick in place of its button. |
| `Trigger.swift` | Detects the held modifier key with a modifier-only monitor: key down (the microphone opens), a 150 ms hold threshold that tells a dictation from a tap (300 ms for a press within 0.4 s of a tap; a hold let go before 300 ms can still be a first tap, so slow taps still make a double-tap), a double-tap (two taps within 0.4 s) for hands-free mode, and a stuck-key watchdog. |
| `Microphone.swift` | Records from the default input as 16 kHz mono into an in-memory buffer of 5 minutes. Opens and closes the input on a queue of its own, so a slow device does not hold up the trigger key. When the buffer is full, cuts a part off in the quietest 0.3 s of its last 30 s, and the recording goes on. Zeroes the recording and each part after use. Skips recordings without speech: a key click, a knock or room noise alone never reaches the speech model. |
| `SoundOutput.swift` | Lowers the volume to a fifth (the default) or mutes the default output device while a dictation records, unless the user chose Do Nothing, and undoes only that change afterwards. A change that the user made in the meantime stays. Uses the device's own mute switch and volume through CoreAudio; no permission needed. |
| `Whisper.swift` | Clears the environment variables that steer whisper.cpp. Reads the model once and checks its size and SHA-256 in that read. Loads those same bytes and runs whisper.cpp. Removes bracketed non-speech tags. Holds the `Transcriber` interface of both engines and the loading rule: the chosen model first, the other model's file if the chosen one is missing or does not open. |
| `Parakeet.swift` | Loads the checked bytes of the Parakeet model into parakeet.cpp (part of the pinned whisper.cpp) and runs it. Parakeet detects the language itself. Gives it audio in pieces of at most 60 s, cut at the quietest pause, because its memory grows with the square of the length. |
| `Typist.swift` | Cleans the text and types it as synthetic key events. If you turned the setting on, presses Return after the text. Refuses to type under secure input or when the focused element is a password field. Reads only the subrole of that element. |
| `Placement.swift` | Where the island goes: the notch (or a stand-in) from screen values, the island's outline, and the screen of the window you type in (from the window list: owner and bounds only). |
| `IndicatorLayers.swift` | How the island looks: its outline, glyph, label, voice bars and the "Download" button of the update reminder, and how it opens and folds. |
| `Indicator.swift` | The island's window: a non-activating, click-through panel at the top of the screen that shows those layers. Only while the island shows a newer version, a second clear panel exactly over the island takes clicks (it opens the project page); it does not take the keyboard focus. |
| `About.swift` | The About window, written in SwiftUI: the version, the statement that the app does not collect data and what it connects to, what the update check found with the button "Check Now", the commit of the build next to the version, the author, a link to the latest release, and the model file in use with its SHA-256, a link to its page and who made it. The browser opens the links. This file does not open a connection. |
| `main.swift` | Start-up, the menu with the line and the switch of the update check, the model download, loading and switch (the running model works until the new one is ready; then the other model's file is deleted), the state machine that ties the others together, and `devLog`, which is empty outside development builds. |

Then read:

- `Tests/RadioTypeTests/SourcePolicyTests.swift` and `scripts/zizmor.sh`,
  which enforce the rules below.
- `Sources/RadioType/ModelDownload.swift` and `Sources/RadioType/UpdateCheck.swift`, the only Swift files allowed to use the network.
- `scripts/bundle.sh`, `Resources/` (Info.plist, entitlements, the icon as SVG),
  `scripts/make-icon.swift` (draws the icon at build time) and `Package.swift`
  (Apple frameworks and whisper.cpp only, without package dependencies).
- `scripts/make-cask.sh`, which writes the Homebrew cask of a release, and
  `scripts/make-dmg.sh`, which makes the disk image of a release from the app
  and from `Resources/dmg/`. Two files there are binary: `background.tiff` (the
  picture of the window, drawn from `background.svg`) and `DS_Store` (the
  layout of the window, which Finder reads as data and does not run).
  `scripts/make-dmg-layout.sh` made both on a Mac, from the SVG and from the
  numbers at its top. Run it again to make them again.
- `.github/workflows/release.yml`, which makes a release from a tag, and the
  scripts that it runs: `scripts/zizmor.sh` (the workflow audit),
  `scripts/release-tag.sh` (which tags may become a release),
  `scripts/bundle.sh` (the build), `scripts/ci-sign.sh` (what the sign job
  checks before it signs) and, through it, `scripts/sign.sh` (signing and
  notarization).
- `.github/workflows/ci.yml`, which runs the tests on every push, and
  `scripts/launch-check.sh`, which it runs on macOS 15, the oldest supported
  macOS: the app that macOS 26 built must start there and stay up.
- `scripts/push-tag.sh` (`make tag`), which tags `origin/main` with the version
  in its `Info.plist`, and `.githooks/pre-push` (`make hooks`), which refuses to
  push a tag that is not that version. Both run on the maintainer's machine,
  not in the pipeline.

### What the policy checks enforce

`SourcePolicyTests` checks the Swift sources. It runs with every `swift test`:
in CI on every push, and in the build job of a release, where a failure stops
the upload. It fails on any hit. It matches names line by line, comments
included. Thus it catches these names, but not every other way to reach the
same API. The rules:

- `Sources/RadioType/` holds exactly the files that the test names,
  each a plain file, and two files do not share a name. A new file, a symbolic link or
  any other kind of file fails the test. Thus a new file is a change to the
  test as well, and shows in review. The exceptions below (the network in
  `ModelDownload.swift` and `UpdateCheck.swift`, links in `Settings.swift`) go by path, so a file of
  the same name in a subfolder gets none.
- Network code is only in `ModelDownload.swift` and `UpdateCheck.swift`.
  `URLSession` and `URLRequest` do not appear in another file.
- `UpdateCheck.swift` does not name the usual ways to get more than the
  headers of an answer: a download or upload task, a call, a delegate or a
  closure that receives a body, or a request body. It sets the request method
  once, to `HEAD`, and makes one session, with the settings of the model
  download. As with the other rules, this catches these names, not every
  other way to reach the same API.
- Links are only in `Settings.swift`, written out in full. Another file cannot hold an
  `https://` string, a `URL(string:)` or a `Model(`, so the downloader can
  fetch only the two models that `Settings.swift` names. `Settings.swift` holds
  only these addresses: the file and the page of each model at a pinned commit
  of its repository on Hugging Face, and the author's website,
  `https://pentecton.com`. Any other address fails the check.
- The check bans other network APIs in every file, those two files included. It bans
  `NSURLConnection`, `NWConnection`, sockets, `CFStream`, `InputStream`/`OutputStream`
  and `getStreamsToHost`. It also bans `Data(contentsOf:)` and `String(contentsOf:)`,
  because both accept web URLs. An `http://` string must not appear.
- The check bans an import of Network, CFNetwork, WebKit or Speech. This includes scoped imports
  such as `import struct Network.NWEndpoint`. Apple's speech recognizer can use
  servers. Without the Speech import, the app cannot use that recognizer.
- The check bans the SwiftUI views and actions that fetch or open an address: `AsyncImage`,
  `Link` and `openURL`. The setup window uses SwiftUI.
- The check bans child processes and loaded code: `Process`, `NSTask`, `posix_spawn`,
  `fork`, the `exec` family, `system`, `popen`, `dlopen`, `dlsym`, `@_silgen_name`.
  It also bans AppleScript (`NSAppleScript`).
- The check bans file writes: `write(to…)` (which also matches `write(toFile:)`), `createFile`,
  `FileHandle(forWriting…)`, `FileHandle(forUpdating…)`, `fopen`.
- The check bans event taps (`CGEvent.tapCreate`, `CGEventTapCreate`).
- Event monitors, checked per line:
  - A line that adds a monitor must not hold a comment, a string literal or a
    second monitor call.
  - At least one line must add a monitor.
  - Every such line must contain `addGlobalMonitorForEvents(matching: .flagsChanged)`,
    so the app cannot add a local monitor either. Thus the monitor sees modifier keys
    that go up and down, and never keystrokes.
  - A line that adds a monitor must not mention `keyDown` or `keyUp`.

  A call that spans several lines fails, because its first line does not
  contain the required text.
- The check bans shell command text (`/bin/…sh`, `/usr/bin/env`) and the
  clipboard (`NSPasteboard`). The app types dictated text and never pastes it.
- The check bans logging outside development builds. This rule covers `NSLog`, `os_log`,
  `Logger`, `print`, `dump`, `puts`, `fputs`, the standard output and error
  handles, and `import os`. These may appear only between a line
  `#if RT_DEV_LOG` and its `#endif`. That block must not hold an `#if` or `#else`.
  Only `bundle.sh --dev` sets that flag.
- The check bans package dependencies: a `.package(` in `Package.swift`, and a `Package.resolved` file.
- `Sources/CWhisper/shim.h`, the bridge to whisper.cpp, is exactly `#include <whisper.h>` and `#include <parakeet.h>`.
- `bundle.sh` and `build-whisper.sh` refuse to build unless `Vendor/whisper.cpp`
  is checked out at the pinned commit, without local changes.

zizmor, a security linter for GitHub Actions, audits both workflows in CI on
every push (`scripts/zizmor.sh`, at a pinned version with pinned hashes; it
also runs locally on Linux, as `make workflows`). It fails on any of these:

- An action that is not GitHub's own (`actions/…`, set in
  `.github/zizmor.yml`). The repository setting "only actions by GitHub" says
  the same on GitHub's side.
- An action that is not pinned to a full commit. A tag such as `@v7` can be
  moved to other code. A commit cannot.
- An expression `${{ … }}` with a value that an attacker could control (a
  branch name, a commit message, a step output), pasted into a script before
  the shell runs it (template injection). zizmor lets through values that an
  outsider cannot set, such as `github.sha`.
- Permissions wider than a job needs, and credentials left in the checkout.
- A cache in `release.yml`. A release compiles everything on a fresh machine.

These are checks on the Swift source. They do not cover whisper.cpp. That
library is C and C++ code, and the project trusts it at its pinned commit. This
includes `src/parakeet.cpp`, which runs the Parakeet model. The checks are also not a sandbox. See [SECURITY.md](../SECURITY.md).

## Releasing (maintainers)

A push of a tag `v<version>` starts `.github/workflows/release.yml`. Four
jobs, each on its own fresh machine, make the release:

1. `workflows` audits both workflows with zizmor. `build` waits for it.
2. `build` compiles the app. It does not get secrets.
3. `sign` signs the app with the Developer ID and notarizes it. It does not
   compile anything, and it starts only after the maintainer approves it.
4. `publish` records the build provenance and makes an immutable release.

Each release holds the disk image, the zip with the same app, and the Homebrew cask. [SECURITY.md](../SECURITY.md)
describes the pipeline in full under "The release pipeline".
