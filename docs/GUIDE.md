# RadioType guide

This guide holds the details that the [README](../README.md) leaves out:

- [Requirements](#requirements)
- [Install](#install)
- [Use](#use)
- [Updates](#updates)
- [Why you cannot pick any key or shortcut](#why-you-cannot-pick-any-key-or-shortcut)
- [Which model](#which-model)
- [How it differs from built-in Dictation](#how-it-differs-from-built-in-dictation)
- [Status / known limits](#status--known-limits)

## Requirements

**Apple Silicon (M1 or later) only, with macOS 15 (Sequoia) or newer.**

| | |
|---|---|
| Chip | Apple M1 or later: every M1, M2, M3 and M4 chip and newer, including Pro, Max and Ultra. |
| Intel Macs | Not supported. The app is built for arm64 only. Rosetta does not help, because Rosetta runs Intel apps on Apple Silicon, not Apple Silicon apps on Intel. |
| macOS | 15 (Sequoia) or newer. Every Apple Silicon Mac can run macOS 15. The app is tested on macOS 26. On macOS 15, an automatic check confirms only that each build starts. |
| Disk space | About 700 MB for the speech model. During a switch of model, both files are on disk for a moment. |
| Notch | Not needed. MacBook Air (M2 and later) and MacBook Pro 14-inch and 16-inch have a notch. On other Macs and on external displays, the island unfolds from the top centre of the screen. |

To check your Mac, open the Apple menu and choose About This Mac. If the
"Chip" line shows Apple M1 or a later chip, RadioType runs on it. If the
window shows "Processor" with an Intel chip, RadioType does not run on it.

## Install

1. Download
   [`RadioType-macos-arm64.dmg`](https://github.com/pentecton/radiotype/releases/latest/download/RadioType-macos-arm64.dmg)
   (the latest version). Older versions are on the
   [releases page](https://github.com/pentecton/radiotype/releases). Each
   release also has the same app as `RadioType-macos-arm64.zip`.
2. Check the disk image (see [Check a release](../README.md#check-a-release)).
3. Open the disk image. In its window, drag RadioType to the Applications
   folder. Eject the disk image, then open RadioType from Applications.
4. A setup window lists three steps. The window ticks off each step as soon
   as the step is done:
   - Microphone: "Allow…" shows the system prompt.
   - Accessibility: "Allow…" shows the system prompt. Its "Open System
     Settings" opens Privacy & Security, Accessibility. There, switch
     RadioType on. If no prompt appears, click the button again: it is now
     "Open Settings…" and opens the same pane. On macOS 27 the window and
     System Settings call this permission "Device Control and Data Access".
     On macOS 27.3 they call it "System & App Protection Override".
   - Speech model: choose Parakeet (668 MB, faster, 25 European languages; selected)
     or Whisper (574 MB, slower, 99 languages). When you click "Download", the app
     downloads that model from its pinned address. A progress bar shows the
     download, and the line under the bar shows that address. The app checks the file against its pinned size and SHA-256
     before it moves the file into `~/Library/Application Support/RadioType/models/`.

   Under the steps, the window has a checkbox "Updates". With it, the app
   asks github.com once a day for the number of the latest version (see
   [Updates](#updates)). The app does not check before you close this
   window for the first time.

   The window comes back at launch while a step is missing. The first line
   of the menu says what is missing, and "Finish Setup…" under it opens the
   window. Once everything is ready, "Setup…" opens it.

With Homebrew, `brew install --cask pentecton/tap/radiotype` does steps 1 to 3.
Homebrew checks the zip against the SHA-256 in the cask.

To build from source, see [AUDIT.md](AUDIT.md#build-from-source).

## Use

Hold Right Option, speak, and release the key. In the menu, you can
change the trigger to Right Command, Right Control, Right Shift or fn (Globe).

While you dictate, a black island unfolds from the notch of the screen that
holds the front window. Without a front window, it uses the screen that holds
the pointer. On a screen without a notch, the island unfolds from the top
centre. While the app records, the island shows a red dot and red voice bars.
While it transcribes, it shows a blue spinner. The island folds back after
the app types the text.

Some microphones take a moment to start. Until the microphone hears, the
island shows a grey spinner, and after 1 second also "Starting microphone".
Speak when the red dot shows.

If no microphone can hear, the island shows "No microphone". This occurs when
the lid of the MacBook is closed and no other microphone is connected.

For a long dictation, double-tap the key and speak without holding it. The
red dot blinks slowly while the app records hands-free. (With Reduce Motion
on, the dot does not blink, and the island shows "Hands-free".) After 10
seconds without speech, the island turns red for a moment, and again every 10
seconds until you speak. Press the key again to stop. To turn this off,
clear "Double-Tap for Hands-Free" under Additional Options in the menu.

For chat apps, turn on "Press Return After Typing" under Additional Options
in the menu. The app then presses Return after each dictation, so the
message sends itself. Turn it off before you dictate into a terminal (see
"Status / known limits").

If music plays from your speakers, the microphone can pick it up, and Whisper
can type the lyrics. So while you dictate, RadioType lowers the volume to a
fifth of the current volume. The sound comes back as soon as the recording
stops. Under Additional Options, While Dictating, you can choose Mute instead,
or Do Nothing. If you move the volume or unmute during a dictation,
RadioType leaves your setting as it is. If the app quits unexpectedly while
the sound is lowered, it puts the sound back at the next launch.

RadioType detects the language you speak in each recording. With Whisper, if
it guesses wrong, often with short phrases or an accent, set your language under
Spoken Language in the menu. With Parakeet, the model always detects the
language itself, and the menu shows "Spoken Language: Detected by the model". RadioType writes what you say in the language
you say it. It does not translate.

## Updates

RadioType does not update itself. It tells you when a newer version exists.
To update it, download the new version.

- Once a day, the app asks github.com for the number of the latest version.
  It does not download the update. GitHub sees your IP address and the time.
  The request does not carry a cookie, the version of your copy or anything
  that identifies your Mac.
- When a newer version exists, the menu bar icon gets a small blue dot
  (white or black, like the icon, if you turned on Differentiate Without
  Color or Increase Contrast in the Accessibility settings), and the
  first line of the menu says "Version … is available". A click opens the
  project page in your browser. Its download button gets the latest
  version. The line stays until you update.
- Once a day, after the first dictation that types text, the island also
  shows "RadioType" with the new version and a "Download" button for 10
  seconds. It stays while the pointer is on it. A click opens the project
  page too. The island shows this each day until you update.
- To switch the check off, open Additional Options in the menu and click
  "Check for Updates Daily". The setup window has the same switch.
- In the menu, "About RadioType" shows the version and the commit of your
  copy, what the last check found and when. "Check Now" checks at once, also
  with the daily check switched off. If a check does not get an answer, the
  app shows that only here.
- Version 1.0.0 does not contain this check.
- The same window shows the file of the speech model in use, its SHA-256 and who made it. A link
  opens the page of that file on Hugging Face, which shows the same SHA-256.
  The window also names the author, with a link to pentecton.com.
- With Homebrew, `brew upgrade radiotype` installs a new release. Homebrew makes the
  connection, not the app. The tap can be some hours behind a new release.
  Until then, Homebrew says that the newest version is already installed.
- For an email on each release, use "Watch", "Custom", "Releases" on the
  GitHub page of the project.

## Why you cannot pick any key or shortcut

The trigger is always one modifier key that you hold on its own. That kind of
key is the only kind that the app can detect without the ability to see what
you type. The app listens to one kind of event: modifier keys that go down and
up (`addGlobalMonitorForEvents(matching: .flagsChanged)`). The app never
receives a letter, a digit or any other key. A policy test fails if the
monitor asks for anything else.

A custom key such as F5, or a shortcut such as ⌥Space, would need one of
these methods. The project rejected each method:

- **A global key-down monitor.** The app would receive every keystroke that
  you type in every app. That is the reach of a keylogger, even if the app
  discards the keystrokes. The source check bans this method.
- **An event tap** (`CGEventTap`). It sees every keystroke. It can also block
  or change input. The source check bans this method.
- **A registered hot key** (Carbon `RegisterEventHotKey`). The system tells
  the app only when you press or release that one combination, so the app
  does not see other keys. But it cannot use a lone modifier. Also, it
  takes the combination away from every other app while RadioType runs. It
  may come later as an extra option. It would never replace the modifier
  trigger.

The app offers the right-hand modifiers because people rarely hold them on
their own. You use Right Shift for capitals. Thus, if you hold it for 150 ms
while you type, a dictation can start. If you say nothing, the silence check
drops the dictation. fn (Globe) has a job of its own in macOS. Set System
Settings > Keyboard > "Press 🌐 key to" to "Do Nothing". If you do not, a
release of the key may also open the emoji picker or change the input source.

## Which model

The app knows two models. It keeps one on disk and loads it.

| | Parakeet (default) | Whisper |
|---|---|---|
| Model | Parakeet TDT 0.6B v3 by NVIDIA, 8-bit | large-v3-turbo by OpenAI, 5-bit |
| Size | 668 MB | 574 MB |
| Languages | 25 European languages, detected by the model | 99 languages |
| Speed | Fast: its work grows with the length of what you say | Slower: it always processes 30 seconds of audio, so a short dictation costs as much as a long one |
| Licence | CC-BY-4.0 | MIT |

Both run in whisper.cpp at its pinned commit. On an M2 Max, a 2-second dictation
takes about 0.07 s with Parakeet and about 1 s with Whisper. Older Macs, such as
the M1, are slower with both.

To switch, choose the other model under Speech Model in the menu. The setup
window opens with that model selected. Click Download. The model you use now
keeps working until the new one is checked and loaded. Then the app deletes
the file of the old model. If the download fails or you cancel it, nothing
changes.

If you used RadioType before version 1.2.0, you have Whisper. At the first launch
of 1.2.0 or a later version, the setup window offers Parakeet once. If you close the window, you
keep Whisper. If your Spoken Language is Japanese, Korean or Chinese, the app
does not show the offer, because Parakeet does not know these languages.

The app does not load another model file.

At every launch, the app does these steps:

1. It reads the model file into memory once.
2. It hashes those bytes.
3. It gives whisper.cpp the same bytes, but only if the SHA-256 matches the
   table in `Sources/RadioType/Settings.swift`.

If the file of the chosen model is missing or fails these steps, and the file
of the other model is on disk, the app loads the other model.

## How it differs from built-in Dictation

Built-in macOS Dictation (Fn twice) runs on the device on Apple Silicon for
general text. It does not need an Accessibility grant. If you trust Apple's speech
stack, it is the lower-risk choice. This app is for people who want
something Dictation does not give:

- Open model and open inference code. The Parakeet and Whisper weights are published.
  whisper.cpp is one widely read codebase. The app pins the model file by SHA-256.
- It does not send your speech to a server. Dictation has documented server cases (search fields,
  unsupported languages, opt-in audio retention). This app connects only for
  the model download that you start and for the number of its latest version. The app never sends audio or text.
- It works where Dictation is not available, such as on Macs where a policy
  disables Siri and Dictation.
- Hold to talk (or double-tap for hands-free), with one insertion for each
  part of about 5 minutes. The app does not show partial text that changes
  while you speak.

The cost: an Accessibility grant, a model download, and text that appears
after you stop, not while you speak.

## Status / known limits

Limits by design:

- Text appears after you release the key (or end hands-free mode), not while
  you speak.
- A long dictation goes to the speech model in parts of about 5 minutes. The app cuts
  each part in the quietest 0.3 s of its last 30 s, which is usually a pause
  between words. If you do not pause in those 30 s, a cut can split a word.
  The app types each part while you keep speaking, and the microphone stays
  open. The island does not change.
- A long dictation ends by itself in three cases:
  - A part of about 5 minutes does not contain speech. The island shows
    "No speech". This ends a hands-free dictation that you forgot.
  - The app cannot type a part, for example because the focus moved into a
    password field. The island shows why. The app does not type the rest of
    the dictation.
  - The dictation reaches about 60 minutes. The island shows "Time limit
    reached".
- The app drops a recording, and does not call the model, in these cases:
  - The recording is shorter than 0.3 s.
  - The recording does not hold a sound that meets all these conditions, as a
    spoken word does:
    - The sound is clearly above the room's own noise.
    - It lasts 0.15 s unbroken.
    - It stays within 10 dB of its own peak for 0.15 s.

  Whisper turns near-silence and stray noises into words ("Thank you.").
  So a key press without speech must never reach Whisper. Key clicks fail
  this check. Knocks also fail it, such as a phone that someone sets down on
  the desk. These still count as sound:
  - Steady noise louder than about −30 dBFS (a fan that blows into the
    microphone).
  - A knock that rings for 0.15 s or more, such as a dropped metal object.
- If you hold the trigger key for another purpose (with a letter or a click),
  a dictation also starts. The reason is that the monitor cannot see other
  keys. The 150 ms threshold and the silence check make this mostly harmless.
  The microphone does open as soon as the key goes down, so macOS shows its
  microphone indicator briefly even for a tap; a tap is wiped, never
  transcribed.
- With "Press Return After Typing" on, a dictation in a terminal runs as a
  command, and that includes words that Whisper heard wrong. The setting is
  off by default. The app does not detect terminals, because a list of
  terminals is never complete (the terminal in VS Code is part of VS Code). A newline
  in the dictated text never presses Return; only the setting does.
- Apple Silicon (M1 or later) only. The app does not have auto-update, history or text cleanup.
- If an app does not answer macOS's focus query (many Electron apps),
  RadioType cannot tell whether the field is a password field. In that case,
  RadioType types anyway. RadioType still honours secure input mode.
- The app types one space after each dictation, except when "Press Return
  After Typing" is on: then the app does not type a space before the Return.
