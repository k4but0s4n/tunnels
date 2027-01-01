#!/bin/bash
# Makes the installer DMG: a 660 × 420 window with the branded background
# (Resources/DMG/background.tiff), the app on the left, an Applications
# link on the right, and the app icon as the disk's icon.
#
#   scripts/make-dmg.sh build/Tunnels.app build/Tunnels-1.2.3.dmg
#
# Finder lays out the window (through AppleScript), so this runs on a Mac
# where the terminal may control Finder. Without that permission it still
# makes a working DMG, without the layout, and says so.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:?Usage: scripts/make-dmg.sh path/to/Tunnels.app out.dmg}"
DMG="${2:?Usage: scripts/make-dmg.sh path/to/Tunnels.app out.dmg}"
VOLNAME="Tunnels"
BG="Resources/DMG/background.tiff"
ICON="Resources/AppIcon.icns"
[ -f "$BG" ] || scripts/make-dmg-background.sh

WORK="$(mktemp -d)"
MNT=""
cleanup() {
  if [ -n "$MNT" ]; then hdiutil detach "$MNT" -quiet -force 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT
STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
cp "$BG" "$STAGE/.background/background.tiff"

# Something else, such as Spotlight, may hold it for a moment: "Resource busy".
for try in 1 2 3 4; do
  hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg" >/dev/null && break
  [ "$try" -lt 4 ] || exit 1
  sleep $((try * 3))
done
# Finder only styles disks under /Volumes. If an older "Tunnels" disk is open,
# this one mounts as "Tunnels 1": everything below uses its own path.
MNT="$(hdiutil attach "$WORK/rw.dmg" -readwrite -noverify -noautoopen 2>/dev/null | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)"
[ -d "$MNT" ] || { echo "Error: could not mount the DMG." >&2; exit 1; }

# The disk shows the app icon (hdiutil leaves this file out of -srcfolder,
# so it is copied in now); the helper files stay hidden.
cp "$ICON" "$MNT/.VolumeIcon.icns"
SETFILE="$(xcrun -f SetFile 2>/dev/null || true)"
if [ -n "$SETFILE" ]; then
  "$SETFILE" -a C "$MNT"
  "$SETFILE" -a V "$MNT/.background" "$MNT/.VolumeIcon.icns"
fi

APPNAME="$(basename "$APP")"
if osascript - "$MNT" "$APPNAME" <<'APPLESCRIPT' >/dev/null 2>"$WORK/osa.err"
on run argv
  set mnt to item 1 of argv
  set appName to item 2 of argv
  tell application "Finder"
    set d to (POSIX file mnt) as alias
    -- A window of its own: with "open d", Finder may add a tab to a
    -- window that is already open, and a tab's layout isn't saved.
    set w to make new Finder window to d
    delay 1
    set current view of w to icon view
    try
      set toolbar visible of w to false
    end try
    try
      set statusbar visible of w to false
    end try
    try
      set pathbar visible of w to false
    end try
    -- 660 × 420 of content, plus the title bar.
    set bounds of w to {200, 140, 860, 588}
    set opts to icon view options of w
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set label position of opts to bottom
    set shows item info of opts to false
    set shows icon preview of opts to false
    set background picture of opts to ((POSIX file (mnt & "/.background/background.tiff")) as alias)
    set f to target of w
    set position of item appName of f to {170, 205}
    set position of item "Applications" of f to {490, 205}
    update f without registering applications
    delay 2
    close w
  end tell
end run
APPLESCRIPT
then
  # Give Finder a moment to write .DS_Store.
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$MNT/.DS_Store" ] && break; sleep 1; done
  [ -f "$MNT/.DS_Store" ] || echo "Warning: Finder did not save the window layout; the DMG works but looks plain." >&2
else
  echo "Warning: could not lay out the DMG window with Finder ($(tr '\n' ' ' < "$WORK/osa.err")). The DMG works but looks plain." >&2
  echo "         Allow your terminal to control Finder in System Settings → Privacy & Security → Automation." >&2
fi

chmod -Rf go-w "$MNT" 2>/dev/null || true
sync
hdiutil detach "$MNT" -quiet || { sleep 2; hdiutil detach "$MNT" -force -quiet; }
MNT=""
rm -f "$DMG"
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" 2>&1 >/dev/null | grep -v deprecated >&2 || true
echo "Wrote $DMG"
