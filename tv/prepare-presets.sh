#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Optional private build. Keep third-party presets out of the source tree in Git.
url=https://github.com/projectM-visualizer/presets-cream-of-the-crop
rev=0180df21f5e0bd39b9060cc5de420ed2f1f9e509
repo=.build/cream-of-the-crop
dest=Presets/Community
mkdir -p .build
if [[ ! -d "$repo/.git" ]]; then
    git init -q "$repo"
fi
if ! git -C "$repo" cat-file -e "$rev^{commit}" 2>/dev/null; then
    git -C "$repo" fetch --depth=1 "$url.git" "$rev"
fi

stage=$(mktemp -d .build/Community.XXXXXX)
trap 'rm -rf "$stage"' EXIT
count=0
while IFS= read -r path || [[ -n $path ]]; do
    name=${path##*/}
    if [[ $name != *.milk || -e "$stage/$name" || -e "Presets/$name" ]]; then
        echo "Invalid or duplicate preset: $path" >&2
        exit 1
    fi
    git -C "$repo" show "$rev:$path" > "$stage/$name"
    count=$((count + 1))
done < community-presets.txt
[[ $count -gt 0 ]]
{
    printf 'Cream of the Crop, curated by ISOSCELES\n%s/tree/%s\n\n' "$url" "$rev"
    git -C "$repo" show "$rev:LICENSE.md"
    printf '\n\n'
    cat community-presets.txt
} > "$stage/Credits.txt"

if [[ -d "$dest" ]] && diff -qr "$stage" "$dest" >/dev/null; then
    echo "All $count community presets are up to date."
    exit 0
fi
if [[ -e "$dest" ]]; then
    # Keep a previous selection, including any local edits, outside the app bundle.
    backup=$(mktemp -d .build/PreviousPresets.XXXXXX)
    mv "$dest" "$backup/"
    echo "Previous selection saved in $backup"
fi
mv "$stage" "$dest"
trap - EXIT
echo "Installed $count community presets. Rebuild Churn to use them."
