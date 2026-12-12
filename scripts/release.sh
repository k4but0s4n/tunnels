#!/bin/bash
# Builds Tunnels for distribution outside the App Store:
#   build (universal, Release) → sign with Developer ID + hardened runtime
#   → zip → notarize → staple → DMG → sign → notarize → staple → verify.
#
# Needs once (see docs/releasing.md): a "Developer ID Application" certificate in
# your login keychain, and a notarytool keychain profile.
#
#   NOTARY_PROFILE=tunnels-notary scripts/release.sh
#
# Optional: DEVELOPER_ID="Developer ID Application: Name (TEAMID)" to pick a
# certificate, BUNDLE_ID=com.example.tunnels, ALLOW_UNTAGGED=1 for a test
# build from a commit that is not tagged vVERSION. The version comes from the
# VERSION file.
#
# This script never asks for a password and never prints one: notarytool
# reads the credentials from the Keychain profile.
set -euo pipefail
cd "$(dirname "$0")/.."

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nError: %s\n' "$*" >&2; exit 1; }

print_store_credentials_help() {
  local name="${NOTARY_PROFILE:-tunnels-notary}"
  cat >&2 <<HELP

No notarization profile "${name}" in the Keychain yet. Create it once (it asks
for an app-specific password from appleid.apple.com and stores it in the
Keychain; this script never sees it):

  xcrun notarytool store-credentials "${name}" --apple-id "YOUR_APPLE_ID_EMAIL" --team-id "YOUR_TEAM_ID"

Then run:

  NOTARY_PROFILE=${name} scripts/release.sh

HELP
}

# Runs a command that needs the Keychain. If the Keychain does not answer
# (the Mac may be locked), waits and retries for up to 3 minutes.
keychain_retry() {
  local deadline=$((SECONDS + 180)) out
  while true; do
    if out="$("$@" 2>&1)"; then
      [ -n "$out" ] && printf '%s\n' "$out"
      return 0
    fi
    if grep -qiE "No Keychain password item found|could not find.*profile|profile.*not found" <<<"$out"; then
      print_store_credentials_help
      exit 1
    fi
    if (( SECONDS >= deadline )); then
      printf '%s\n' "$out" >&2
      return 1
    fi
    if grep -qiE "locked|User interaction is not allowed|errSecInternalComponent|errSecInteractionNotAllowed|keychain" <<<"$out"; then
      echo "The Keychain is not answering (the Mac may be locked). Unlock it; retrying in 15 s…" >&2
    else
      echo "That failed; retrying in 15 s (up to 3 minutes in all):" >&2
      printf '%s\n' "$out" | tail -n 3 >&2
    fi
    sleep 15
  done
}

[ "$(uname)" = Darwin ] || die "Releases are built on a Mac."
command -v xcrun >/dev/null || die "Xcode command line tools are missing: run xcode-select --install"

if [ -z "${NOTARY_PROFILE:-}" ]; then
  echo "NOTARY_PROFILE is not set: it names the notarytool keychain profile to use." >&2
  print_store_credentials_help
  exit 1
fi

say "Checking the notarization profile \"$NOTARY_PROFILE\""
keychain_retry xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null
echo "OK"

if [ -z "${DEVELOPER_ID:-}" ]; then
  say "Finding the Developer ID Application certificate"
  ids="$(keychain_retry security find-identity -v -p codesigning)"
  DEVELOPER_ID="$(grep 'Developer ID Application' <<<"$ids" | head -n 1 | sed -E 's/.*"(.*)"/\1/' || true)"
  [ -n "$DEVELOPER_ID" ] || die "No \"Developer ID Application\" certificate found in the Keychain. See docs/releasing.md, step 1."
fi
echo "Signing as: $DEVELOPER_ID"

VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"   # the VERSION file is the source of truth
export VERSION
# A release is built from the commit tagged vVERSION, with nothing uncommitted.
if [ -z "${ALLOW_UNTAGGED:-}" ]; then
  [ -z "$(git status --porcelain)" ] || die "There are uncommitted changes. Commit them first (or set ALLOW_UNTAGGED=1 for a test build)."
  tagged="$(git rev-parse -q --verify "refs/tags/v$VERSION^{commit}" || true)"
  [ "$tagged" = "$(git rev-parse HEAD)" ] || die "HEAD is not tagged v$VERSION. Run scripts/bump-version.sh, commit, then: git tag -a v$VERSION -m \"Tunnels $VERSION\" (or set ALLOW_UNTAGGED=1 for a test build)."
fi
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -z "${SPARKLE_PUBLIC_KEY:-}" ]; then
  die "SPARKLE_FEED_URL is set but SPARKLE_PUBLIC_KEY is not. Set both to turn on automatic updates, or neither (see docs/releasing.md)."
fi
APP="build/Tunnels.app"
ZIP="build/Tunnels-$VERSION.zip"
DMG="build/Tunnels-$VERSION.dmg"

say "Building and signing Tunnels $VERSION (Release, arm64 + x86_64, hardened runtime)"
SIGN_IDENTITY="$DEVELOPER_ID" scripts/build-app.sh

# Submits a file and waits. Prints the notary log if Apple rejects it.
notarize() {
  local file="$1" json
  json="$(mktemp -t notary)"
  say "Notarizing $(basename "$file") (this usually takes a few minutes)"
  keychain_retry xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait \
      --output-format json > "$json" || true
  local status id
  status="$(plutil -extract status raw -o - "$json" 2>/dev/null || echo unknown)"
  id="$(plutil -extract id raw -o - "$json" 2>/dev/null || echo "")"
  echo "Result: $status"
  if [ "$status" != "Accepted" ]; then
    [ -n "$id" ] && keychain_retry xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || cat "$json"
    die "Apple did not accept $(basename "$file"). The log above says why."
  fi
  rm -f "$json"
}

say "Zipping the app for notarization"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP"

say "Stapling the ticket to the app"
xcrun stapler staple "$APP"

say "Making the DMG"
# The branded window: background, icon places, the disk's icon (see the script).
scripts/make-dmg.sh "$APP" "$DMG"
keychain_retry codesign --force --sign "$DEVELOPER_ID" --timestamp "$DMG"
notarize "$DMG"
say "Stapling the ticket to the DMG"
xcrun stapler staple "$DMG"

say "Checking"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --strict --verbose=2 "$APP/Contents/Helpers/tunnels"
spctl -a -vv "$APP"
spctl -a -t open --context context:primary-signature -vv "$DMG"
xcrun stapler validate "$APP"
xcrun stapler validate "$DMG"
rm -f "$ZIP"

# Automatic updates (off until the repository is public; see docs/releasing.md).
# Signs the DMG with the Sparkle key in the login Keychain and writes an
# appcast with this one version, to upload with the GitHub release.
if [ -n "${SPARKLE_FEED_URL:-}" ]; then
  say "Signing the update for Sparkle"
  SIGN_UPDATE="$(find .build/artifacts -maxdepth 5 -path '*Sparkle/bin/sign_update' | head -1)"
  [ -x "$SIGN_UPDATE" ] || die "Sparkle's sign_update tool is missing: run swift package resolve."
  SIG="$(keychain_retry "$SIGN_UPDATE" --account "${SPARKLE_ACCOUNT:-tunnels}" "$DMG")" || die "sign_update failed. Is the Sparkle key in the Keychain? See docs/releasing.md."
  REPO_URL="${REPO_URL:-https://github.com/k4but0s4n/tunnels}"
  BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
  cat > build/appcast.xml <<APPCAST
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tunnels</title>
    <item>
      <title>Tunnels $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>$REPO_URL/releases/tag/v$VERSION</sparkle:releaseNotesLink>
      <enclosure url="$REPO_URL/releases/download/v$VERSION/Tunnels-$VERSION.dmg" $SIG type="application/octet-stream"/>
    </item>
  </channel>
</rss>
APPCAST
  xmllint --noout build/appcast.xml
  echo "Wrote build/appcast.xml: upload it with the release (gh release create … build/appcast.xml)."
fi

say "Done: $DMG"
