#!/usr/bin/env bash
# Audits .github/workflows with zizmor: actions pinned to a commit, no template injection, least permissions,
# no credentials left in the checkout, no cache in the release. Runs on Linux, locally and in CI.
# zizmor comes from PyPI at the version and hashes in zizmor-requirements.txt, as a prebuilt wheel only, into
# a virtual environment of its own outside the repository. --offline: no GitHub API, so no token is needed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ "$(uname)" != Linux ]]; then
  echo "error: zizmor runs on Linux (locally or in CI), not on $(uname)" >&2
  exit 1
fi

REQS=scripts/zizmor-requirements.txt
version="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()[:16])' "$REQS")"
venv="${XDG_CACHE_HOME:-$HOME/.cache}/radiotype/zizmor-$version"   # a new pin gets a new environment

if [[ ! -x "$venv/bin/zizmor" ]]; then
  rm -rf "$venv"
  python3 -m venv "$venv"
  "$venv/bin/pip" install --quiet --disable-pip-version-check --require-hashes --only-binary=:all: --no-deps -r "$REQS"
fi
"$venv/bin/zizmor" --offline --config .github/zizmor.yml .github/workflows
