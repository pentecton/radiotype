# Security

This file tells you three things:

- What you trust.
- What the app can do.
- How to check the pinned parts by hand.

## What you trust

- macOS: the microphone, the Accessibility and event APIs, Gatekeeper and the
  permission system.
- whisper.cpp at one commit, `WHISPER_COMMIT` in `scripts/config.sh`. It is a
  git submodule in `Vendor/whisper.cpp`.
  `scripts/build-whisper.sh` compiles it from source with these settings:
  - Into an empty build directory.
  - With whisper.cpp's own use of ccache switched off.
  - Without curl, SDL and Core ML.

  A release compiles it on a fresh machine. Only the CI check (`ci.yml`)
  reuses an earlier compile, from a cache named after the pin, the build
  script and the compiler. zizmor (`scripts/zizmor.sh`) keeps caches out of
  `release.yml`.

  whisper.cpp is C and C++ code. The Swift checks below do not cover it. The app
  also runs `src/parakeet.cpp` from the same pinned whisper.cpp, for the
  Parakeet model.
- The model file, with a pinned size and SHA-256 (see below). The app knows two
  model files, Parakeet and Whisper, and keeps only the one in use. whisper.cpp
  (or parakeet.cpp, for Parakeet) parses the file, so a malformed file is an attack surface. The checks keep
  unknown files out.
- Hugging Face, only to serve the model when you click Download. A changed or
  truncated file fails the checks. The app does not install that file.
- GitHub, for the number of the latest version (see "The two connections"
  below). A false answer can show or hide the line "is available" in the
  menu. It cannot make the app download or run anything.
- The release pipeline and the signer of a release. GitHub Actions builds,
  signs and publishes each release (see "The release pipeline" below). The
  Developer ID signature and the notarization tell you who signed the disk image and the zip.
  The build provenance tells you which workflow and commit made it. The
  release attestation tells you that it did not change. None of them tells
  you that the code is safe. You can build the app yourself.
- Homebrew and the tap, only if you install with Homebrew. The cask pins the
  version and the SHA-256 of the release zip. It does not run a script at install.

## What the app can do with its two permissions

- Microphone: the app records from the default input, only during a
  dictation:
  - While you hold the trigger key: from the moment you press it until 0.25 s
    after you release it, so that the first and the last word are kept.
  - In hands-free mode, after a double-tap of the key: until you press the key
    again. You do not hold a key during this time, and the island shows
    "Hands-free". Hands-free mode is on by default. To turn it off, clear
    "Double-Tap for Hands-Free" in the menu.

  If you release the key within 150 ms, that was a tap: the app overwrites
  what it heard with zeros and does not transcribe it. macOS shows its
  microphone indicator for that moment.

  A long dictation goes to the speech model in parts of about 5 minutes, and the
  microphone stays open between the parts. A dictation ends by itself when a
  part does not contain speech, when the app cannot type a part (for example
  in a password field), or after about 60 minutes. In the first two cases, the
  app does not type the rest of the dictation and overwrites it with zeros.

  The app converts the audio to 16 kHz mono and keeps it in memory. After
  transcription, the app overwrites its own copy of the recording, or of the
  part, with zeros.
  These items are released, but not overwritten with zeros:
  - The buffers that the audio system owns.
  - The short per-buffer copies made during the audio conversion.
  - The transcript text.

  whisper.cpp keeps in memory the data that it computed from the last
  recording, and the transcript of that recording. It keeps them until the
  next dictation or until the app quits. The app's code never writes audio to
  disk.
- Accessibility: this is a broad grant. It lets the app do these things:
  - Watch modifier keys system-wide.
  - Read the accessibility tree of other apps.
  - Post synthetic keyboard events into any app.

  The app uses the grant for three things:
  1. It adds a listen-only global monitor. The monitor sees only modifier
     changes.
  2. It reads the subrole of the focused element, to refuse password fields.
     This read never includes the text or value of the element.
  3. It posts synthetic key events to type the transcript.

  The only other Accessibility calls ask whether macOS trusts the app itself.

- Without a permission: to put the status island on the screen you type on, the app
  reads the window list that macOS gives every app. It takes the owner and the
  bounds of the frontmost app's front window. Without Screen Recording, macOS
  leaves the window titles out of that list, and the app never asks for
  Screen Recording.

## The two connections

The app connects to the internet for two things:

1. A speech model, when you click Download in the setup window.
2. The number of the latest version, once a day (the update check).

The app does not fetch any other file. It does not download or install an
update. It does not send reports.

### The update check

- The setup window shows the switch of the check. The app does not check by
  itself until that window has been closed once. The same switch is in the
  menu, under Additional Options: "Check for Updates Daily".
- The request asks for the headers of
  `https://github.com/<owner>/<name>/releases/latest`, with the method `HEAD`.
  The app makes that address from the project address in `Info.plist`, as it
  does for the link in the About window.
- The request does not carry a cookie, the version of the app or of macOS, or
  anything that identifies the Mac. It uses the same session settings as the
  model download: the session does not store cookies, a cache or
  credentials, and it sends the headers `User-Agent: Mozilla/5.0` and
  `Accept-Language: en`. GitHub sees
  the IP address, the time and the project path.
- GitHub answers with a redirect to the page of the newest tag. The app does
  not follow it. It reads one header, `Location`. The answer counts only if
  its status is `302` and the address is exactly the project address,
  `/releases/tag/v` and a version of three numbers. The app does not read a
  body.
- A higher version than its own makes the app show a line in the menu and a
  dot on the menu bar icon. Once a day, after a dictation that types text,
  the island also shows "RadioType", the version and a "Download" button for
  10 seconds. A click on the line or on the island opens the project page in
  your browser. Its download button gets the latest release. That address is
  the fixed one, not one from the answer. Only while the island shows this,
  a clear window exactly over the island takes clicks. It does not take the
  keyboard focus.
- A check that fails stays silent. The About window shows when the app last
  got an answer. "Check Now" in that window checks at once.
- The app stores these values in its preferences: the switch, that the setup
  window showed it, the times of the last attempt and the last answer, the
  latest version number, and the time the island last showed it.
- The redirect is not a documented API of GitHub. A test asks GitHub in CI
  and in the build job of every release, and the last step of a release
  checks that the redirect names the new tag.

### Links and the model download

Every link in the app is written out in full in `Settings.swift`. The app
does not build a link from parts, with one exception: the page of the latest
release, below. The update check asks for that same address.

The About window holds three links. Your browser opens a page when you click
its link. For these links, the app itself does not open a connection.

- The website of the author, `https://pentecton.com`.
- The page of the latest release. `bundle.sh` writes the project address
  into `Info.plist`, and the signature of the app covers that file. The app
  makes a link only from an address of the form
  `https://github.com/<owner>/<name>`.
- The page of the model file in use on Hugging Face, at the pinned commit. The page
  shows the SHA-256 of the file. The About window shows the SHA-256 that the
  app pins. A test checks that this page and the download address name the
  same file at the same commit.

While a download runs, the setup window shows the download address under the
progress bar.

- Addresses:
  - Parakeet: `https://huggingface.co/ggml-org/parakeet-GGUF/resolve/<commit>/ggml-parakeet-tdt-0.6b-v3-q8_0.bin`.
  - Whisper: `https://huggingface.co/ggerganov/whisper.cpp/resolve/<commit>/ggml-large-v3-turbo-q5_0.bin`.

  `Settings.swift` holds the full addresses, with the repository commits.
- Hugging Face answers with a redirect to its download servers. The app
  follows a redirect only if the new address meets all of these conditions:
  - It uses HTTPS.
  - It does not have a port or a user name.
  - Its host is `huggingface.co`, a subdomain of `huggingface.co`, or a
    subdomain of `hf.co`.

  Any other redirect makes the download fail.
- The app uses an ephemeral session. It does not use cookies, a cache or
  stored credentials. Each request, redirects included, sends
  `User-Agent: Mozilla/5.0` and `Accept-Language: en`, the same for every
  user. Almost every browser sends that User-Agent prefix. So the request does not name the
  app, its version, the macOS version or your language. Without this, macOS
  would send all four.
- Hugging Face still sees these things, as with any download:
  - Your IP address.
  - That the client uses Apple's network stack. The TLS handshake and the
    order of the headers show this.
  - The file and the commit that the app asks for. Few other programs ask for
    this exact commit, so the address can point to RadioType.
- The file goes to a temporary location. The app installs the file only if
  the answer was HTTP 200 and the file has exactly the pinned size and
  SHA-256. The app stops a download that grows past the pinned size. Cancel
  discards the download. Exception: if a file already passed its checks at
  that instant, the app may still install it.
- The app then loads the model through the usual path. That path checks the
  size and SHA-256 again, on the bytes that it passes to whisper.cpp.

## What the source checks reject

`SourcePolicyTests` (in `Tests/RadioTypeTests/`) checks the Swift sources line
by line, comments included. It runs with every `swift test`: in CI on every
push, and in the build job of a release, where a failure stops the upload. It
fails on any of the items below. [docs/AUDIT.md](docs/AUDIT.md) lists them
in full.

- `URLSession` or `URLRequest` outside `ModelDownload.swift` and
  `UpdateCheck.swift`.
- In `UpdateCheck.swift`, the names of the usual ways to get more than the
  headers: a download or upload task, a call, a delegate or a closure that
  receives the body of an answer, a request body, a second request method
  next to the one `HEAD`, a second session, or session settings other than
  those of the model download.
- An `https://` string, a `URL(string:)` or a `Model(` in any file other than
  `Settings.swift`. Thus the downloader can fetch only the two models that
  `Settings.swift` names.
- In `Settings.swift`, any `https://` address other than these: the file
  and the page of each model, at a pinned commit of its repository on Hugging
  Face, and the website of the author, `https://pentecton.com`.
- In every file, `ModelDownload.swift` and `UpdateCheck.swift` included:
  - Other network APIs: `NSURLConnection`, `NWConnection`, sockets, streams,
    `Data(contentsOf:)` and `String(contentsOf:)`. The last two accept web
    URLs.
  - Any `http://` string.
  - The SwiftUI views and actions that fetch or open an address:
    `AsyncImage`, `Link` and `openURL`.
  - An import of Network, CFNetwork, WebKit or Speech, scoped imports such as
    `import struct Network.NWEndpoint` included. Speech is on the list because
    Apple's recognizer can use servers.
- Child processes (`Process`, `NSTask`, `posix_spawn`, `fork`, the `exec`
  family, `system`, `popen`), `dlopen`, `dlsym`, `@_silgen_name`, AppleScript,
  and event taps.
- File-writing calls: `write(to…)`, `createFile`, `FileHandle(forWriting…)`,
  `FileHandle(forUpdating…)` and `fopen`.
- Event monitor lines of these two types:
  - A line that adds a monitor, global or local, and is not exactly
    `addGlobalMonitorForEvents(matching: .flagsChanged)`.
  - A line that adds any monitor and does one of these things:
    - It mentions `keyDown` or `keyUp`.
    - It holds a comment.
    - It holds a string literal.
    - It holds a second monitor call.

  So the app cannot read what you type.
- Shell command text (`/bin/…sh`, `/usr/bin/env`) and any use of the
  clipboard. The app types dictated text and never pastes it.
- A logging call (`NSLog`, `os_log`, `Logger`, `print` and similar) or
  `import os` outside an `#if RT_DEV_LOG` block.
- A package dependency in `Package.swift`.
- A `Package.resolved` file.
- A `Sources/CWhisper/shim.h` whose content is anything other than
  `#include <whisper.h>` and `#include <parakeet.h>`.
- A Swift source that the test does not name, two sources with one name, or
  a symbolic link among them.

`bundle.sh` and `build-whisper.sh` stop the build if `Vendor/whisper.cpp` is
missing, at another commit or with local changes.

You can check these other properties by reading the code:

- The app's code writes `UserDefaults` keys only for these values:
  - The values of the update check (see "The update check" above).
  - The settings: trigger key, language, double-tap for hands-free, press
    Return after typing, sound while dictating, and the speech model.
  - Whether the app offered Parakeet to a Whisper user.
  - The sound change in force during a dictation, so the next launch can undo
    it after a crash.

  The app's code writes one file, the downloaded model. The app moves it into
  `~/Library/Application Support/RadioType/models/` only after it passed the
  size and SHA-256 checks.

  The system writes some things on behalf of the app:
  - AppKit saves the position of the menu bar item in the same defaults
    domain.
  - Metal caches the GPU shaders that it compiles for whisper.cpp.
  - macOS can write the memory of any app, audio and transcript text included,
    to its encrypted swap.
- A normal build does not write to the system log. It does not contain logging code.
  `SourcePolicyTests` enforces this in the source, and `bundle.sh` checks it in
  the binary.

  A development build (`bundle.sh --dev`) shows a mark in its menu. It logs
  these items:
  - State names, and the reason when a dictation cannot start.
  - Error codes.
  - Each change of the trigger key: down or up, the modifier flags, and the
    time since the last change.
  - The name of the input device, its sample rate and its number of channels,
    and how long the microphone took to start.
  - The "While Dictating" sound setting, when it applies and when it ends.
  - Six numbers about the sound of each dictation: its length, its loudest
    sample, the noise of the room, the speech threshold, how long the sound
    stayed above that threshold, and how long it held its level.
  - The number of each part of a long dictation.

  A development build never logs audio or transcript text. macOS itself still
  logs when the microphone starts and stops, as it does for every app.
- At every launch, the app reads the model file into memory once, in 8 MB
  chunks. The app stops the read as soon as the file is longer than its pinned
  size. The app hashes those bytes. On a match, whisper.cpp (or parakeet.cpp)
  parses the same bytes. The app never opens the file a second time. So if someone swaps the
  file after the check, the app does not read bytes from the new file.
- At launch, the app removes these variables from its environment:
  - Every variable whose name starts with `GGML_` or `ANEFORGE_`.
  - `METAL_CAPTURE_ENABLED`.

  The two prefixes cover every variable that the compiled code of whisper.cpp
  and ggml reads with `getenv`. Metal reads `METAL_CAPTURE_ENABLED`. Among
  these variables:
  - `ANEFORGE_ENCODER`, `ANEFORGE_DYLIB` and `GGML_BACKEND_PATH` name code to
    load.
  - `GGML_BACKTRACE_LLDB` starts a debugger after a crash.
  - `GGML_METAL_CAPTURE_COMPUTE`, together with `METAL_CAPTURE_ENABLED`,
    writes a GPU trace file to `/tmp`.

  The rest change tuning or debug output. The app does the prefix match
  through Foundation's view of the environment. That view can skip an entry
  whose value Foundation cannot decode. So the app also removes those six
  names by exact name.

  The app then sets `GGML_NO_BACKTRACE`. This variable switches off the crash
  handler of ggml, which is the code that would start the debugger. That
  variable is also read once before the app starts. At that point, it can only
  switch off a crash backtrace. Apple's frameworks read their own variables.
  This removal does not touch them.
- The app refuses to type when secure event input is on, or when the focused
  field reports the subrole of a secure text field. The app checks secure
  event input at these points:
  1. When you press the trigger key.
  2. Again just before it types, together with the subrole.
  3. Before each chunk of at most 20 UTF-16 units.
  4. Before it presses Return, if "Press Return After Typing" is on.

  If secure event input turns on midway, the app stops typing. The chunks that
  the app already typed stay. The island then shows "Can’t type here". The app
  discards the rest of the transcript. In a long dictation, it also ends the
  recording and does not type any later part.
- The app replaces newlines, control characters and format characters
  (Unicode category Cf) in the transcript with spaces. So a dictated line break
  cannot press Return in a terminal. Only the "Press Return After Typing"
  setting presses Return. It is off by default. When it is on, the app presses
  Return once, after the whole transcript is typed. The app keeps the
  zero-width joiner and the zero-width non-joiner. They are part of emoji and
  of words in scripts such as Persian. The app also replaces private-use
  characters with spaces, because AppKit uses some of them for arrow, delete
  and function keys.

## What these checks are not

The source checks are checks on source text, not a sandbox. If someone writes
code to dodge a pattern, that code can defeat the pattern. The checks do not
look at whisper.cpp or at Apple's frameworks. The checks catch accidents. They
also make a malicious change visible in review. They do not stop a compromised
build.

The Accessibility grant is more powerful than the source properties above.
A compromised process could do more than this app does.

Known gaps:

- If the app cannot read the focused field, it cannot tell a password field
  from any other field, and it types anyway. Many Electron apps do not answer
  this query. The app still honours secure event input.

## Sandbox

The app ships unsandboxed. Its only entitlement is
`com.apple.security.device.audio-input`.

In the App Sandbox, macOS blocks reads of other apps through Accessibility
(`AXError -25204`), even with the grant. Without that read, the app cannot
see the subrole of the focused element, so it cannot refuse a password field
that does not turn on secure event input. Synthetic typing still works in the
sandbox, so code that took control of the app could still type commands into
Terminal. The sandbox would remove a check and would not stop that attack.

A stronger option is to run whisper.cpp in a separate helper process inside
the sandbox. That helper would not have Accessibility or network access. It could read
only the model file. The project did not build this helper.

## The release pipeline

`.github/workflows/release.yml` makes a release when the owner pushes a tag
`v<version>`. It has four jobs. Each job runs on its own fresh machine from
GitHub.

- `workflows` audits both workflows of the tagged commit with zizmor, as CI
  does on every push. `build` starts only after it passes. It does not get secrets.
- `build` compiles whisper.cpp and the app, and runs every test. A test that
  fails stops the release. It does not get secrets. Its token can only read the
  repository.
- `sign` holds the Developer ID certificate and the key for Apple's notary
  service. It does not compile anything. It runs `scripts/ci-sign.sh` with a `PATH` of
  macOS's own folders only. Before it signs, it checks these things:
  - The SHA-256 of the file from `build`. The value comes through the job
    outputs, not with the file.
  - The list of files in the app. The list must be exactly the property list,
    the executable, the icon, the three licence files (`LICENSE.txt`,
    `NOTICE.txt` and `LICENSE-whisper.cpp.txt`) and the ad hoc signature.
  - The bundle ID, the version, the commit and the project address in the
    property list. They must be those of the tag.

  After it signs, it checks that the signature is a Developer ID signature of
  the expected team. After notarization, it checks the stapled ticket and the
  code requirement `notarized`. Then it puts the stapled app into the disk
  image (`scripts/make-dmg.sh`) and checks that each file of the app in the
  image is the same. It signs the image, checks the team, and notarizes and
  staples the image too. The zip and the disk image hold the same app.
- `publish` does not get the Apple secrets. It does these steps in this order:
  1. It checks that the tag is still at the commit of the run.
  2. It records the build provenance and verifies it.
  3. It makes a draft with all files. It compares GitHub's SHA-256 of each
     file in the draft with the expected value.
  4. It publishes that draft by its number, not by its tag.
  5. It verifies the published release.

  The notes of a release list the changes since the previous release.
  `publish` reads the commit subjects from GitHub's API and handles them as
  data. Each subject appears as code, so it cannot put a link, a mention or
  HTML into the notes. If GitHub cannot give the list, the notes do not list
  the changes.

  Every release records the build provenance. In a private repository on
  GitHub Team, GitHub cannot record it, so `publish` stops before step 2 and
  does not publish anything. The job asks GitHub's API whether the repository
  is private. An input cannot change this.

What protects the Developer ID key:

- The key is a secret of the `release` environment. Only the `sign` job names
  that environment. The job starts only after the owner approves it, and only
  for a tag `v*`.
- A job that compiles code cannot read the key. A changed build tool or a
  changed whisper.cpp build script therefore cannot copy it.
- The certificate goes into a keychain that exists only for that job. Only
  `codesign` may use its key.

What you trust in addition, and the limits:

- GitHub: its runners, its release and attestation services, and the
  actions that the workflows use (`actions/checkout`, `upload-artifact`,
  `download-artifact`, `attest`, and `cache` in `ci.yml` only). zizmor
  (`scripts/zizmor.sh`) checks that each one is pinned to a full commit and
  that the workflows do not use another action. The repository setting "only actions by
  GitHub" says the same on GitHub's side.
- Apple's notary service and timestamp service.
- The split protects the key, not the app. If the `build` job produced a
  changed executable with the correct name, `sign` would sign it. The build
  provenance then still names the commit and the workflow that made it.
- The workflow that builds the disk image and the zip also records the provenance. A separate,
  isolated builder does not do this.
- The approval rule, the tag rules and the immutability of releases are
  settings of the repository. They are not in the source, and you cannot
  check from outside that they are set, except for immutability:
  `gh release verify` fails for a release that is not immutable.
- The project has not checked whether two builds of one commit give the same bytes.
- The project has one maintainer. The same person writes a change, merges
  it, pushes the tag and approves the `sign` job. A second person does not
  review the change. The approval stops a tag that a stolen token or a program pushed.
  It does not stop the maintainer. Other people cannot open pull requests in
  the repository. They can open issues. [CONTRIBUTING.md](CONTRIBUTING.md)
  gives the rules.

## Verify things by hand

A release (see "Check a release" in the README for what each line tells you).
Set `version` to the version of the release, as its page shows it, without the `v`:

```
version=1.0.0
gh release verify "v$version" --repo pentecton/radiotype               # the release is immutable and attested
gh release verify-asset "v$version" RadioType-macos-arm64.dmg \
  --repo pentecton/radiotype                                           # this file is the published one
gh attestation verify RadioType-macos-arm64.dmg --repo pentecton/radiotype \
  --signer-workflow pentecton/radiotype/.github/workflows/release.yml  # the release workflow built it
spctl -a -t open --context context:primary-signature -vv RadioType-macos-arm64.dmg  # source=Notarized Developer ID
spctl --assess --type execute -vv /Applications/RadioType.app          # the app, after you copied it
codesign -dvv /Applications/RadioType.app                              # the signer, the team and the timestamp
```

- `--signer-workflow` accepts only a file that the release workflow attested.
  Without it, a file that any other workflow of the repository attested would
  also pass.
- Releases are immutable. After GitHub publishes a release, nobody can change
  its files or move its tag. That includes the owner. The owner can delete the
  whole release, but no later release can use its tag again.
- For the zip, use its name in the commands above, unzip it, and run the
  `spctl --assess --type execute` line on `RadioType.app`.
- Without `gh`, download `RadioType-macos-arm64.dmg.sha256` from the same release into the folder
  that holds only that disk image, and run
  `shasum -a 256 -c RadioType-macos-arm64.dmg.sha256`. This check tells you that the
  download is complete. It does not tell you who made the file.

`Sources/RadioType/Settings.swift` pins the size, the SHA-256 and the
Hugging Face commit of each model file. The app does not load another model
file. The About window shows the SHA-256 of the model in use. The tests pin a
second, smaller model in `Tests/RadioTypeTests/WhisperTests.swift`. The app
never loads that model.

Check an installed file yourself, and compare the result with `Settings.swift`:

```
shasum -a 256 ~/Library/Application\ Support/RadioType/models/*.bin
```

The whisper.cpp commit:

```
git -C Vendor/whisper.cpp rev-parse HEAD     # must print WHISPER_COMMIT from scripts/config.sh
git submodule status                          # a leading + or - means it is not the committed pin
```

The source and workflow checks, the libraries that the built app links, and
what its entitlements allow it to do:

```
swift test --arch arm64 --filter SourcePolicyTests   # on macOS
scripts/zizmor.sh
codesign -d --entitlements - dist/RadioType.app
otool -L dist/RadioType.app/Contents/MacOS/RadioType   # system libraries only
```

## Reporting a vulnerability

Report a vulnerability privately. Do not report it in a public issue. Use
GitHub's private vulnerability reporting on the repository at
<https://github.com/pentecton/radiotype>. Open the Security tab, then open "Report a vulnerability".
Include the app version, your macOS version and the steps to reproduce the
problem.
