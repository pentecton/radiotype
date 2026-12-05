#!/usr/bin/env bash
# Shared configuration, sourced by every script in scripts/.
export APP_NAME=RadioType

# Owner replaces these for a real release.
export BUNDLE_ID="${BUNDLE_ID:-com.pentecton.radiotype}"
export SIGN_IDENTITY="${SIGN_IDENTITY:--}"        # e.g. "Developer ID Application: Name (TEAMID)"
export SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-}"         # optional: the keychain that holds the identity
export APPLE_TEAM_ID="${APPLE_TEAM_ID:-}"         # the TEAMID above; sign.sh --notarize checks the signature against it
# Notary credentials: a notarytool keychain profile on your Mac, or an App Store Connect API key in the pipeline.
export NOTARY_PROFILE="${NOTARY_PROFILE:-}"
export NOTARY_KEY_FILE="${NOTARY_KEY_FILE:-}" NOTARY_KEY_ID="${NOTARY_KEY_ID:-}" NOTARY_ISSUER="${NOTARY_ISSUER:-}"
# The public project page. It gives the About panel its link to the latest release, and the Homebrew
# cask its download address. Only this form is accepted: https://github.com/<owner>/<name>
export REPO_URL="${REPO_URL:-https://github.com/pentecton/radiotype}"
export REPO_URL_PATTERN='^https://github\.com/[A-Za-z0-9-]+/[A-Za-z0-9._-]+$'
export CASK_TOKEN=radiotype

# The whisper.cpp pin. (The model pins live in Settings.swift.)
export WHISPER_COMMIT=d1be6fde11ac6e0407606b4e42fe72d34add8037

# Building needs macOS (Xcode, Swift, Metal). Elsewhere, stop before touching anything.
require_macos() {
  if [[ "$(uname)" != Darwin ]]; then
    echo "error: this builds on macOS, not on $(uname); nothing was changed" >&2
    exit 1
  fi
}

# Vendor/whisper.cpp is checked out at the pin, with no local changes. Without its own .git, git would answer
# for the outer repository instead.
check_whisper_pin() {
  if [[ ! -e Vendor/whisper.cpp/.git ]]; then
    echo "error: Vendor/whisper.cpp is not checked out; run: git submodule update --init" >&2
    exit 1
  fi
  local head dirty
  head="$(git -C Vendor/whisper.cpp rev-parse HEAD)"
  if [[ "$head" != "$WHISPER_COMMIT" ]]; then
    echo "error: Vendor/whisper.cpp is at $head, expected $WHISPER_COMMIT" >&2
    exit 1
  fi
  dirty="$(git -C Vendor/whisper.cpp status --porcelain)"
  if [[ -n "$dirty" ]]; then
    echo "error: Vendor/whisper.cpp has local changes (see: git -C Vendor/whisper.cpp status)" >&2
    exit 1
  fi
}

# The file name of the release zip: the same in every release, so the link
# <repo>/releases/latest/download/$RELEASE_ZIP (the download button in the README) always gives the newest
# version. Each tag still has its own copy at <repo>/releases/download/v<version>/$RELEASE_ZIP. The name holds
# the one platform that the app runs on. The app inside stays RadioType.app. The cost: two downloads share a
# name (a browser renames the second, and the .sha256 line names the first), so "Check a release" in the README
# says to use an empty folder.
RELEASE_ZIP="$APP_NAME-macos-arm64.zip"
# The disk image of a release, with the same app as the zip, under the same rules for its name. The README's
# download button links to it. The zip stays, for Homebrew and for the links to it.
RELEASE_DMG="$APP_NAME-macos-arm64.dmg"

# The app version (CFBundleShortVersionString) in Resources/Info.plist at a commit, read through git, so it works on
# Linux and for commits that are not checked out. Prints nothing if the commit or the key is missing.
# An empty commit prints nothing too: "git show :<path>" would read the staged copy instead.
#   usage: plist_version <commit>
plist_version() {
  [[ -n "$1" ]] || return 0
  git show "$1:Resources/Info.plist" 2>/dev/null \
    | awk '/<key>CFBundleShortVersionString<\/key>/ { getline; gsub(/.*<string>|<\/string>.*/, ""); print; exit }'
}
