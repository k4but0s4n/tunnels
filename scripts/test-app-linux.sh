#!/bin/bash
# Installs the two packages in build/ on a clean system, opens the window on a
# virtual screen and checks what must hold: it opens, a second start shows the
# same one, and closing or killing it stops neither the service nor a tunnel's
# state. Leaves pictures in build/shots. Needs Docker:
#
#   scripts/test-app-linux.sh [ubuntu:24.04 debian:13 …]
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ${1:-} != --inside ]]; then
  for img in "${@:-ubuntu:24.04}"; do
    echo "== $img"
    docker run --rm -v "$PWD":/w -w /w "$img" scripts/test-app-linux.sh --inside "${img//[:\/]/-}"
  done
  exit 0
fi

export DEBIAN_FRONTEND=noninteractive HOME=/root GDK_BACKEND=x11 GSK_RENDERER=cairo LC_ALL=C.UTF-8 DISPLAY=:9
arch=$(dpkg --print-architecture)
version=$(cat VERSION)
apt-get update -qq
apt-get install -y -qq "./build/tunnels_$version-1_$arch.deb" "./build/tunnels-app_$version-1_$arch.deb" \
  xvfb xdotool x11-apps imagemagick dbus fonts-dejavu-core procps libglib2.0-bin >/dev/null 2>&1
shots="build/shots/$2"
mkdir -p "$shots"
ask() { tunnels list 2>&1; }
fail() { echo "FAILED: $1" >&2; cat /tmp/app.log 2>/dev/null >&2 || true; exit 1; }
shown() { xdotool search --onlyvisible --name Tunnels 2>/dev/null | wc -l; }
wait_for() { for _ in $(seq 40); do [ "$(shown)" -ge 1 ] && return; sleep 0.25; done; fail "$1"; }
running() { ps -eo stat=,comm= | awk '$1 !~ /^Z/ && $2 == "tunnels-app"' | wc -l; }
picture() { sleep "${2:-1}"; import -window root "$shots/$1.png"; }

(Xvfb :9 -screen 0 1180x760x24 >/dev/null 2>&1 &)
dbus-daemon --session --address=unix:path=/tmp/bus --fork
export DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/bus
# One tunnel, paused, so nothing tries to log in anywhere.
mkdir -p ~/.config/tunnels
cat >~/.config/tunnels/tunnels.json <<'JSON'
{"version": 2, "tunnels": [{"id": "F605E4AD-00E5-4E9F-BA9C-2AD73C8E6D6C", "name": "test-tunnel", "paused": true,
  "host": "db.example.com", "port": 22, "user": "dev", "keyPath": "/root/.ssh/id_ed25519",
  "forwards": [{"id": "53D9383B-A2E4-471A-8F8B-F4DB313863EA", "kind": "local", "listenPort": 5432, "targetHost": "localhost", "targetPort": 5432}]}]}
JSON
(tunnelsd >/tmp/tunnelsd.log 2>&1 &)
sleep 1
tunnels-app --version
(tunnels-app >/tmp/app.log 2>&1 &)
wait_for "the window didn't open"
picture first 2

tunnels app test-tunnel || fail "the command didn't reach the window"
picture tunnels 2
[ "$(running)" -eq 1 ] || fail "a second window's program started"
xdotool key ctrl+2; picture terminal
xdotool key ctrl+comma; picture settings
xdotool key Escape; sleep 0.5; xdotool key ctrl+w; sleep 1.5
[ "$(shown)" -eq 0 ] || fail "the window didn't close"
ask | grep -q test-tunnel || fail "the service went with the window"

# The desktop starts it by its name, as a notification does.
gdbus call --session --dest io.github.k4but0s4n.Tunnels --object-path /io/github/k4but0s4n/Tunnels \
  --method org.freedesktop.Application.Activate '{}' >/dev/null || fail "the desktop couldn't start it"
wait_for "the desktop couldn't open the window"
pkill -9 -x tunnels-app; sleep 0.5
ask | grep -q test-tunnel || fail "the service went when the window was killed"
chmod -R a+rwX build/shots
echo "the window opens, closes and leaves the service alone"
