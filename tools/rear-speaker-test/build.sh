#!/bin/bash
# Builds and tests the laptop program on Linux, then cross-compiles the Windows
# one: build.sh [output folder]. Needs g++, python3 and pip.
#   miniaudio 0.11 (public domain / MIT-0) comes from the PyPI "miniaudio" source
#   package, Zig from the PyPI "ziglang" package. Neither is committed.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
MINIAUDIO=1.73
MINIAUDIO_SHA=6b376c7fbb1352ba1e0e432ab66069b335ea9405e45cb6c30b97ef0f3c9c3e0e

if [ ! -f "$OUT/miniaudio.h" ]; then
  T="$(mktemp -d)"
  pip download --quiet --no-deps --no-binary :all: -d "$T" "miniaudio==$MINIAUDIO"
  tar -xzf "$T/miniaudio-$MINIAUDIO.tar.gz" -C "$T" "miniaudio-$MINIAUDIO/miniaudio/miniaudio.h"
  echo "$MINIAUDIO_SHA  $T/miniaudio-$MINIAUDIO/miniaudio/miniaudio.h" | sha256sum -c --quiet
  python3 -I "$HERE/patch_miniaudio.py" "$T/miniaudio-$MINIAUDIO/miniaudio/miniaudio.h" "$OUT/miniaudio.h"
fi

FLAGS=(-std=c++17 -O2 -Wall -Wextra "-I$HERE")
g++ "${FLAGS[@]}" -o "$OUT/tests" "$HERE/tests.cpp"
[ "${SKIP_TESTS:-0}" = 1 ] || "$OUT/tests"
g++ "${FLAGS[@]}" -isystem "$OUT" -o "$OUT/glass-rear-test" "$HERE/main.cpp" -lpthread -ldl -lm
g++ "${FLAGS[@]}" -isystem "$OUT" -o "$OUT/fake-apple-tv" "$HERE/fake_apple_tv.cpp" -lpthread -ldl -lm
python3 -c 'import ziglang' 2>/dev/null || pip install --quiet --break-system-packages ziglang
python3 -m ziglang c++ -target x86_64-windows-gnu "${FLAGS[@]}" -isystem "$OUT" -s \
  -o "$OUT/Glass Rear Speaker Test.exe" "$HERE/main.cpp" -lws2_32 -lwinmm -lshell32 -lole32
