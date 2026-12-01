#!/usr/bin/env bash
# Tags the commit of origin/main with the version in its Resources/Info.plist and pushes only that tag, which starts
# the release workflow. The version comes from the file, so the tag and the app cannot disagree.
#   usage: scripts/push-tag.sh   (or: make tag)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"

git fetch --quiet origin main
commit="$(git rev-parse origin/main)"
version="$(plist_version "$commit")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || { echo "error: Resources/Info.plist on origin/main has no version of the form 1.2.3 ('$version')" >&2; exit 1; }
tag="v$version"

if git rev-parse --verify --quiet "refs/tags/$tag" >/dev/null \
   || [[ -n "$(git ls-remote --tags origin "refs/tags/$tag")" ]]; then
  echo "error: $tag exists already. Raise the version in Resources/Info.plist, merge it to main, then run this again." >&2
  exit 1
fi

echo "Tagging origin/main (${commit:0:7}) as $tag, the version in its Resources/Info.plist."
git tag -m "$tag" "$tag" "$commit"   # -m: your tags may be signed, and a signed tag needs a message
git push origin "refs/tags/$tag"
