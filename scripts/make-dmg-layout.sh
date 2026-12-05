#!/usr/bin/env bash
# Makes the two files that give the disk image of a release its window (scripts/make-dmg.sh copies them):
#   Resources/dmg/background.tiff   the picture behind the icons, at 1x and 2x, drawn from background.svg
#   Resources/dmg/DS_Store          the layout of the window, as Finder writes it (.DS_Store on the volume)
#   usage: scripts/make-dmg-layout.sh
# Run it on your Mac after a change to background.svg or to a number below, then commit both files.
# It is not part of a build or a release: the sign job of the pipeline runs no Finder and no Swift.
# Finder reads DS_Store as data. It holds the numbers below and an alias that finds the picture on the
# volume "RadioType" at .background/background.tiff. So the volume name of the image must stay "RadioType".
# It needs Finder, and the permission for this terminal to control Finder (System Settings, Privacy &
# Security, Automation). It mounts a scratch image at /Volumes/RadioType, so no other volume may use that name.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"
require_macos

# The window, in points. Bounds: left, top, right, bottom on the screen. 600 x 428 is the 600 x 400 of
# the picture plus the title bar. Positions are the centres of the icons, from the top left of the window.
BOUNDS=(200 120 800 548)
ICON_SIZE=128
TEXT_SIZE=12
APP_POSITION=(160 176)
APPLICATIONS_POSITION=(440 176)

VOLUME="/Volumes/$APP_NAME"
[[ ! -e "$VOLUME" ]] || { echo "error: $VOLUME is in use; eject it first" >&2; exit 1; }

WORK="$(mktemp -d)"
device=""
cleanup() {
  if [[ -n "$device" ]]; then hdiutil detach "$device" -quiet || hdiutil detach "$device" -force -quiet || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# 1. The picture: one TIFF that holds the 1x and the 2x image. Finder shows the 2x one on a Retina display.
swift scripts/make-dmg-background.swift Resources/dmg/background.svg "$WORK"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$WORK/background.tiff"

# 2. A writable image with the entries of a release image. Finder stores positions by name, so an empty
#    folder stands in for the app. HFS+, as in a release: a layout made on APFS can lose its picture.
#    The picture is on the volume before Finder is told to use it.
mkdir -p "$WORK/stage/.background" "$WORK/stage/$APP_NAME.app"
ln -s /Applications "$WORK/stage/Applications"
cp "$WORK/background.tiff" "$WORK/stage/.background/background.tiff"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$WORK/stage" -fs HFS+ -format UDRW -size 20m \
  "$WORK/layout.dmg"
device="$(hdiutil attach "$WORK/layout.dmg" -noautoopen | awk '/^\/dev\/disk/ { print $1; exit }')"
[[ -n "$device" && -d "$VOLUME" ]] || { echo "error: the scratch image did not mount at $VOLUME" >&2; exit 1; }

# 3. Finder sets the window. The numbers reach the script as arguments, never as text inside it.
#    Finder writes .DS_Store when the window closes; the second open and close makes sure that it does.
cat > "$WORK/layout.applescript" <<'APPLESCRIPT'
on run argv
	set n to {}
	repeat with i from 2 to count of argv
		set end of n to ((item i of argv) as integer)
	end repeat
	tell application "Finder"
		tell disk (item 1 of argv)
			open
			set current view of container window to icon view
			set toolbar visible of container window to false
			set statusbar visible of container window to false
			set bounds of container window to {item 1 of n, item 2 of n, item 3 of n, item 4 of n}
			set opts to icon view options of container window
			set arrangement of opts to not arranged
			set icon size of opts to item 5 of n
			set text size of opts to item 6 of n
			set position of item ((item 1 of argv) & ".app") of container window to {item 7 of n, item 8 of n}
			set position of item "Applications" of container window to {item 9 of n, item 10 of n}
			set background picture of opts to file ".background:background.tiff"
			close
			open
			update without registering applications
			delay 2
			close
		end tell
	end tell
end run
APPLESCRIPT
osascript "$WORK/layout.applescript" "$APP_NAME" "${BOUNDS[@]}" "$ICON_SIZE" "$TEXT_SIZE" \
  "${APP_POSITION[@]}" "${APPLICATIONS_POSITION[@]}" &
script_pid=$!
( sleep 90; kill "$script_pid" 2>/dev/null ) &
watchdog=$!
disown "$watchdog"   # no "Terminated" line when it is stopped below
if ! wait "$script_pid"; then
  echo "error: Finder did not set the window (see above; it may need Automation for this terminal, or it took over 90 s)" >&2
  exit 1
fi
kill "$watchdog" 2>/dev/null || true

for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$VOLUME/.DS_Store" ]] && break; sleep 1; done
[[ -s "$VOLUME/.DS_Store" ]] || { echo "error: Finder did not write $VOLUME/.DS_Store" >&2; exit 1; }
sync

# 4. Both files go into the repository.
cp "$WORK/background.tiff" Resources/dmg/background.tiff
cp "$VOLUME/.DS_Store" Resources/dmg/DS_Store
shasum -a 256 Resources/dmg/background.tiff Resources/dmg/DS_Store
echo "Next: scripts/make-dmg.sh <app> <out.dmg>, open the image, look at the window, then commit both files."
