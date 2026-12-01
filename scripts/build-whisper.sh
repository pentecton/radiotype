#!/usr/bin/env bash
# Builds the pinned whisper.cpp as static libraries into .build/whisper/{lib,include}.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/config.sh"
cd "$ROOT"

require_macos
check_whisper_pin
# Checked before anything is deleted, so a missing tool never costs a working build.
if ! command -v cmake >/dev/null; then
  echo "error: cmake not found; nothing was changed" >&2
  exit 1
fi

# Start from nothing. Objects built from another whisper.cpp commit must not survive, and SwiftPM does not
# notice when the static libraries it links have changed, so its products go too.
rm -rf .build

# GGML_CCACHE=OFF: ggml does not go looking for ccache or sccache to compile through.
cmake -S Vendor/whisper.cpp -B .build/whisper-build \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF \
  -DWHISPER_COREML=OFF -DWHISPER_CURL=OFF -DWHISPER_SDL2=OFF \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DGGML_CCACHE=OFF
cmake --build .build/whisper-build --config Release -j
cmake --install .build/whisper-build --prefix .build/whisper

# bundle.sh compares this with the pin to decide whether the libraries are current.
echo "$WHISPER_COMMIT" > .build/whisper/.commit
