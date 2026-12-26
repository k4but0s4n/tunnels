#!/bin/bash
# Installs the Tunnels window for the current user, from a release download
# (tunnels-app-X.Y.Z-linux-ARCH.tar.gz): the program, its entry in your apps
# and its icon. Nothing goes outside your home folder and nothing needs sudo.
# Install `tunnels` first: the window shows what its service runs.
#
#   ./install.sh               install or update
#   ./install.sh --no-keys     without the Omarchy shortcuts
#   ./install.sh --uninstall   remove the window (your tunnels stay up)
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
bindir="${TUNNELS_BINDIR:-$HOME/.local/bin}"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
id=io.github.k4but0s4n.Tunnels
bindings="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/bindings.lua"
mark_begin="-- >>> tunnels-app (added by the window's install.sh; remove with install.sh --uninstall)"
mark_end="-- <<< tunnels-app"
have() { command -v "$1" >/dev/null 2>&1; }

# The session's D-Bus and the app list learn what changed.
refresh() {
  ! have busctl || busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig >/dev/null 2>&1 || true
  ! have update-desktop-database || update-desktop-database "$data/applications" >/dev/null 2>&1 || true
  ! have gtk-update-icon-cache || gtk-update-icon-cache -qtf "$data/icons/hicolor" >/dev/null 2>&1 || true
}

# Takes our block out of the Omarchy key bindings, and nothing else.
remove_keys() {
  [[ -f $bindings ]] && grep -qxF -- "$mark_begin" "$bindings" && grep -qxF -- "$mark_end" "$bindings" || return 0
  awk -v b="$mark_begin" -v e="$mark_end" '
    $0 == b { skip = 1; next }
    skip { if ($0 == e) skip = 0; next }
    { print }
  ' "$bindings" >"$bindings.tunnels-tmp"
  # Written into the file that is there, which may be a link to the person's own.
  cat "$bindings.tunnels-tmp" >"$bindings"
  rm -f "$bindings.tunnels-tmp"
}

# Super+Ctrl+Alt+K and +S, unless the person's own file uses one already.
add_keys() {
  [[ -f $bindings ]] && have omarchy || return 0
  remove_keys
  local block="" key flag title
  while IFS=: read -r key flag title; do
    if grep -qF "\"SUPER + CTRL + ALT + $key\"" <<<"$(grep -v '^[[:space:]]*--' "$bindings")"; then
      echo "Super+Ctrl+Alt+$key is in use in your bindings.lua, so it isn't set for $title."
    else
      block+="o.bind(\"SUPER + CTRL + ALT + $key\", \"$title\", \"'$bindir/tunnels-app' $flag\")"$'\n'
      echo "Super+Ctrl+Alt+$key: $title"
    fi
  done <<<$'K:--find:Connect or find\nS:--quick-share:Quick share'
  [[ -n $block ]] || return 0
  [[ -z $(tail -c 1 "$bindings") ]] || echo >>"$bindings"
  printf '%s\n%s%s\n' "$mark_begin" "$block" "$mark_end" >>"$bindings"
}

keys=yes
case ${1:-} in
"") ;;
--no-keys) keys=no ;;
--uninstall)
  rm -f "$bindir/tunnels-app" "$data/applications/$id.desktop" "$data/dbus-1/services/$id.service" \
    "$data/metainfo/$id.metainfo.xml" "$data"/icons/hicolor/*/apps/"$id.png" \
    "$data"/icons/hicolor/scalable/apps/"$id"-theme-*.svg
  remove_keys
  refresh
  echo "The window is gone. Your tunnels and their service are as they were."
  exit 0
  ;;
-h | --help)
  sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
  ;;
*)
  echo "install.sh: unknown option $1 (see --help)" >&2
  exit 1
  ;;
esac

if ! said=$("$here/bin/tunnels-app" --version 2>&1); then
  echo "The window doesn't run on this computer yet:" >&2
  echo "  $said" >&2
  echo "On Arch and Omarchy, install what it needs with: sudo pacman -S --needed gtk4 libadwaita vte4 libsecret" >&2
  exit 1
fi
[[ -x $bindir/tunnels ]] || have tunnels ||
  echo "Note: the tunnels command isn't installed. The window needs its service: see docs/linux.md."

mkdir -p "$bindir"
install -m 755 "$here/bin/tunnels-app" "$bindir/tunnels-app.new" && mv -f "$bindir/tunnels-app.new" "$bindir/tunnels-app"
while IFS= read -r -d '' f; do
  install -Dm644 "$here/share/$f" "$data/$f"
done < <(cd "$here/share" && find . -type f -print0)
# Where it is now, for the app list and for D-Bus.
sed -i "s|^Exec=tunnels-app|Exec=$bindir/tunnels-app|" "$data/applications/$id.desktop"
sed -i "s|^Exec=/usr/bin/|Exec=$bindir/|" "$data/dbus-1/services/$id.service"
refresh
[[ $keys == no ]] || add_keys
echo "$said: the window is installed. Open Tunnels from your apps, or run: tunnels app"
