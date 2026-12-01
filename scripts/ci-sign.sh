#!/usr/bin/env bash
# The sign job of the release pipeline (.github/workflows/release.yml). It runs on a fresh GitHub runner
# that has compiled nothing. It takes the app that the build job made, checks that it is that app and
# nothing more, and signs and notarizes it (scripts/sign.sh). The release files appear in dist/.
#   usage: /bin/bash scripts/ci-sign.sh <path to RadioType-unsigned.tar>
# Environment:
#   UNSIGNED_SHA256                                    the SHA-256 of the tar, as the build job reported it
#   GITHUB_REF_NAME, GITHUB_SHA, GITHUB_SERVER_URL, GITHUB_REPOSITORY   set by GitHub: the tag, its commit, the project
#   APPLE_TEAM_ID                                      a variable of the "release" environment
#   P12_BASE64, P12_PASSWORD                           secrets: the Developer ID certificate with its key
#   NOTARY_KEY_BASE64, NOTARY_KEY_ID, NOTARY_ISSUER    secrets: the App Store Connect API key
set -euo pipefail
# Only the tools of macOS itself: nothing that Homebrew or another installer put on the runner.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for name in UNSIGNED_SHA256 GITHUB_REF_NAME GITHUB_SHA GITHUB_SERVER_URL GITHUB_REPOSITORY APPLE_TEAM_ID \
            P12_BASE64 P12_PASSWORD NOTARY_KEY_BASE64 NOTARY_KEY_ID NOTARY_ISSUER; do
  [[ -n "${!name:-}" ]] || { echo "error: $name is not set" >&2; exit 1; }
done
export REPO_URL="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
source "$ROOT/scripts/config.sh"

die() { echo "error: $*" >&2; exit 1; }

(( $# == 1 )) || { echo "usage: $0 <path to $APP_NAME-unsigned.tar>" >&2; exit 2; }
[[ -f "$1" && ! -L "$1" ]] || die "'$1' is not a plain file"
TAR="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$ROOT"

[[ "$GITHUB_REF_NAME" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the tag '$GITHUB_REF_NAME' is not of the form v1.2.3"
[[ "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ ]] || die "GITHUB_SHA '$GITHUB_SHA' is not a commit"
[[ "$UNSIGNED_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "UNSIGNED_SHA256 '$UNSIGNED_SHA256' is not a SHA-256"

# 1. The file is the one that the build job made. The digest came through the job outputs, not with the file.
actual="$(shasum -a 256 "$TAR" | cut -d' ' -f1)"
[[ "$actual" == "$UNSIGNED_SHA256" ]] || die "the tar has SHA-256 $actual, but the build job reported $UNSIGNED_SHA256"

# Everything secret or temporary lives in one folder. The trap removes it, the keychain and the
# change to the keychain search list, also when a step fails.
WORK="$(mktemp -d)"
KEYCHAIN="$WORK/sign.keychain-db"
old_keychains=() search_list_changed=0
cleanup() {
  if (( search_list_changed )); then
    security list-keychains -d user -s ${old_keychains[@]+"${old_keychains[@]}"} || true
  fi
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# 2. The archive holds the app and nothing else: exactly these entries, each a plain file or a folder.
#    A helper program, a library or a symbolic link that a build step added would stop the release here.
#    tar restores no extended attributes and no ACLs, so the app holds only what the listing shows.
mkdir "$WORK/app"
tar --no-mac-metadata --no-xattrs --no-acls -xf "$TAR" -C "$WORK/app"
APP="$WORK/app/$APP_NAME.app"
expected="./$APP_NAME.app
./$APP_NAME.app/Contents
./$APP_NAME.app/Contents/Info.plist
./$APP_NAME.app/Contents/MacOS
./$APP_NAME.app/Contents/MacOS/$APP_NAME
./$APP_NAME.app/Contents/Resources
./$APP_NAME.app/Contents/Resources/AppIcon.icns
./$APP_NAME.app/Contents/Resources/LICENSE-whisper.cpp.txt
./$APP_NAME.app/Contents/Resources/LICENSE.txt
./$APP_NAME.app/Contents/Resources/NOTICE.txt
./$APP_NAME.app/Contents/_CodeSignature
./$APP_NAME.app/Contents/_CodeSignature/CodeResources"
found="$(cd "$WORK/app" && find . -mindepth 1 | LC_ALL=C sort)"
if [[ "$found" != "$expected" ]]; then
  echo "$found" >&2
  die "the archive does not hold exactly the files of $APP_NAME.app (listed above)"
fi
odd="$(find "$WORK/app" ! -type f ! -type d)"
[[ -z "$odd" ]] || die "the archive holds entries that are not plain files or folders: $odd"

# 3. The app is this project's app, at this tag and this commit, for Apple Silicon only.
plist() { plutil -extract "$1" raw "$APP/Contents/Info.plist"; }
[[ "$(plist CFBundleIdentifier)" == "$BUNDLE_ID" ]] || die "the bundle ID is '$(plist CFBundleIdentifier)', expected $BUNDLE_ID"
[[ "$(plist CFBundleExecutable)" == "$APP_NAME" ]] || die "the executable is '$(plist CFBundleExecutable)', expected $APP_NAME"
[[ "v$(plist CFBundleShortVersionString)" == "$GITHUB_REF_NAME" ]] \
  || die "the app has version $(plist CFBundleShortVersionString), but the tag is $GITHUB_REF_NAME"
[[ "$(plist RTSourceCommit)" == "${GITHUB_SHA:0:12}" ]] \
  || die "the app was built from '$(plist RTSourceCommit)', but the tag is at ${GITHUB_SHA:0:12}"
[[ "$(plist RTProjectURL)" == "$REPO_URL" ]] || die "the app names the project '$(plist RTProjectURL)', expected $REPO_URL"
archs="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
[[ "$archs" == "arm64" ]] || die "the executable is for '$archs', expected arm64"

# 4. A keychain for this job only, with a password that exists only in this process. The certificate
#    and its key go in, and only codesign may use the key. (security takes passwords as arguments
#    only. On this runner no other program runs that could read them.)
base64 --decode -o "$WORK/identity.p12" <<<"$P12_BASE64"
[[ -s "$WORK/identity.p12" ]] || die "P12_BASE64 does not decode to a file"
keychain_password="$(uuidgen)$(uuidgen)"
security create-keychain -p "$keychain_password" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$keychain_password" "$KEYCHAIN"
security import "$WORK/identity.p12" -P "$P12_PASSWORD" -t cert -f pkcs12 -k "$KEYCHAIN" -T /usr/bin/codesign
rm -f "$WORK/identity.p12"
security set-key-partition-list -S apple-tool:,apple: -k "$keychain_password" "$KEYCHAIN" >/dev/null
# The keychain must hold exactly one Developer ID Application certificate. Its SHA-1 hash names the
# identity for codesign, so no other certificate with a similar name can be picked.
hashes="$(security find-certificate -a -c "Developer ID Application:" -Z "$KEYCHAIN" | sed -n 's/^SHA-1 hash: //p')"
[[ "$hashes" =~ ^[0-9A-F]{40}$ ]] || die "the certificate file must hold exactly one Developer ID Application certificate"
# codesign finds an identity only in a keychain on the search list. Put this one in front; cleanup restores the list.
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"; line="${line#\"}"; line="${line%\"}"
  [[ -z "$line" ]] || old_keychains+=("$line")
done < <(security list-keychains -d user)
search_list_changed=1
security list-keychains -d user -s "$KEYCHAIN" ${old_keychains[@]+"${old_keychains[@]}"}

# 5. The API key for the notary service, as a file that only this user can read.
base64 --decode -o "$WORK/notary-key.p8" <<<"$NOTARY_KEY_BASE64"
grep -q -- '-----BEGIN PRIVATE KEY-----' "$WORK/notary-key.p8" || die "NOTARY_KEY_BASE64 does not decode to a .p8 private key"

# 6. Sign, notarize, staple and pack. sign.sh gets the names of the keychain and the key file, not the secrets.
unset P12_BASE64 P12_PASSWORD NOTARY_KEY_BASE64 keychain_password
SIGN_IDENTITY="$hashes" SIGN_KEYCHAIN="$KEYCHAIN" NOTARY_KEY_FILE="$WORK/notary-key.p8" NOTARY_PROFILE="" \
  scripts/sign.sh --notarize "$APP"
