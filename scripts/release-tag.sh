#!/usr/bin/env bash
# Decides whether a tag may become a release. The build job of the release pipeline runs this first,
# in a checkout of the tag with the whole history (fetch-depth: 0).
#   usage: scripts/release-tag.sh <tag>
# The rules are in may_release below. To change what may be released, change that function.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"

(( $# == 1 )) || { echo "usage: $0 <tag>" >&2; exit 2; }
tag="$1"
# The full name of the ref. The short name origin/main would also match a tag that someone named "origin/main".
RELEASE_BRANCH=refs/remotes/origin/main

# Prints one line for each rule that the tag breaks. No output means that the tag may become a release.
may_release() {
  local version head tagged
  # 1. Only v<major>.<minor>.<patch>. No pre-release names: every release is one that users install.
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "the tag '$tag' is not of the form v1.2.3"; return; }
  # 2. The tag names the version that the app shows.
  version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
  [[ "$tag" == "v$version" ]] || echo "the tag '$tag' is not the version in Resources/Info.plist ('$version')"
  # 3. The checkout is the commit of the tag.
  head="$(git rev-parse HEAD)"
  tagged="$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}" || true)"
  [[ "$head" == "$tagged" ]] || echo "the checkout ($head) is not the commit of the tag '$tag' (${tagged:-no such tag})"
  # 4. The commit is on the main branch, so a release holds only what was merged.
  git merge-base --is-ancestor "$head" "$RELEASE_BRANCH" 2>/dev/null \
    || echo "the commit $head is not on $RELEASE_BRANCH"
}

broken="$(may_release)"
if [[ -n "$broken" ]]; then
  echo "error: '$tag' may not become a release:" >&2
  echo "$broken" >&2
  exit 1
fi
echo "release-tag: OK ($tag at $(git rev-parse HEAD))"
