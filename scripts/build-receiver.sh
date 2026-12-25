#!/bin/bash
# Builds the Tunnels Connect receiver (receiver/, a Go program) and, on a
# Mac, puts it in a bundle of its own: macOS sandboxes a program only when it
# has an identifier. build-app.sh calls this and signs the result.
#
#   scripts/build-receiver.sh                     build/tunnels-receiver for this computer
#   scripts/build-receiver.sh TunnelsReceiver.app the bundle, for ARCHS
#
# Settings (environment): VERSION, BUILD_NUMBER, BUNDLE_ID, ARCHS.
set -euo pipefail
bundle="${1:-}"
[ -z "$bundle" ] || [[ "$bundle" = /* ]] || bundle="$PWD/$bundle"
cd "$(dirname "$0")/.."
mkdir -p build
out="$PWD/build"

# Exactly the vendored sources: nothing is downloaded, and no workspace or
# flags of the user's own change what is built.
export CGO_ENABLED=0 GOWORK=off GOFLAGS="-mod=vendor -buildvcs=false"
build() { (cd receiver && go build -trimpath -ldflags "-s -w -buildid=" -o "$1" .); }

if [ -z "$bundle" ]; then
  build "$out/tunnels-receiver"
  echo "Built build/tunnels-receiver"
  exit
fi

BUNDLE_ID="${BUNDLE_ID:-io.github.k4but0s4n.tunnels}"
VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"
bins=()
for a in ${ARCHS:-arm64 x86_64}; do
  case "$a" in arm64) goarch=arm64 ;; x86_64) goarch=amd64 ;; *) echo "unknown processor: $a" >&2; exit 1 ;; esac
  GOOS=darwin GOARCH=$goarch build "$out/tunnels-receiver-$a"
  bins+=("$out/tunnels-receiver-$a")
done
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
# Go and its ssh library have the same licence, which has to come along.
cp receiver/vendor/golang.org/x/crypto/LICENSE "$bundle/Contents/Resources/LICENSE-Go.txt"
lipo -create "${bins[@]}" -output "$bundle/Contents/MacOS/tunnels-receiver"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/${BUILD_NUMBER:-1}/" \
  Resources/Receiver-Info.plist > "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist" >/dev/null
