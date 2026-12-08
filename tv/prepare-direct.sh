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
xcodegen generate --spec direct.yml
