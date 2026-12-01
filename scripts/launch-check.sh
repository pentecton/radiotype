#!/usr/bin/env bash
# Starts the app that scripts/bundle.sh --release packed, and checks that it stays up. CI runs this on the oldest
# macOS that the app supports, with the app that the newest macOS built: the one way a push shows that the
# app still opens there. It proves a start, not more: no dictation, no permission and no window is tested.
#   usage: scripts/launch-check.sh [--oldest] <path to RadioType-unsigned.tar>
#   --oldest   also checks that this Mac runs the oldest supported macOS (LSMinimumSystemVersion of the app,
#              by its major version), so that the check cannot drift away from the promise.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
require_macos

SECONDS_UP=10   # a start that fails does so at once: a missing library or symbol stops the process before main

oldest=0
if [[ "${1:-}" == --oldest ]]; then oldest=1; shift; fi
(( $# == 1 )) || { echo "usage: $0 [--oldest] <path to $APP_NAME-unsigned.tar>" >&2; exit 2; }
[[ -f "$1" && ! -L "$1" ]] || { echo "error: '$1' is not a plain file" >&2; exit 1; }

WORK="$(mktemp -d)"
pid=""
cleanup() {
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

tar --no-mac-metadata --no-xattrs --no-acls -xf "$1" -C "$WORK"
APP="$WORK/$APP_NAME.app"
bin="$APP/Contents/MacOS/$APP_NAME"
[[ -f "$bin" && ! -L "$bin" ]] || { echo "error: the archive holds no $APP_NAME.app with its executable" >&2; exit 1; }

this_macos="$(sw_vers -productVersion)"
promised="$(plutil -extract LSMinimumSystemVersion raw "$APP/Contents/Info.plist")"
echo "This Mac runs macOS $this_macos. The app promises to open on macOS $promised and later."
if (( oldest )) && [[ "${this_macos%%.*}" != "${promised%%.*}" ]]; then
  echo "error: --oldest needs macOS ${promised%%.*}, the oldest that the app supports, but this is macOS $this_macos" >&2
  echo "Run this job on the runner of macOS ${promised%%.*} (.github/workflows/ci.yml)." >&2
  exit 1
fi

# The seal that bundle.sh made (ad hoc) still holds: these are the files of the build, unchanged.
codesign --verify --strict "$APP"

# The executable itself, not "open": its exit status and the messages of the loader come back to this script.
"$bin" > "$WORK/output.txt" 2>&1 &
pid=$!
for (( second = 1; second <= SECONDS_UP; second++ )); do
  sleep 1
  if ! kill -0 "$pid" 2>/dev/null; then
    status=0
    wait "$pid" || status=$?
    pid=""
    echo "error: $APP_NAME stopped within $second s of its start (exit status $status). Its output:" >&2
    cat "$WORK/output.txt" >&2
    exit 1
  fi
done
echo "launch-check: OK ($APP_NAME was still up after $SECONDS_UP s on macOS $this_macos)"
