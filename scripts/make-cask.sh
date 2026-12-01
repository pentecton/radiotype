#!/usr/bin/env bash
# Writes the Homebrew cask of a release to dist/<token>.rb.
#   usage: scripts/make-cask.sh <version> <SHA-256 of the release zip>
# bundle.sh --notarize runs this. Copy the file into Casks/ of the tap repository.
# The release has the tag v<version> and holds
# the zip under the name that bundle.sh gave it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"

(( $# == 2 )) || { echo "usage: $0 <version> <sha256 of the release zip>" >&2; exit 2; }
version="$1" sha="$2"

# Every value below becomes Ruby source inside double quotes. Each one may hold only
# characters that Ruby reads as plain text there: no quote, backslash or #.
check() {   # check <name> <value> <pattern>
  [[ "$2" =~ $3 ]] || { echo "error: $1 '$2' does not match $3" >&2; exit 1; }
}
check version    "$version"    '^[0-9]+\.[0-9]+\.[0-9]+$'
check sha256     "$sha"        '^[0-9a-f]{64}$'
check REPO_URL   "$REPO_URL"   "$REPO_URL_PATTERN"
check BUNDLE_ID  "$BUNDLE_ID"  '^[A-Za-z0-9.-]+$'
check CASK_TOKEN "$CASK_TOKEN" '^[a-z0-9]+(-[a-z0-9]+)*$'
check APP_NAME   "$APP_NAME"   '^[A-Za-z0-9]+$'
check RELEASE_ZIP "$RELEASE_ZIP" '^[A-Za-z0-9.-]+\.zip$'

mkdir -p dist
CASK="dist/$CASK_TOKEN.rb"
# #{version} is Ruby's own placeholder, not a shell one: the cask fills it in.
# "depends_on macos: :sequoia" means macOS 15 or later. Homebrew 7 deprecates the old form ">= :sequoia".
cat > "$CASK" <<CASK
cask "$CASK_TOKEN" do
  version "$version"
  sha256 "$sha"

  url "$REPO_URL/releases/download/v#{version}/$RELEASE_ZIP"
  name "$APP_NAME"
  desc "Offline push-to-talk dictation"
  homepage "$REPO_URL"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "$APP_NAME.app"

  zap trash: [
    "~/Library/Application Support/$APP_NAME",
    "~/Library/Preferences/$BUNDLE_ID.plist",
  ]
end
CASK
echo "Wrote $CASK"
