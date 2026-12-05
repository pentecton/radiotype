#!/usr/bin/env bash
# Signs an app that bundle.sh has built. With --notarize, it also notarizes and staples the app, and writes
# the files of a release to dist/: RadioType-macos-arm64.zip (RELEASE_ZIP in config.sh), the Homebrew cask
# (scripts/make-cask.sh), the disk image RadioType-macos-arm64.dmg (RELEASE_DMG, scripts/make-dmg.sh),
# signed, notarized and stapled too, and a .sha256 for the zip and the image. If a step fails, none of them stays.
#   usage: scripts/sign.sh [--notarize] <path to RadioType.app>
# bundle.sh runs this on your Mac. The release pipeline runs it in its sign job (scripts/ci-sign.sh).
# Configuration, from scripts/config.sh or the environment:
#   SIGN_IDENTITY   "-" (ad hoc), or a Developer ID Application identity: its name or its SHA-1 hash
#   SIGN_KEYCHAIN   optional: the keychain that holds the identity
#   APPLE_TEAM_ID   the team of the Developer ID. --notarize checks the signature against it.
#   Notary credentials, one of:
#     NOTARY_PROFILE                                  a notarytool keychain profile (on your Mac)
#     NOTARY_KEY_FILE, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (in the pipeline)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"

die() { echo "error: $*" >&2; exit 1; }

notarize=0
if [[ "${1:-}" == "--notarize" ]]; then notarize=1; shift; fi
(( $# == 1 )) || { echo "usage: $0 [--notarize] <path to $APP_NAME.app>" >&2; exit 2; }
APP="$1"
[[ -d "$APP" && ! -L "$APP" && "$(basename "$APP")" == "$APP_NAME.app" ]] || die "'$APP' is not a $APP_NAME.app folder"

# Everything that --notarize needs is checked here, before anything is signed or sent to Apple.
if (( notarize )); then
  [[ "$SIGN_IDENTITY" != "-" ]] || die "--notarize needs a Developer ID SIGN_IDENTITY, not ad hoc"
  # The next two values go into the text of a code requirement, between double quotes.
  [[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "APPLE_TEAM_ID '$APPLE_TEAM_ID' is not a 10-character team ID"
  [[ "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ ]] || die "BUNDLE_ID '$BUNDLE_ID' contains characters outside [A-Za-z0-9.-]"
  [[ "$REPO_URL" =~ $REPO_URL_PATTERN ]] || die "REPO_URL '$REPO_URL' is not of the form https://github.com/<owner>/<name>"
  version="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version '$version' of the app is not of the form 1.2.3"
  if [[ -n "$NOTARY_KEY_FILE" ]]; then
    [[ -f "$NOTARY_KEY_FILE" ]] || die "NOTARY_KEY_FILE '$NOTARY_KEY_FILE' is not a file"
    [[ "$NOTARY_KEY_ID" =~ ^[A-Za-z0-9]+$ ]] || die "NOTARY_KEY_ID is missing or is not alphanumeric"
    [[ "$NOTARY_ISSUER" =~ ^[0-9a-fA-F-]{36}$ ]] || die "NOTARY_ISSUER is missing or is not a UUID"
    notary_args=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  elif [[ "$NOTARY_PROFILE" =~ ^[A-Za-z0-9._-]+$ ]]; then
    notary_args=(--keychain-profile "$NOTARY_PROFILE")
  else
    die "--notarize needs NOTARY_PROFILE (letters, digits, '.', '_', '-') or NOTARY_KEY_FILE, NOTARY_KEY_ID and NOTARY_ISSUER"
  fi
fi

sign_args=(--force --options runtime --entitlements Resources/RadioType.entitlements --sign "$SIGN_IDENTITY")
[[ "$SIGN_IDENTITY" == "-" ]] || sign_args+=(--timestamp)
[[ -z "$SIGN_KEYCHAIN" ]] || sign_args+=(--keychain "$SIGN_KEYCHAIN")
codesign "${sign_args[@]}" "$APP"
codesign --verify --strict --verbose=2 "$APP"
echo "Signed $APP (identity: $SIGN_IDENTITY)"
(( notarize )) || exit 0

# The signature must be what a release claims to be: this bundle ID, signed with a Developer ID
# certificate (the two Apple certificate fields) of the expected team. An ad hoc signature, a
# self-signed certificate or the Developer ID of another team fails here, before Apple sees the app.
requirement="anchor apple generic and identifier \"$BUNDLE_ID\""
requirement+=" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
requirement+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
requirement+=" and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\""
codesign --verify --strict -R="$requirement" "$APP" \
  || die "the signature is not a Developer ID signature of team $APPLE_TEAM_ID for $BUNDLE_ID"

ZIP_NAME="$RELEASE_ZIP" DMG_NAME="$RELEASE_DMG"
ZIP="dist/$ZIP_NAME" DMG="dist/$DMG_NAME"
mkdir -p dist
# Also those of other versions.
rm -f "dist/$APP_NAME"*.zip "dist/$APP_NAME"*.zip.sha256 "dist/$APP_NAME"*.dmg "dist/$APP_NAME"*.dmg.sha256 "dist/$CASK_TOKEN.rb"
# A release has every file or none: if a step below fails, the files that it made so far go.
outputs_complete=0
remove_outputs() { (( outputs_complete )) || rm -f "$ZIP" "$ZIP.sha256" "$DMG" "$DMG.sha256" "dist/$CASK_TOKEN.rb"; }
trap remove_outputs EXIT

# notarytool prints one JSON object at the end. Only the status "Accepted" lets the release go on.
# In this mode it prints nothing before that, so say what the wait is. A release sends two files, the zip
# and the disk image, and the sign job has 60 minutes: each wait stops after 25.
notarize() {
  local file="$1" result status id
  echo "Sending $file to Apple's notary service. Nothing more appears until Apple answers:"
  echo "usually a few minutes, at most 25. To watch: xcrun notarytool history (with the same credentials)"
  result="$(mktemp)"
  xcrun notarytool submit "$file" "${notary_args[@]}" --wait --timeout 25m --output-format json > "$result" || true
  status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
  id="$(plutil -extract id raw -o - "$result" 2>/dev/null || true)"
  if [[ "$status" != "Accepted" ]]; then
    echo "error: notarization of $file did not succeed (status: '${status:-none}'). notarytool printed:" >&2
    cat "$result" >&2; echo >&2
    # The notary log names the files and the reasons. The id goes on a command line, so it must be a UUID.
    if [[ "$id" =~ ^[0-9a-fA-F-]{36}$ ]]; then xcrun notarytool log "$id" "${notary_args[@]}" >&2 || true; fi
    rm -f "$result"
    exit 1
  fi
  rm -f "$result"
}

# Right after "Accepted", Apple's ticket service may not serve the new ticket yet ("Record not found"), and
# stapler fails. A release must not fail for this after its approval, so stapling tries five times.
staple() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if xcrun stapler staple "$1"; then return 0; fi
    echo "note: stapling $1 failed (attempt $attempt of 5)" >&2
    (( attempt == 5 )) || sleep $(( attempt * 15 ))
  done
  return 1
}

ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP"

# Staple the ticket, then check the result. Two checks decide: the ticket in the app is valid, and the
# signature meets the requirement "notarized". Neither depends on the Gatekeeper settings of this Mac.
# The verdict of Gatekeeper itself is printed for the record: on a Mac with default settings it reads
# "source=Notarized Developer ID".
staple "$APP" || die "the ticket could not be stapled to the app"
xcrun stapler validate "$APP"
codesign --verify --strict -R="notarized" --check-notarization "$APP" || die "the app is not notarized"
spctl --assess --type execute -vv "$APP" 2>&1 || echo "note: Gatekeeper on this Mac does not accept the app (see the lines above)"

# The zip of the release holds the stapled app.
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd dist && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")
cat "$ZIP.sha256"
scripts/make-cask.sh "$version" "$(cut -d' ' -f1 "$ZIP.sha256")"

# The disk image holds the same stapled app: make-dmg.sh compares every file of the app in the image with
# this one. The image gets its own Developer ID signature, notarization and ticket, so Gatekeeper accepts
# the image itself when it opens, also before the app is copied out of it.
scripts/make-dmg.sh "$APP" "$DMG"
dmg_args=(--force --sign "$SIGN_IDENTITY" --timestamp --identifier "$BUNDLE_ID.dmg")
[[ -z "$SIGN_KEYCHAIN" ]] || dmg_args+=(--keychain "$SIGN_KEYCHAIN")
codesign "${dmg_args[@]}" "$DMG"
dmg_requirement="anchor apple generic and identifier \"$BUNDLE_ID.dmg\""
dmg_requirement+=" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
dmg_requirement+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
dmg_requirement+=" and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\""
codesign --verify --strict -R="$dmg_requirement" "$DMG" \
  || die "the signature of the image is not a Developer ID signature of team $APPLE_TEAM_ID"
notarize "$DMG"
staple "$DMG" || die "the ticket could not be stapled to the image"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature -vv "$DMG" 2>&1 \
  || echo "note: Gatekeeper on this Mac does not accept the image (see the lines above)"
(cd dist && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
cat "$DMG.sha256"
outputs_complete=1
