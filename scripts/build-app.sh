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

# The Shortcuts metadata step needs Xcode's tools. When xcode-select points
# at the Command Line Tools but Xcode is installed, use Xcode for this build
# (the system setting is left alone).
if [ -z "${DEVELOPER_DIR:-}" ] && [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]]; then
  for x in /Applications/Xcode.app /Applications/Xcode-beta.app; do
    if [ -d "$x/Contents/Developer" ]; then export DEVELOPER_DIR="$x/Contents/Developer"; break; fi
  done
fi
[ -n "${DEVELOPER_DIR:-}" ] && echo "Developer tools: $DEVELOPER_DIR"

echo "Building Tunnels $VERSION ($BUILD_NUMBER) for: $ARCHS"
# One architecture at a time, then joined with lipo, with SwiftPM's own
# (native) build system: Xcode's build system, which a multi-arch build and
# Swift 6.4's default use, can't run SwiftTerm's build-tool plugin and wants
# the separately downloaded Metal toolchain for its shaders.
SPM_FLAGS=()
if swift build --help 2>/dev/null | grep -q -- '--build-system'; then
  SPM_FLAGS=(--build-system native)
fi
# Exactly the dependency versions in Package.resolved, never newer ones.
SPM_FLAGS+=(--force-resolved-versions)
bins=()
for a in $ARCHS; do
  swift build ${SPM_FLAGS[@]+"${SPM_FLAGS[@]}"} -c "$CONFIG" --arch "$a" --product Tunnels
  swift build ${SPM_FLAGS[@]+"${SPM_FLAGS[@]}"} -c "$CONFIG" --arch "$a" --product tunnels-cli
  bins+=("$(swift build ${SPM_FLAGS[@]+"${SPM_FLAGS[@]}"} -c "$CONFIG" --arch "$a" --show-bin-path)")
done
BIN="build/universal"
rm -rf "$BIN"; mkdir -p "$BIN"
for p in Tunnels tunnels-cli; do
  lipo -create $(for b in "${bins[@]}"; do echo "$b/$p"; done) -output "$BIN/$p"
done

APP="build/Tunnels.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/Tunnels" "$APP/Contents/MacOS/Tunnels"
cp "$BIN/tunnels-cli" "$APP/Contents/Helpers/tunnels"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" \
    -e "s/__VERSION__/$VERSION/" \
    -e "s/__BUILD__/$BUILD_NUMBER/" \
    -e "s/__COPYRIGHT__/$(sed -n 's/^Copyright (c)/Copyright ©/p' LICENSE)/" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
# Automatic updates (Sparkle) are on only when both the feed and the public
# key are given; otherwise the app never checks. See docs/releasing.md.
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  # Looks every 6 hours; Settings › About and updates turns it off.
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $SPARKLE_FEED_URL" \
                          -c "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" \
                          -c "Add :SUEnableAutomaticChecks bool true" \
                          -c "Add :SUScheduledCheckInterval integer 21600" "$APP/Contents/Info.plist"
  echo "Automatic updates: on ($SPARKLE_FEED_URL)"
else
  echo "Automatic updates: off (SPARKLE_FEED_URL and SPARKLE_PUBLIC_KEY not both set)"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# The Tunnels Connect receiver, a Go program. A build for your own Mac may go
# without it; a release must have it.
RECEIVER="$APP/Contents/Helpers/TunnelsReceiver.app"
if command -v go >/dev/null; then
  ARCHS="$ARCHS" BUNDLE_ID="$BUNDLE_ID" VERSION="$VERSION" BUILD_NUMBER="$BUILD_NUMBER" scripts/build-receiver.sh "$RECEIVER"
elif [ "$SIGN_IDENTITY" = "-" ]; then
  echo "warning: Tunnels Connect's receiver left out: Go is not installed." >&2
else
  echo "Go is needed to build Tunnels Connect's receiver. See docs/building.md." >&2; exit 1
fi
mkdir -p "$APP/Contents/Resources/Licences"
cp LICENSE "$APP/Contents/Resources/Licences/LICENSE-Tunnels"
# Networks through a firewall's OpenVPN server: a Go program and openvpn itself.
if command -v go >/dev/null; then
  ARCHS="$ARCHS" scripts/build-network.sh
  ARCHS="$ARCHS" scripts/build-openvpn.sh
  install -m 755 build/tunnels-network build/tunnels-openvpn build/tunnels-device "$APP/Contents/Helpers/"
  cp build/LICENSE-Network build/LICENSE-OpenVPN "$APP/Contents/Resources/Licences/"
elif [ "$SIGN_IDENTITY" = "-" ]; then
  echo "warning: Networks left out: Go is not installed." >&2
else
  echo "Go is needed to build the part for Networks. See docs/building.md." >&2; exit 1
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# The app group the app shares with its widgets. On a Mac it must start with
# the signing team's ID (no provisioning profile is needed then); an ad-hoc
# build has no team, so its widgets show only a placeholder.
TEAM_ID="${TEAM_ID:-$(sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<<"$SIGN_IDENTITY")}"
if [ -n "$TEAM_ID" ]; then APP_GROUP="$TEAM_ID.$BUNDLE_ID"; else APP_GROUP="group.$BUNDLE_ID"; fi
/usr/libexec/PlistBuddy -c "Add :TunnelsAppGroup string $APP_GROUP" "$APP/Contents/Info.plist"
echo "App group: $APP_GROUP"

# Shortcuts actions: macOS finds an app's App Intents through
# Contents/Resources/Metadata.appintents, which Xcode makes and SwiftPM does
# not. Same steps as Xcode: the compiler lists the intents' constant values,
# then appintentsmetadataprocessor writes the metadata.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TOOLCHAIN="$(dirname "$(dirname "$(xcrun --find swiftc)")")"
INTENTS_TMP="build/intents"
rm -rf "$INTENTS_TMP"; mkdir -p "$INTENTS_TMP"
printf '%s' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]' \
  > "$INTENTS_TMP/protocols.json"
FIRST_ARCH="${ARCHS%% *}"
# Where SwiftPM left TunnelsCore's module (it depends on how many archs).
CORE_MODULE="$(find "${bins[0]}" -name 'TunnelsCore.swiftmodule' 2>/dev/null | head -1)"
MODULES="$(dirname "${CORE_MODULE:-${bins[0]}/Modules/x}")"
echo "Intents: TunnelsCore module in $MODULES"
APP_SOURCES=(Sources/TunnelsApp/*.swift)
printf '%s\n' "${APP_SOURCES[@]}" > "$INTENTS_TMP/sources.txt"
if xcrun swiftc -typecheck -wmo -module-name Tunnels -parse-as-library \
     -target "$FIRST_ARCH-apple-macos14.0" -sdk "$SDK" \
     -I "$MODULES" -F "$(dirname "$(find .build/artifacts -maxdepth 6 -path '*macos-arm64_x86_64*' -name Sparkle.framework | head -1)")" \
     -emit-const-values-path "$INTENTS_TMP/Tunnels.swiftconstvalues" \
     -Xfrontend -const-gather-protocols-file -Xfrontend "$INTENTS_TMP/protocols.json" \
     "${APP_SOURCES[@]}" 2> "$INTENTS_TMP/typecheck.log" \
   && [ -s "$INTENTS_TMP/Tunnels.swiftconstvalues" ]; then
  src_args=(); for f in "${APP_SOURCES[@]}"; do src_args+=(--source-files "$f"); done
  if xcrun appintentsmetadataprocessor \
       --toolchain-dir "$TOOLCHAIN" --sdk-root "$SDK" --module-name Tunnels \
       --deployment-target 14.0 --target-triple "$FIRST_ARCH-apple-macos14.0" \
       --output "$APP/Contents/Resources" --binary-file "$APP/Contents/MacOS/Tunnels" \
       --compile-time-extraction "${src_args[@]}" \
       --swift-const-vals "$INTENTS_TMP/Tunnels.swiftconstvalues" \
       --xcode-version "$(xcodebuild -version | awk 'NR==2{print $3}')" > "$INTENTS_TMP/metadata.log" 2>&1 \
     && [ -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]; then
    echo "Shortcuts actions: $(grep -o '"[A-Za-z]*Intent"' "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata" | sort -u | tr '\n' ' ')"
  else
    echo "warning: Shortcuts actions left out: appintentsmetadataprocessor failed:" >&2
    tail -20 "$INTENTS_TMP/metadata.log" >&2
    [ "$SIGN_IDENTITY" = "-" ] || exit 1   # a release must have them
  fi
else
  echo "warning: Shortcuts actions left out: the intents' constant values could not be listed:" >&2
  tail -20 "$INTENTS_TMP/typecheck.log" >&2
  [ "$SIGN_IDENTITY" = "-" ] || exit 1   # a release must have them
fi

# The widgets: an app extension, built straight with swiftc (SwiftPM can't
# make one). It holds only the widget's views and the snapshot it reads.
# Like Xcode, link it with _NSExtensionMain as its entry point: it sets up the
# extension before calling the WidgetBundle's main. Without it the extension
# traps at launch (in ExtensionFoundation), chronod gets no widgets from it,
# and Tunnels never shows in the widget gallery.
WEX="$APP/Contents/PlugIns/TunnelsWidgets.appex"
mkdir -p "$WEX/Contents/MacOS"
wbins=()
for a in $ARCHS; do
  xcrun swiftc -O -parse-as-library -application-extension -module-name TunnelsWidgets \
    -target "$a-apple-macos14.0" -sdk "$SDK" \
    Widgets/TunnelsWidgets.swift Sources/TunnelsCore/WidgetSnapshot.swift \
    -Xlinker -rpath -Xlinker @executable_path/../../../../Frameworks \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "build/TunnelsWidgets-$a"
  wbins+=("build/TunnelsWidgets-$a")
done
lipo -create "${wbins[@]}" -output "$WEX/Contents/MacOS/TunnelsWidgets"
# The "One tunnel" widget is picked in Edit Widget through an App Intent,
# which macOS reads from the extension's Metadata.appintents (as above).
WIDGET_SOURCES=(Widgets/TunnelsWidgets.swift Sources/TunnelsCore/WidgetSnapshot.swift)
mkdir -p "$WEX/Contents/Resources"
if xcrun swiftc -typecheck -wmo -parse-as-library -application-extension -module-name TunnelsWidgets \
     -target "$FIRST_ARCH-apple-macos14.0" -sdk "$SDK" \
     -emit-const-values-path "$INTENTS_TMP/TunnelsWidgets.swiftconstvalues" \
     -Xfrontend -const-gather-protocols-file -Xfrontend "$INTENTS_TMP/protocols.json" \
     "${WIDGET_SOURCES[@]}" 2> "$INTENTS_TMP/widgets-typecheck.log" \
   && [ -s "$INTENTS_TMP/TunnelsWidgets.swiftconstvalues" ]; then
  wsrc_args=(); for f in "${WIDGET_SOURCES[@]}"; do wsrc_args+=(--source-files "$f"); done
  if xcrun appintentsmetadataprocessor \
       --toolchain-dir "$TOOLCHAIN" --sdk-root "$SDK" --module-name TunnelsWidgets \
       --deployment-target 14.0 --target-triple "$FIRST_ARCH-apple-macos14.0" \
       --output "$WEX/Contents/Resources" --binary-file "$WEX/Contents/MacOS/TunnelsWidgets" \
       --compile-time-extraction "${wsrc_args[@]}" \
       --swift-const-vals "$INTENTS_TMP/TunnelsWidgets.swiftconstvalues" \
       --xcode-version "$(xcodebuild -version | awk 'NR==2{print $3}')" > "$INTENTS_TMP/widgets-metadata.log" 2>&1 \
     && [ -d "$WEX/Contents/Resources/Metadata.appintents" ]; then
    echo "Widgets: Edit Widget metadata written"
  else
    echo "warning: the One tunnel widget can't be configured: appintentsmetadataprocessor failed:" >&2
    tail -20 "$INTENTS_TMP/widgets-metadata.log" >&2
    [ "$SIGN_IDENTITY" = "-" ] || exit 1
  fi
else
  echo "warning: the One tunnel widget can't be configured: its constant values could not be listed:" >&2
  tail -20 "$INTENTS_TMP/widgets-typecheck.log" >&2
  [ "$SIGN_IDENTITY" = "-" ] || exit 1
fi
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
    -e "s/__APP_GROUP__/$APP_GROUP/" Widgets/Info.plist > "$WEX/Contents/Info.plist"
plutil -lint "$WEX/Contents/Info.plist" >/dev/null
sed -e "s/__APP_GROUP__/$APP_GROUP/" Widgets/Widgets.entitlements > build/Widgets.entitlements
# The app reads and writes the same group folder.
cp Resources/Tunnels.entitlements build/Tunnels.entitlements
/usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
                        -c "Add :com.apple.security.application-groups:0 string $APP_GROUP" build/Tunnels.entitlements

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
                --entitlements "${ENTITLEMENTS:-build/Tunnels.entitlements}" \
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
ENTITLEMENTS=build/Widgets.entitlements sign "$WEX"
if [ -d "$RECEIVER" ]; then
  ENTITLEMENTS=Resources/Receiver.entitlements sign "$RECEIVER"
  # Never ship it with other rights than these two, in whatever order they come.
  rights="$(codesign -d --entitlements - --xml "$RECEIVER" 2>/dev/null | plutil -convert json -o - - | tr -d '{} \n' | tr ',' '\n' | sort)"
  [ "$rights" = $'"com.apple.security.app-sandbox":true\n"com.apple.security.network.server":true' ] \
    || { echo "The receiver has other entitlements than expected: $rights" >&2; exit 1; }
fi
if [ -f "$APP/Contents/Helpers/tunnels-openvpn" ]; then
  # With no entitlements at all.
  sign_plain --identifier "$BUNDLE_ID.network" "$APP/Contents/Helpers/tunnels-network"
  sign_plain --identifier "$BUNDLE_ID.device" "$APP/Contents/Helpers/tunnels-device"
  sign_plain --identifier "$BUNDLE_ID.openvpn" "$APP/Contents/Helpers/tunnels-openvpn"
fi
sign "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
