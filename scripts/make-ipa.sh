#!/bin/zsh
# Builds the two sideloadable IPAs from one Release build (§14).
#
#   …Sideload.ipa    ids as built (com.josiahschimmel.glass2 + .topshelf).
#   …Sideloadly.ipa  ids rewritten to the same com.josiahschimmel.glass2
#                    (app AND every appex). BeamIPA re-signs on Windows.
#
# Sideloadly / AltStore re-sign the bundle with the user's Apple ID, so no
# distribution signature is needed here.
set -euo pipefail
cd "${0:A:h}/.."

# Rear-speaker test branch: GlassPlayback builds against the patched engine.
./scripts/fetch-patched-engine.sh

# Glass 2.0. The current Glass is com.josiahschimmel.glass and is installed beside
# this one, so nothing here may ever carry that id (checked in `package`).
DIST_ID="com.josiahschimmel.glass2"
OUT_DIR="ipa_out"
# Info.plist holds $(MARKETING_VERSION); project.yml is the real source.
VERSION=$(grep -m1 'MARKETING_VERSION:' project.yml | sed 's/.*: *"\(.*\)"/\1/' || true)
[ -n "$VERSION" ] || VERSION="0.0.0"

# XcodeGen is optional here: the project file is checked in and hand-maintained,
# so a machine without xcodegen still builds exactly what is committed.
command -v xcodegen >/dev/null && xcodegen generate >/dev/null

# Ask xcodebuild where this configuration's product goes (never guess a DerivedData
# dir), and delete the old one first: whatever gets packaged is guaranteed fresh.
BUILT=$(xcodebuild -project Glass.xcodeproj -scheme Glass -destination 'generic/platform=tvOS' \
  -configuration Release -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR = /{print $2; exit}')
APP="$BUILT/Glass.app"
[ -n "$BUILT" ] && rm -rf "$APP"

echo "==> Building Release $VERSION…"
# Keep xcodebuild's own status: piping into grep would mask a failed build.
set +e
# UNSIGNED=1 skips code signing (Sideloadly / AltStore re-sign anyway) — for
# when a free account can't provision an id, e.g. the Top Shelf extension.
SIGN_ARGS=(-allowProvisioningUpdates)
[ "${UNSIGNED:-0}" = 1 ] && SIGN_ARGS=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
RESULT_ARGS=()
BUILD_LOG=/dev/null
if [[ -n "${GLASS_BUILD_RESULTS:-}" ]]; then
  BUILD_LOG="$GLASS_BUILD_RESULTS/build.log"
  RESULT_ARGS=(-resultBundlePath "$GLASS_BUILD_RESULTS/Glass.xcresult")
fi
xcodebuild -project Glass.xcodeproj -scheme Glass -destination 'generic/platform=tvOS' \
  -configuration Release "${SIGN_ARGS[@]}" "${RESULT_ARGS[@]}" build 2>&1 | tee "$BUILD_LOG" | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
BUILD_STATUS="${pipestatus[1]}"
set -e
[ "$BUILD_STATUS" -eq 0 ] || { echo "!! Release build failed (status $BUILD_STATUS)"; exit 1; }
[ -d "$APP" ] || { echo "!! Release .app not found at $APP"; exit 1; }

mkdir -p "$OUT_DIR"

# $1 = filename suffix, $2 = app id ("" keeps the built ids)
package() {
  local suffix="$1" appid="${2:-}" work ipa check
  work=$(mktemp -d)
  mkdir -p "$work/Payload"
  cp -R "$APP" "$work/Payload/"
  if [ -n "$appid" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $appid" "$work/Payload/Glass.app/Info.plist"
    # An appex id must be prefixed by its host's, so every extension follows the app.
    for plist in "$work/Payload/Glass.app/PlugIns"/*.appex/Info.plist(N); do
      local old=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist")
      /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $appid.${old##*.}" "$plist"
    done
  fi
  ipa="$OUT_DIR/Glass-V$VERSION.$suffix.ipa"
  rm -f "$ipa"
  (cd "$work" && zip -qry "$OLDPWD/$ipa" Payload)
  rm -rf "$work"

  # Read the ids back out of the zip: they are the whole difference between the two files.
  check=$(mktemp -d)
  unzip -qo "$ipa" 'Payload/Glass.app/Info.plist' 'Payload/Glass.app/PlugIns/*/Info.plist' -d "$check"
  echo "==> $(du -h "$ipa" | cut -f1)  $ipa"
  local app="$check/Payload/Glass.app/Info.plist" plist id
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app")
  echo "    app:     $id  \"$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$app")\""
  [ "$id" = "$DIST_ID" ] || { echo "error: $ipa is $id, not $DIST_ID"; exit 1; }
  for plist in "$check/Payload/Glass.app/PlugIns"/*.appex/Info.plist(N); do
    id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")
    echo "    plugin:  $id  \"$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$plist")\""
    [ "$id" = "$DIST_ID.topshelf" ] || { echo "error: a plugin in $ipa is $id, not $DIST_ID.topshelf"; exit 1; }
  done
  rm -rf "$check"
}

package "Sideload" ""
package "Sideloadly" "$DIST_ID"

# CI publishes one stable name. BeamIPA on Windows 11 sideloads this file.
if [ "${UNSIGNED:-0}" = 1 ]; then
  cp "$OUT_DIR/Glass-V$VERSION.Sideload.ipa" "$OUT_DIR/Glass-tvOS-unsigned.ipa"
  echo "Unsigned artifact: $OUT_DIR/Glass-tvOS-unsigned.ipa"
fi

echo
echo "Sideload.ipa   — com.josiahschimmel.glass2, as built."
echo "Sideloadly.ipa — same id, packaged for a sideloader that rewrites the bundle id."
