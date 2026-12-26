#!/bin/bash
# Records the Linux window on a real Omarchy desktop, for the README's
# animation. Run it in a terminal on Omarchy:
#
#   scripts/omarchy-record.sh [FOLDER]
#
# FOLDER is where the recording goes; without it, the folder shared with the
# host computer, or ~/Pictures/tunnels-record. It goes to an empty workspace,
# opens the window with made-up tunnels and hosts from a temporary home (yours
# are neither shown nor changed, and every tunnel is paused, so nothing logs
# in), walks through its pages by itself and takes a picture of the screen
# several times a second. Close other notifications first, and leave the
# computer alone for half a minute. The result is FOLDER/tunnels-omarchy.tar.
set -euo pipefail

app=$(command -v tunnels-app || echo "$HOME/.local/bin/tunnels-app")
daemon=$(command -v tunnelsd || echo "$HOME/.local/bin/tunnelsd")
for need in grim jq hyprctl tar dbus-run-session "$app" "$daemon"; do
  command -v "$need" >/dev/null || { echo "Missing: $need" >&2; exit 1; }
done

out=${1:-}
if [[ -z $out ]]; then
  shared=$(findmnt -rn -t virtiofs,9p -o TARGET 2>/dev/null | head -n 1 || true)
  if [[ -n $shared && -w $shared ]]; then out=$shared; else out=$HOME/Pictures/tunnels-record; fi
fi
mkdir -p "$out"

real_home=$HOME
real_run=$XDG_RUNTIME_DIR

# Hyprland with a Lua config takes Lua in `hyprctl dispatch`; older ones words.
if [[ $(hyprctl dispatch 'hl.dsp.no_op()' 2>/dev/null) == ok ]]; then lua=1; else lua=""; fi
workspace() { # NAME or NUMBER
  if [[ -n $lua ]]; then hyprctl dispatch "hl.dsp.focus({ workspace = \"$1\" })"; else hyprctl dispatch workspace "$1"; fi >/dev/null
}
demo=$(mktemp -d)
daemon_pid=""
film_pid=""
back=$(hyprctl activeworkspace -j | jq .id)
cleanup() {
  [[ -z $film_pid ]] || kill "$film_pid" 2>/dev/null || true
  [[ -z $daemon_pid ]] || kill "$daemon_pid" 2>/dev/null || true
  workspace "$back" 2>/dev/null || true
  rm -rf "$demo"
}
trap cleanup EXIT

mkdir -p "$demo/.config/tunnels" "$demo/.local/state" "$demo/run"
chmod 700 "$demo/run"
# The theme the desktop uses now.
for d in .config/omarchy .local/state/omarchy; do
  [[ ! -e $real_home/$d ]] || ln -s "$real_home/$d" "$demo/$d"
done

tunnel() { # NUMBER NAME GROUP HOST PORT TARGET
  printf '{"id":"00000000-0000-4000-8000-00000000000%s","name":"%s","group":"%s","host":"%s","user":"dev","port":22,"keyPath":"~/.ssh/id_ed25519","paused":true,"forwards":[{"id":"00000000-0000-4000-8000-0000000001%02d","kind":"local","listenPort":%s,"targetHost":"localhost","targetPort":%s}]}' \
    "$1" "$2" "$3" "$4" "$1" "$5" "$6"
}
{
  echo '{"version":2,"tunnels":['
  tunnel 1 "Postgres staging" Work db-staging.example.com 5432 5432; echo ,
  tunnel 2 "Web preview" Work web-1.example.com 3000 8000; echo ,
  tunnel 3 "Redis" Work cache-1.example.com 6379 6379; echo ,
  tunnel 4 "Home Assistant" "Home lab" home.example.net 8123 8123; echo ,
  tunnel 5 "Grafana" "Home lab" monitor.example.net 3001 3000
  echo ']}'
} >"$demo/.config/tunnels/tunnels.json"
printf '{"welcomed":true,"width":1180,"height":760}' >"$demo/.config/tunnels/window.json"

wayland=${WAYLAND_DISPLAY:-wayland-1}
[[ $wayland == /* ]] || wayland=$real_run/$wayland

export demo_app=$app demo_out=$out real_run real_home lua
HOME=$demo CFFIXED_USER_HOME=$demo XDG_RUNTIME_DIR=$demo/run WAYLAND_DISPLAY=$wayland \
  XDG_CONFIG_HOME="" XDG_DATA_HOME="" "$daemon" >"$demo/tunnelsd.log" 2>&1 &
daemon_pid=$!
sleep 2

workspace empty
sleep 1
# The camera: the whole screen, each picture named by its time in milliseconds.
mkdir "$demo/frames"
(while :; do
  grim -t jpeg -q 88 "$demo/frames/$(date +%s%3N).jpg" || exit 1
  sleep 0.08
done) &
film_pid=$!

HOME=$demo CFFIXED_USER_HOME=$demo XDG_RUNTIME_DIR=$demo/run WAYLAND_DISPLAY=$wayland \
  XDG_CONFIG_HOME="" XDG_DATA_HOME="" ADW_DISABLE_PORTAL=1 GDK_DEBUG=no-portals USER=dev LOGNAME=dev dbus-run-session -- bash -c '
  sleep 1.5
  "$demo_app" >"$HOME/app.log" 2>&1 &
  pid=$!
  hypr() { XDG_RUNTIME_DIR=$real_run hyprctl "$@"; }
  for _ in $(seq 40); do
    address=$(hypr clients -j | jq -r ".[] | select(.pid == $pid) | .address" | head -n 1)
    [[ -z $address ]] || break
    sleep 0.25
  done
  [[ -n $address ]] || { echo "The window did not open:" >&2; cat "$HOME/app.log" >&2; exit 1; }
  # Keys go to this window only.
  key() { # MODS KEY [SECONDS to wait after]
    if [[ -n $lua ]]; then
      said=$(hypr dispatch "hl.dsp.send_shortcut({ mods = \"$1\", key = \"$2\", window = \"address:$address\" })")
    else
      said=$(hypr dispatch sendshortcut "$1, $2, address:$address")
    fi
    [[ $said == ok ]] || { echo "Hyprland did not take the key $1 $2: $said" >&2; exit 1; }
    sleep "${3:-2.5}"
  }
  word() { for ((i = 0; i < ${#1}; i++)); do key "" "${1:i:1}" 0.12; done; sleep 1; }
  sleep 3
  key CTRL 2                          # Terminal
  key CTRL 4                          # Shared links
  key CTRL K 1.5; word connect        # Connect or find, to the Connect page
  key "" DOWN 0.8
  key "" RETURN 4
  "$demo_app" tunnels://quick-share; sleep 3.5
  key "" ESCAPE 1
  key CTRL 1 3                        # Tunnels
  kill $pid
'
kill "$film_pid" 2>/dev/null || true
film_pid=""
tar -C "$demo/frames" -cf "$out/tunnels-omarchy.tar" .
echo "Done: $out/tunnels-omarchy.tar ($(ls "$demo/frames" | wc -l) pictures)"
