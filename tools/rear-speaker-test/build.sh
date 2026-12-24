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

if [ ! -f "$OUT/miniaudio.h" ] || [ "$HERE/patch_miniaudio.py" -nt "$OUT/miniaudio.h" ]; then
  T="$(mktemp -d)"
  pip download --quiet --no-deps --no-binary :all: -d "$T" "miniaudio==$MINIAUDIO"
  tar -xzf "$T/miniaudio-$MINIAUDIO.tar.gz" -C "$T" "miniaudio-$MINIAUDIO/miniaudio/miniaudio.h"
  echo "$MINIAUDIO_SHA  $T/miniaudio-$MINIAUDIO/miniaudio/miniaudio.h" | sha256sum -c --quiet
  python3 -I "$HERE/patch_miniaudio.py" "$T/miniaudio-$MINIAUDIO/miniaudio/miniaudio.h" "$OUT/miniaudio.h"
fi

FLAGS=(-std=c++17 -O2 -Wall -Wextra "-I$HERE")
g++ "${FLAGS[@]}" -o "$OUT/tests" "$HERE/tests.cpp"
if [ "${SKIP_TESTS:-0}" != 1 ]; then
  "$OUT/tests"
  # The phone check, on a simulated recording with the rears 12 ms early.
  "$OUT/tests" --phone "$OUT/phone.f32" -12
  echo "Phone check finished: 60 seconds without a break, with the slider at -12 ms." > "$OUT/phone-report.txt"
  python3 "$HERE/phone_check.py" "$OUT/phone.f32" "$OUT/phone-report.txt" | tee "$OUT/phone.txt"
  grep -Eq "are (11\.[5-9]|12\.[0-5]) ms early by the first half and (11\.[5-9]|12\.[0-5]) ms early" "$OUT/phone.txt"
  # And on made-up ones that should come out as a warning, or as nothing.
  python3 "$HERE/test_phone_check.py"
fi
g++ "${FLAGS[@]}" -isystem "$OUT" -o "$OUT/glass-rear-test" "$HERE/main.cpp" -lpthread -ldl -lm
[ "${SKIP_TESTS:-0}" = 1 ] || python3 "$HERE/test_connection.py" "$OUT/glass-rear-test"
g++ "${FLAGS[@]}" -isystem "$OUT" -o "$OUT/fake-apple-tv" "$HERE/fake_apple_tv.cpp" -lpthread -ldl -lm
python3 -c 'import ziglang' 2>/dev/null || pip install --quiet --break-system-packages ziglang
python3 -m ziglang c++ -target x86_64-windows-gnu "${FLAGS[@]}" -isystem "$OUT" -s \
  -o "$OUT/Glass Rear Speaker Test.exe" "$HERE/main.cpp" -lws2_32 -lwinmm -lshell32 -lole32
