#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x .build/tools/bin/cmake ]]; then export PATH="$PWD/.build/tools/bin:$PATH"; fi
sdk=${1:-appletvos}
case "$sdk" in
    appletvos) target=arm64-apple-tvos17.0 ;;
    appletvsimulator) target="$(uname -m)-apple-tvos17.0-simulator" ;;
    *) exit 2 ;;
esac
src=.build/projectm
if [[ ! -d $src/.git ]]; then
    git clone --depth 1 --branch v4.1.8 https://github.com/projectM-visualizer/projectm.git "$src"
fi
test "$(git -C "$src" rev-parse HEAD)" = 4967dc003e5206d7df3ff447287f7609c47d2343
git -C "$src" submodule update --init --depth 1
if ! git -C "$src" apply --reverse --check "$PWD/projectm.patch" 2>/dev/null; then
    git -C "$src" apply "$PWD/projectm.patch"
fi
out="$PWD/.build/$sdk"
flags="-target $target -DGLES_SILENCE_DEPRECATION"
cmake -S "$src" -B "$out" -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=Darwin \
  -DCMAKE_OSX_SYSROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" \
  -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" \
  -DCMAKE_INSTALL_PREFIX="$out/install" -DENABLE_GLES=ON -DENABLE_PLAYLIST=OFF \
  -DBUILD_SHARED_LIBS=OFF -DENABLE_SYSTEM_PROJECTM_EVAL=OFF
cmake --build "$out" --parallel 6
cmake --install "$out"
