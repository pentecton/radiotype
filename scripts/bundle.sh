#!/usr/bin/env bash
# Builds dist/RadioType.app and signs it (scripts/sign.sh), ad hoc unless SIGN_IDENTITY says otherwise.
#   --dev        a development app that logs state names and sound levels (never what was said).
#                Without it the app holds no logging code, and this script checks the binary.
#   --release    the build job of the release pipeline (.github/workflows/release.yml): needs a clean
#                checkout and REPO_URL, and also writes dist/RadioType-unsigned.tar with its SHA-256.
#                The sign job of the pipeline signs that app with the Developer ID (scripts/ci-sign.sh).
#   --notarize   a whole release on your Mac: as --release, then signs with the Developer ID, notarizes
#                and staples, and writes dist/RadioType-macos-arm64.zip, the disk image
#                dist/RadioType-macos-arm64.dmg, the SHA-256 of each and the cask.
# Configuration (BUNDLE_ID, SIGN_IDENTITY, APPLE_TEAM_ID, NOTARY_PROFILE, REPO_URL) lives in scripts/config.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"
require_macos

release=0 notarize=0 dev=0
(( $# <= 1 )) || { echo "usage: $0 [--dev | --release | --notarize]" >&2; exit 2; }   # --dev never goes with a release
case "${1:-}" in
  "") ;;
  --release) release=1 ;;
  --notarize) release=1 notarize=1 ;;
  --dev) dev=1 ;;
  *) echo "usage: $0 [--dev | --release | --notarize]" >&2; exit 2 ;;
esac
build_flags=(-c release --arch arm64)
if (( dev )); then build_flags+=(-Xswiftc -DRT_DEV_LOG); fi

# BUNDLE_ID goes into a sed replacement below, so it may hold nothing sed could read as syntax.
if [[ ! "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ ]]; then
  echo "error: BUNDLE_ID '$BUNDLE_ID' contains characters outside [A-Za-z0-9.-]" >&2
  exit 1
fi
# REPO_URL goes into the same sed replacement, and the About panel makes a link from it.
if [[ -n "$REPO_URL" && ! "$REPO_URL" =~ $REPO_URL_PATTERN ]]; then
  echo "error: REPO_URL '$REPO_URL' is not of the form https://github.com/<owner>/<name>" >&2
  exit 1
fi
# The commit that this build comes from, for the About panel. "+changes" marks uncommitted changes.
# Outside a git checkout there is no commit, and the panel leaves the line out.
commit="$(git rev-parse --short=12 HEAD 2>/dev/null || true)"
[[ "$commit" =~ ^[0-9a-f]{12}$ ]] || commit=""
if [[ -n "$commit" && -n "$(git status --porcelain 2>/dev/null || echo unknown)" ]]; then commit+="+changes"; fi
if (( release )); then
  # A release names its commit, so it comes from a checkout that holds exactly that commit.
  if [[ ! "$commit" =~ ^[0-9a-f]{12}$ ]]; then
    echo "error: a release needs a git checkout with no uncommitted changes (found: '${commit:-no commit}')" >&2
    exit 1
  fi
  if [[ -z "$REPO_URL" ]]; then
    echo "error: a release needs REPO_URL (the public project page), for the About panel and the cask" >&2
    exit 1
  fi
fi
# sign.sh checks the rest of what --notarize needs. This one check saves a whole build.
if (( notarize )) && [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "error: --notarize needs a Developer ID SIGN_IDENTITY, not ad hoc" >&2
  exit 1
fi

check_whisper_pin   # also for the licence below, which must be the one of the pinned whisper.cpp

# Rebuild whisper.cpp unless the libraries on disk were built from the pinned commit.
[[ "$(cat .build/whisper/.commit 2>/dev/null)" == "$WHISPER_COMMIT" ]] || scripts/build-whisper.sh
swift build "${build_flags[@]}"

APP="dist/$APP_NAME.app"
rm -rf "$APP" "dist/$APP_NAME"*.zip "dist/$APP_NAME"*.zip.sha256 "dist/$APP_NAME"*.dmg "dist/$APP_NAME"*.dmg.sha256
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$(swift build "${build_flags[@]}" --show-bin-path)/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
sed -e "s|\$BUNDLE_ID|$BUNDLE_ID|g" -e "s|\$SOURCE_COMMIT|$commit|g" -e "s|\$REPO_URL|$REPO_URL|g" \
  Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The icon: drawn from Resources/AppIcon.svg at every build.
iconset="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift Resources/AppIcon.svg "$iconset"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$iconset"
rm -rf "$(dirname "$iconset")"

# The licences travel with the app: this project's (Apache 2.0) and whisper.cpp's (MIT), which is built
# into the binary. The MIT licence asks that its text goes with every copy.
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"   # Apache 2.0: the copyright notice travels with every copy
cp Vendor/whisper.cpp/LICENSE "$APP/Contents/Resources/LICENSE-whisper.cpp.txt"

# The app opens on the macOS that its Info.plist promises (LSMinimumSystemVersion), not only on the newer
# macOS of the machine that built it. Three places name that version: Package.swift for the Swift code,
# scripts/build-whisper.sh for whisper.cpp, and Resources/Info.plist. This check holds them together: the
# executable and every object in the whisper.cpp libraries must state exactly the promised version.
bin="$APP/Contents/MacOS/$APP_NAME"
promised="$(plutil -extract LSMinimumSystemVersion raw "$APP/Contents/Info.plist")"
for file in "$bin" .build/whisper/lib/*.a; do
  # Read the load commands first. If otool fails, the build stops; it does not pass as "no version found".
  commands="$(otool -l "$file")"
  built_for="$(awk '$1 == "minos" { print $2 }' <<<"$commands" | sort -u)"
  if [[ "$built_for" != "$promised" ]]; then
    echo "error: $file is built for macOS '$built_for', but Info.plist promises macOS $promised" >&2
    # The libraries are rebuilt only when the whisper.cpp pin changes, so a new version needs this by hand.
    [[ "$file" == "$bin" ]] || echo "If the version changed, build whisper.cpp again: scripts/build-whisper.sh" >&2
    exit 1
  fi
done

# A production binary must hold no logging: no logging function imported, and no development-log text.
if (( ! dev )); then
  # Read the binary first. If nm or strings fails, the build stops; it does not pass as "nothing found".
  symbols="$(nm -u "$bin")"
  text="$(strings -a "$bin")"
  if found="$(grep -E '_os_log|_NSLog|os6Logger' <<<"$symbols")"; then
    echo "error: logging functions in a production build:" >&2; echo "$found" >&2; exit 1
  fi
  if found="$(grep -E 'dBFS|Development build' <<<"$text")"; then
    echo "error: development-log text in a production build:" >&2; echo "$found" >&2; exit 1
  fi
fi

if (( notarize )); then
  scripts/sign.sh --notarize "$APP"
else
  scripts/sign.sh "$APP"
fi

# For the release pipeline: the app as one file. tar keeps the executable bit, which an artifact upload
# does not. The archive holds no extended attributes and no ACLs, so it holds only what the listing shows.
if (( release && ! notarize )); then
  TAR="dist/$APP_NAME-unsigned.tar"
  rm -f "$TAR" "$TAR.sha256"
  tar --no-mac-metadata --no-xattrs --no-acls -cf "$TAR" -C dist "$APP_NAME.app"
  (cd dist && shasum -a 256 "$APP_NAME-unsigned.tar" > "$APP_NAME-unsigned.tar.sha256")
  cat "$TAR.sha256"
fi
