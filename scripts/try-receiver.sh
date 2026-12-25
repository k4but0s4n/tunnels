#!/bin/bash
# Runs the real, signed and sandboxed Tunnels Connect receiver by hand, before
# the app has a page for it. For developers, on a Mac.
#
#   scripts/try-receiver.sh "ssh-ed25519 AAAA…"     the key it lets in
#
# Press Return to stop. The receiver gets a new identity each time, kept only
# in memory. Settings (environment): LISTEN (127.0.0.1:8443), SIGN_IDENTITY.
set -euo pipefail
key="${1:?Give the public key to let in, in quotes: ssh-ed25519 AAAA…}"
key="$(awk '{print $1" "$2; exit}' <<<"$key")"
[[ "$key" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || { echo "That is not an ssh-ed25519 public key." >&2; exit 1; }
listen="${LISTEN:-127.0.0.1:8443}"
[[ "$listen" =~ ^[][0-9a-fA-F.:]+$ ]] || { echo "LISTEN needs one IP address and port." >&2; exit 1; }
cd "$(dirname "$0")/.."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
app="$tmp/TunnelsReceiver.app"
ARCHS="${ARCHS:-$(uname -m)}" scripts/build-receiver.sh "$app"
codesign --force --options runtime --timestamp=none --entitlements Resources/Receiver.entitlements \
  --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"

# The identity goes over the pipe from this shell's own memory: `printf` is
# built in, so it is never in a command line another program could list.
{
  printf '{"command":"start","version":1,"identity":"%s","listen":"%s","devices":[{"id":"hand-entered","key":"%s"}]}\n' \
    "$(head -c 32 /dev/urandom | base64)" "$listen" "$key"
  read -r _ </dev/tty || true
} | env -i "$app/Contents/MacOS/tunnels-receiver"
