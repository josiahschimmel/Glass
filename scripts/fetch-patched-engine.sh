#!/bin/bash
# Rear-speaker test branch only: clones AetherEngine 7.83.1 into Vendor/AetherEngine
# (git-ignored), checks the commit, and applies the `.rearsAndFront` tap patch.
# Packages/GlassPlayback points at that folder. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")/.."

URL="https://github.com/superuser404notfound/AetherEngine"
TAG="7.83.1"
COMMIT="83ca75107dd41c6925bcefb479accccac3ded7d7"
DIR="Vendor/AetherEngine"
PATCH="$PWD/Packages/GlassPlayback/Patches/aetherengine-7.83.1-rears-tap.patch"
STAMP="$DIR/.git/glass-patch"
WANT="$COMMIT $(git hash-object "$PATCH")"

if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$WANT" ]; then
  echo "AetherEngine $TAG with the rears tap is ready in $DIR"
  exit 0
fi

rm -rf "$DIR"
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$URL" "$DIR"
GOT="$(git -C "$DIR" rev-parse HEAD)"
if [ "$GOT" != "$COMMIT" ]; then
  echo "error: AetherEngine $TAG is $GOT, expected $COMMIT" >&2
  rm -rf "$DIR"
  exit 1
fi
git -C "$DIR" apply --check "$PATCH"
git -C "$DIR" apply "$PATCH"
echo "$WANT" > "$STAMP"
echo "AetherEngine $TAG ($COMMIT) patched in $DIR"
