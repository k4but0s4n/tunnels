#!/bin/bash
# Installs Tunnels for the current user on Linux: the `tunnels` command, the
# tunnelsd background service (a systemd user unit), and on Omarchy the bar
# plugin, a Super+Ctrl+U key for its panel and a floating window for
# `tunnels ui`. The desktop download also has the window, in window/, and it
# is installed too. Nothing goes outside your home folder and nothing needs sudo.
#
#   linux/install.sh               install or update
#   linux/install.sh --no-omarchy  skip the Omarchy parts
#   linux/install.sh --no-keys     the window without its Omarchy shortcuts
#   linux/install.sh --omarchy-only  only the Omarchy parts (after a package
#                                  such as the AUR's tunnels-bin installed the rest)
#   linux/install.sh --uninstall   remove it all (your tunnels.json stays)
#
# Run it from a release download (bin/ next to this script) or from a clone
# of the repository (it builds with `swift build` first).

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
bindir="${TUNNELS_BINDIR:-$HOME/.local/bin}"
unitdir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
autostart="${XDG_CONFIG_HOME:-$HOME/.config}/autostart/tunnels-tray.desktop"
plugin_id="k4but0s4n.tunnels"
plugindir="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$plugin_id"
hyprdir="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
mark_begin="-- >>> tunnels (added by tunnels' install.sh; remove with install.sh --uninstall)"
mark_end="-- <<< tunnels"

omarchy=auto
action=install
only_omarchy=no
window_args=()
for arg in "$@"; do
  case $arg in
  --no-omarchy) omarchy=no ;;
  --omarchy-only) only_omarchy=yes; omarchy=yes ;;
  --uninstall) action=uninstall ;;
  --no-keys) window_args=(--no-keys) ;;
  -h | --help)
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
  *)
    echo "install.sh: unknown option $arg (see --help)" >&2
    exit 1
    ;;
  esac
done

say() { printf '\033[1m%s\033[0m\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

if [[ $omarchy == auto ]]; then
  if have omarchy-shell || [[ -d $HOME/.local/share/omarchy ]]; then omarchy=yes; else omarchy=no; fi
fi

# Removes our marked block from a Lua config file, if it is there.
remove_block() {
  local file=$1
  [[ -f $file ]] || return 0
  grep -qF -- "$mark_begin" "$file" || return 0
  # Drops the block and the blank line add_block put before it.
  awk -v b="$mark_begin" -v e="$mark_end" '
    $0 == b { skip = 1; blank = 0; next }
    skip && $0 == e { skip = 0; next }
    skip { next }
    $0 == "" { if (blank) print ""; blank = 1; next }
    { if (blank) print ""; blank = 0; print }
    END { if (blank) print "" }
  ' "$file" >"$file.tunnels-tmp" && mv "$file.tunnels-tmp" "$file"
}

# Adds a marked block to a Lua config file, replacing an older one.
add_block() {
  local file=$1 body=$2
  mkdir -p "$(dirname "$file")"
  touch "$file"
  remove_block "$file"
  # One blank line before the block, however often this runs.
  [[ -s $file && -n $(tail -n 1 "$file") ]] && echo >>"$file"
  printf '%s\n%s\n%s\n' "$mark_begin" "$body" "$mark_end" >>"$file"
}

if [[ $action == uninstall ]]; then
  say "Removing Tunnels"
  if [[ -f $here/window/install.sh ]]; then "$here/window/install.sh" --uninstall; fi
  if have systemctl; then
    systemctl --user disable --now tunnels.service 2>/dev/null || true
  fi
  pkill -f "$bindir/tunnels tray" 2>/dev/null || true
  rm -f "$unitdir/tunnels.service" "$bindir/tunnels" "$bindir/tunnelsd" "$bindir/tunnels-receiver" "$bindir/tunnels-network" "$bindir/tunnels-openvpn" "$autostart"
  have systemctl && systemctl --user daemon-reload 2>/dev/null || true
  if [[ -d $plugindir ]]; then
    have omarchy && omarchy plugin disable "$plugin_id" >/dev/null 2>&1 || true
    rm -rf "$plugindir"
    have omarchy-shell && omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  fi
  remove_block "$hyprdir/bindings.lua"
  remove_block "$hyprdir/hyprland.lua"
  echo "Done. Your tunnels are kept in ${XDG_CONFIG_HOME:-$HOME/.config}/tunnels/ in case you come back."
  exit 0
fi

# 1. The binaries: from a release download, or built from this clone.
if [[ $only_omarchy == yes ]]; then
  : # a package installed the binaries and the service
elif [[ -x $here/bin/tunnelsd && -x $here/bin/tunnels ]]; then
  src_tunnels=$here/bin/tunnels
  src_tunnelsd=$here/bin/tunnelsd
  src_receiver=$here/bin/tunnels-receiver
  src_networks=$here/bin
else
  root=$(cd "$here/.." && pwd)
  [[ -f $root/Package.swift ]] || {
    echo "install.sh: no bin/ folder here and no Package.swift above; run it from a release download or a clone." >&2
    exit 1
  }
  have swift || {
    echo "install.sh: building from source needs Swift 6 (https://www.swift.org/install/linux/)," >&2
    echo "or use a release download, which has the binaries already." >&2
    exit 1
  }
  say "Building (swift build -c release)…"
  # The Linux build removes Package.resolved, which the Mac build needs: put it back.
  resolved=$(cat "$root/Package.resolved" 2>/dev/null || true)
  (cd "$root" && swift build -c release --static-swift-stdlib -Xswiftc -suppress-warnings)
  [[ -z $resolved ]] || printf '%s\n' "$resolved" >"$root/Package.resolved"
  src_tunnels=$root/.build/release/tunnels-cli
  src_tunnelsd=$root/.build/release/tunnelsd
  src_receiver=$root/build/tunnels-receiver
  src_networks=$root/build
  if have go; then
    "$root/scripts/build-receiver.sh"
    "$root/scripts/build-network.sh"
  elif [[ ! -x $src_receiver ]]; then
    echo "Note: without Go other computers can't connect to this one (Connect). Everything else works."
  fi
  [[ -x $src_networks/tunnels-openvpn ]] ||
    echo "Note: tunnels vpn needs scripts/build-openvpn.sh to be run once, before this script."
fi

if [[ $only_omarchy == no ]]; then
  # A download for another processor (x86_64 on an ARM machine) would
  # install fine and then fail to start; say so now instead.
  if ! "$src_tunnelsd" --version >/dev/null 2>&1; then
    echo "install.sh: $src_tunnelsd does not run on this machine ($(uname -m))." >&2
    echo "Download the Tunnels-…-linux-…-$(uname -m | sed s/aarch64/arm64/).tar.gz that matches it." >&2
    exit 1
  fi
  say "Installing tunnels and tunnelsd to $bindir"
  mkdir -p "$bindir"
  install -m 755 "$src_tunnels" "$bindir/tunnels.new" && mv -f "$bindir/tunnels.new" "$bindir/tunnels"
  install -m 755 "$src_tunnelsd" "$bindir/tunnelsd.new" && mv -f "$bindir/tunnelsd.new" "$bindir/tunnelsd"
  if [[ -f $src_receiver ]]; then
    install -m 755 "$src_receiver" "$bindir/tunnels-receiver.new" && mv -f "$bindir/tunnels-receiver.new" "$bindir/tunnels-receiver"
  fi
  if [[ -f $src_networks/tunnels-network && -f $src_networks/tunnels-openvpn ]]; then
    for p in tunnels-network tunnels-openvpn; do
      install -m 755 "$src_networks/$p" "$bindir/$p.new" && mv -f "$bindir/$p.new" "$bindir/$p"
    done
  fi
  case ":$PATH:" in
  *":$bindir:"*) ;;
  *) echo "Note: $bindir is not in your PATH. Add it, or call $bindir/tunnels." ;;
  esac

  # 2. The background service.
  if have systemctl && systemctl --user show-environment >/dev/null 2>&1; then
    say "Starting the background service (systemctl --user enable --now tunnels)"
    mkdir -p "$unitdir"
    sed "s|@BINDIR@|$bindir|g" "$here/systemd/tunnels.service" >"$unitdir/tunnels.service"
    systemctl --user daemon-reload
    systemctl --user enable tunnels.service >/dev/null 2>&1
    # A restart picks up the new binary; tunnelsd stops its ssh children first.
    systemctl --user restart tunnels.service
  else
    echo "No systemd user session here. Start the service yourself with: $bindir/tunnelsd &"
  fi
fi

# 3. Other desktops (GNOME, KDE, Xfce, Cinnamon…): the tray menu, started
# at each login. Omarchy has its own bar panel instead.
if [[ $only_omarchy == no && $omarchy != yes && -n ${XDG_CURRENT_DESKTOP:-} && -f $here/tunnels-tray.desktop ]]; then
  say "Adding the Tunnels menu to the top bar (starts at login)"
  mkdir -p "$(dirname "$autostart")"
  sed "s|^Exec=tunnels|Exec=$bindir/tunnels|" "$here/tunnels-tray.desktop" >"$autostart"
  pkill -f "$bindir/tunnels tray" 2>/dev/null || true
  if ! (setsid "$bindir/tunnels" tray --quiet >/dev/null 2>&1 &); then :; fi
  case ${XDG_CURRENT_DESKTOP,,} in
  *gnome*) echo "On GNOME the menu needs the \"AppIndicator and KStatusNotifierItem Support\" extension (Ubuntu has it)." ;;
  esac
fi

# 4. Omarchy: the bar plugin, a key for its panel, a floating window for the TUI.
if [[ $omarchy == yes ]]; then
  say "Adding the Tunnels plugin to the Omarchy bar"
  if have omarchy-plugin-validate && ! omarchy-plugin-validate "$here/omarchy-plugin"; then
    echo "install.sh: Omarchy refused the plugin (see above); skipping the bar." >&2
  else
    mkdir -p "$(dirname "$plugindir")"
    rm -rf "$plugindir.new"
    cp -R "$here/omarchy-plugin" "$plugindir.new"
    updating=no
    [[ -d $plugindir ]] && updating=yes
    rm -rf "$plugindir"
    mv "$plugindir.new" "$plugindir"
    if have omarchy-shell; then
      # A rescan finds a new plugin, but the shell keeps running an
      # already-loaded one's old code (even after reloadPlugins, which keeps
      # Qt's compiled copy): an update needs the shell restarted.
      if [[ $updating == yes ]]; then
        say "Restarting the Omarchy shell to load the new panel"
        if have omarchy-restart-shell; then
          omarchy-restart-shell >/dev/null 2>&1 || echo "Run: omarchy restart shell"
        else
          omarchy-shell shell reloadPlugins >/dev/null 2>&1 || true
        fi
      else
        omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
      fi
    fi
    if have omarchy; then
      omarchy plugin enable "$plugin_id" --section right >/dev/null 2>&1 ||
        echo "Enable it in the bar with: omarchy plugin enable $plugin_id"
    fi
  fi

  if [[ -f $hyprdir/hyprland.lua || -f $hyprdir/bindings.lua ]]; then
    say "Adding Super+Ctrl+U for the Tunnels panel"
    add_block "$hyprdir/bindings.lua" "o.bind(\"SUPER + CTRL + U\", \"Tunnels\", { panel = \"$plugin_id\" })"
    add_block "$hyprdir/hyprland.lua" 'o.window("org.omarchy.tunnels", { tag = "+floating-window" })'
  fi
fi

echo
say "Tunnels is installed."
echo "  tunnels ui            the full-screen interface"
echo "  tunnels import        bring in hosts from ~/.ssh/config (they start paused)"
echo "  tunnels --help        everything else"
if [[ $omarchy == yes ]]; then
  echo "  Super+Ctrl+U          the panel in the Omarchy bar"
fi

# 5. The window, when this download has it (the desktop one).
if [[ $only_omarchy == no && -f $here/window/install.sh ]]; then
  echo
  "$here/window/install.sh" ${window_args[@]+"${window_args[@]}"} || {
    echo "The command and the service are installed, but the window isn't (see above)." >&2
    exit 1
  }
fi
