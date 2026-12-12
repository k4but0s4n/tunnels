#!/bin/bash
# Builds Tunnels.app (universal: Apple silicon and Intel) into build/.
#
#   scripts/build-app.sh            release build, ad-hoc signed (for your own Mac)
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh
#                                   signed for distribution (release.sh does this)
#
# Settings (environment): VERSION, BUILD_NUMBER, BUNDLE_ID, ARCHS, CONFIG.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
BUNDLE_ID="${BUNDLE_ID:-io.github.k4but0s4n.tunnels}"
VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"   # the VERSION file is the source of truth
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"   # "-" = ad-hoc

arch_flags=()
for a in $ARCHS; do arch_flags+=(--arch "$a"); done

echo "Building Tunnels $VERSION ($BUILD_NUMBER) for: $ARCHS"
swift build -c "$CONFIG" "${arch_flags[@]}" --product Tunnels
swift build -c "$CONFIG" "${arch_flags[@]}" --product tunnels-cli
BIN="$(swift build -c "$CONFIG" "${arch_flags[@]}" --show-bin-path)"

APP="build/Tunnels.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/Tunnels" "$APP/Contents/MacOS/Tunnels"
cp "$BIN/tunnels-cli" "$APP/Contents/Helpers/tunnels"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" \
    -e "s/__VERSION__/$VERSION/" \
    -e "s/__BUILD__/$BUILD_NUMBER/" \
    -e "s/__COPYRIGHT__/© $(date +%Y)/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
# Automatic updates (Sparkle) are on only when both the feed and the public
# key are given; otherwise the app never checks. See docs/releasing.md.
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $SPARKLE_FEED_URL" \
                          -c "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
  echo "Automatic updates: on ($SPARKLE_FEED_URL)"
else
  echo "Automatic updates: off (SPARKLE_FEED_URL and SPARKLE_PUBLIC_KEY not both set)"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sparkle's framework, next to the app's code.
mkdir -p "$APP/Contents/Frameworks"
# The universal (arm64 + x86_64) build from the package's xcframework.
SPARKLE_FW="$(find .build/artifacts -maxdepth 6 -path '*macos-arm64_x86_64*' -name Sparkle.framework | head -1)"
[ -d "$SPARKLE_FW" ] || { echo "Sparkle.framework not found; run swift package resolve." >&2; exit 1; }
ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"

for f in "$APP/Contents/MacOS/Tunnels" "$APP/Contents/Helpers/tunnels"; do
  echo "  $(lipo -archs "$f")  ${f#build/}"
done

# Signs with the hardened runtime. If the Keychain does not answer (the Mac
# may be locked), waits and retries for up to 3 minutes.
# An ad-hoc build (for this Mac) gets no hardened runtime: with it, macOS
# refuses to load Sparkle.framework, because ad-hoc code has no Team ID.
# Developer ID builds (release.sh) always get it, as notarization requires.
RUNTIME=(--options runtime)
[ "$SIGN_IDENTITY" = "-" ] && RUNTIME=()

sign() {
  local ts=(--timestamp) deadline=$((SECONDS + 180)) out
  [ "$SIGN_IDENTITY" = "-" ] && ts=(--timestamp=none)
  while true; do
    if out="$(codesign --force ${RUNTIME[@]+"${RUNTIME[@]}"} "${ts[@]}" \
                --entitlements Resources/Tunnels.entitlements \
                --sign "$SIGN_IDENTITY" "$@" 2>&1)"; then
      return 0
    fi
    if (( SECONDS < deadline )) && grep -qiE "errSecInternalComponent|interaction is not allowed|locked" <<<"$out"; then
      echo "The Keychain is not answering (the Mac may be locked). Unlock it; retrying in 15 s…" >&2
      sleep 15
      continue
    fi
    printf '%s\n' "$out" >&2
    return 1
  done
}

# Sparkle's own helpers keep their own entitlements: signed without ours.
sign_plain() {
  local ts=(--timestamp)
  [ "$SIGN_IDENTITY" = "-" ] && ts=(--timestamp=none)
  codesign --force ${RUNTIME[@]+"${RUNTIME[@]}"} "${ts[@]}" --sign "$SIGN_IDENTITY" "$@"
}

# Sign the inside first (Sparkle's helpers, the framework, the command),
# then the app. Never --deep for signing.
FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign_plain "$FW/XPCServices/Installer.xpc"
sign_plain --preserve-metadata=entitlements "$FW/XPCServices/Downloader.xpc"
sign_plain "$FW/Autoupdate"
sign_plain "$FW/Updater.app"
sign_plain "$APP/Contents/Frameworks/Sparkle.framework"
sign --identifier "$BUNDLE_ID.cli" "$APP/Contents/Helpers/tunnels"
sign "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
