#!/bin/bash
# Pictures of the Linux window on a real Omarchy desktop, for the README.
# Run it in a terminal on Omarchy:
#
#   scripts/omarchy-screenshots.sh [FOLDER]
#
# FOLDER is where the pictures go; without it, the folder shared with the host
# computer, or ~/Pictures/tunnels-shots. It shows made-up tunnels and hosts from
# a temporary home, so yours are neither shown nor changed, and nothing logs in:
# every tunnel is paused. It moves to an empty workspace while it works, so
# leave the computer alone for half a minute.
set -euo pipefail

app=$(command -v tunnels-app || echo "$HOME/.local/bin/tunnels-app")
daemon=$(command -v tunnelsd || echo "$HOME/.local/bin/tunnelsd")
for need in grim jq hyprctl dbus-run-session "$app" "$daemon"; do
  command -v "$need" >/dev/null || { echo "Missing: $need" >&2; exit 1; }
done

out=${1:-}
if [[ -z $out ]]; then
  shared=$(findmnt -rn -t virtiofs,9p -o TARGET 2>/dev/null | head -n 1 || true)
  if [[ -n $shared && -w $shared ]]; then out=$shared/tunnels-shots; else out=$HOME/Pictures/tunnels-shots; fi
fi
mkdir -p "$out"

real_home=$HOME
real_run=$XDG_RUNTIME_DIR
demo=$(mktemp -d)
daemon_pid=""
back=$(hyprctl activeworkspace -j | jq .id)
cleanup() {
  [[ -z $daemon_pid ]] || kill "$daemon_pid" 2>/dev/null || true
  hyprctl dispatch workspace "$back" >/dev/null 2>&1 || true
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
  printf '{"id":"00000000-0000-4000-8000-00000000000%s","name":"%s","group":"%s","host":"%s","user":"dev","port":22,"paused":true,"forwards":[{"id":"00000000-0000-4000-8000-0000000001%02d","kind":"local","listenPort":%s,"targetHost":"localhost","targetPort":%s}]}' \
    "$1" "$2" "$3" "$4" "$1" "$5" "$6"
}
{
  echo '{"tunnels":['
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

export demo_app=$app demo_out=$out real_run real_home
HOME=$demo CFFIXED_USER_HOME=$demo XDG_RUNTIME_DIR=$demo/run WAYLAND_DISPLAY=$wayland \
  XDG_CONFIG_HOME="" XDG_DATA_HOME="" "$daemon" >"$demo/tunnelsd.log" 2>&1 &
daemon_pid=$!
sleep 2

hyprctl dispatch workspace empty >/dev/null
HOME=$demo CFFIXED_USER_HOME=$demo XDG_RUNTIME_DIR=$demo/run WAYLAND_DISPLAY=$wayland \
  XDG_CONFIG_HOME="" XDG_DATA_HOME="" dbus-run-session -- bash -c '
  "$demo_app" tunnels://open >"$HOME/app.log" 2>&1 &
  pid=$!
  hypr() { XDG_RUNTIME_DIR=$real_run hyprctl "$@"; }
  for _ in $(seq 40); do
    [[ -z $(hypr clients -j | jq -r ".[] | select(.pid == $pid) | .address") ]] || break
    sleep 0.25
  done
  address=$(hypr clients -j | jq -r ".[] | select(.pid == $pid) | .address" | head -n 1)
  [[ -n $address ]] || { echo "The window did not open:" >&2; cat "$HOME/app.log" >&2; exit 1; }
  sleep 2
  shot() { # NAME
    sleep 1.5
    geometry=$(hypr clients -j | jq -r ".[] | select(.address == \"$address\") | \"\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])\"")
    XDG_RUNTIME_DIR=$real_run grim -g "$geometry" "$demo_out/$1.png"
    echo "  $1.png"
  }
  screen() { sleep 1; XDG_RUNTIME_DIR=$real_run grim "$demo_out/$1.png"; echo "  $1.png"; }
  shot tunnels
  screen desktop-tunnels
  "$demo_app" tunnels://terminal; shot terminal
  screen desktop-terminal
  "$demo_app" --find; shot find
  screen desktop-find
  "$demo_app" tunnels://quick-share; shot quick-share
  kill $pid
'
echo "The pictures are in $out"
