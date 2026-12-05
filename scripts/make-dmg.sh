#!/usr/bin/env bash
# Makes the disk image of a release: a read-only, compressed image that holds the app, a link to
# /Applications, and the window from Resources/dmg/ (made once by scripts/make-dmg-layout.sh).
# When it opens, Finder shows the app, an arrow and the Applications folder.
#   usage: scripts/make-dmg.sh <path to RadioType.app> <out.dmg>
# sign.sh --notarize runs it with the stapled app, then signs and notarizes the image. CI and `make dmg`
# run it with an ad hoc app. It uses only the tools of macOS, like the sign job that runs it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"
require_macos

die() { echo "error: $*" >&2; exit 1; }

(( $# == 2 )) || { echo "usage: $0 <path to $APP_NAME.app> <out.dmg>" >&2; exit 2; }
APP="$1" OUT="$2"
[[ -d "$APP" && ! -L "$APP" && "$(basename "$APP")" == "$APP_NAME.app" ]] || die "'$APP' is not a $APP_NAME.app folder"
[[ "$OUT" == *.dmg && -d "$(dirname "$OUT")" ]] || die "'$OUT' is not a .dmg path in an existing folder"
for file in Resources/dmg/DS_Store Resources/dmg/background.tiff; do
  [[ -s "$file" ]] || die "$file is missing (scripts/make-dmg-layout.sh makes it)"
done

WORK="$(mktemp -d)"
mounted=0 finished=0
cleanup() {
  (( finished )) || rm -f "$OUT"   # no half-made image stays behind; first, as a later step here can fail
  if (( mounted )); then hdiutil detach "$WORK/mnt" -quiet || hdiutil detach "$WORK/mnt" -force -quiet || true; fi
  rm -rf "$WORK" || true
}
trap cleanup EXIT

# hdiutil fails now and then on a busy machine ("Resource busy"), for example while macOS still scans a
# new file. A failed try leaves nothing that the next one uses, so more tries cost only time. A release
# must not fail for this after its approval. hdiutil's own message stays visible (no -quiet).
try5() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if "$@" > /dev/null; then return 0; fi
    echo "note: hdiutil failed (attempt $attempt of 5)" >&2
    (( attempt == 5 )) || sleep $(( attempt * 10 ))
  done
  return 1
}

# 1. The volume, as files. The name of the volume must be "$APP_NAME": the layout finds its picture by it.
#    ditto copies the app without extended attributes, so no quarantine flag of this Mac goes into the image.
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
ditto --norsrc --noextattr --noqtn --noacl "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp Resources/dmg/DS_Store "$STAGE/.DS_Store"
cp Resources/dmg/background.tiff "$STAGE/.background/background.tiff"

# 2. The image: HFS+ (the layout was made on HFS+), compressed and read-only.
create() { rm -f "$OUT"; hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$OUT"; }
try5 create || die "hdiutil could not create $OUT"

# 3. Check the image as a user gets it: exactly these entries, the link, the window files, and the very
#    same app (every file compared, then its signature). The mount point is private to this run, so a
#    volume "$APP_NAME" that is already open on this Mac cannot answer instead.
mkdir "$WORK/mnt"
try5 hdiutil attach "$OUT" -readonly -nobrowse -noautoopen -mountpoint "$WORK/mnt" \
  || die "hdiutil could not mount $OUT"
mounted=1
found="$(cd "$WORK/mnt" && find . -mindepth 1 ! -path "./$APP_NAME.app/*" | LC_ALL=C sort)"
expected="./.DS_Store
./.background
./.background/background.tiff
./Applications
./$APP_NAME.app"
if [[ "$found" != "$expected" ]]; then
  echo "$found" >&2
  die "the image does not hold exactly the expected entries (listed above)"
fi
[[ -L "$WORK/mnt/Applications" && "$(readlink "$WORK/mnt/Applications")" == /Applications ]] \
  || die "Applications in the image is not a link to /Applications"
cmp -s Resources/dmg/DS_Store "$WORK/mnt/.DS_Store" || die "the layout in the image differs from Resources/dmg/DS_Store"
cmp -s Resources/dmg/background.tiff "$WORK/mnt/.background/background.tiff" \
  || die "the picture in the image differs from Resources/dmg/background.tiff"
diff -r -q "$APP" "$WORK/mnt/$APP_NAME.app" >&2 || die "the app in the image differs from $APP"
codesign --verify --strict "$WORK/mnt/$APP_NAME.app" || die "the signature of the app in the image does not verify"

try5 hdiutil detach "$WORK/mnt" || die "hdiutil could not eject $OUT"
mounted=0
finished=1
echo "Made $OUT"
