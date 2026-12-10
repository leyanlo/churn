#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Use Shairplay's Classic receiver interoperability resource only in the private build.
src=.build/shairplay
rev=096b61ad14c90169f438e690d096e3fcf87e504e
if [[ ! -d $src/.git ]]; then
    git clone --no-checkout https://github.com/juhovh/shairplay.git "$src"
    git -C "$src" checkout --detach "$rev"
fi
test "$(git -C "$src" rev-parse HEAD)" = "$rev"
git -C "$src" diff --exit-code --quiet HEAD -- airport.key

# Use the license texts from the same checkout as the statically linked renderer.
renderer=.build/projectm
if [[ ! -f "$renderer/vendor/projectm-eval/LICENSE.md" ]]; then
    echo "Run ./build-engine.sh appletvos or ./build-engine.sh appletvsimulator first." >&2
    exit 1
fi
{
    cat Notices/Credits.txt
    printf '\n\nprojectM 4.1.8\n\n'
    cat "$renderer/COPYING" "$renderer/LICENSE.txt"
    printf '\n\nprojectM-eval\n\n'
    cat "$renderer/vendor/projectm-eval/LICENSE.md"
    printf '\n\nHLSLParser\n\n'
    cat "$renderer/vendor/hlslparser/LICENSE"
    printf '\n\nGLM 0.9.9.0\n\n'
    cat Notices/GLM.txt
    printf '\n\nETC1 utilities in SOIL2\nCopyright 2009 Google Inc.\n'
    cat Notices/Apache-2.0.txt
} > .build/ThirdPartyNotices.txt
xcodegen generate
