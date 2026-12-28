#!/bin/sh
# Installs (or updates) Tunnels from the latest GitHub release, on any Linux
# with systemd: it downloads the release for this processor, checks its
# signature, and runs its install.sh for you (your home folder only, no sudo).
#
#   curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh | sh
#   curl -fsSL …/get.sh | sh -s -- --no-omarchy     options go to install.sh
#   TUNNELS_VERSION=1.1.0 sh get.sh                  a given version
#
# On Debian and Ubuntu you can install the .deb from the release page instead
# (see docs/linux.md).
set -eu

repo=k4but0s4n/tunnels
# The public half of the key that signs the downloads, the same as releaseKey
# in Sources/TunnelsCore/UpdateCheck.swift. Nothing unsigned is installed: see
# docs/releasing.md.
release_key="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKX6ni8NarWsTa+K2lQ4MWhKPNC69hpF7GmdxQvXhw1k"
case $(uname -m) in
x86_64 | amd64) arch=x86_64 ;;
aarch64 | arm64) arch=aarch64 ;;
*) echo "Tunnels has Linux builds for x86_64 and aarch64, not $(uname -m)." >&2; exit 1 ;;
esac
command -v curl >/dev/null || { echo "get.sh needs curl." >&2; exit 1; }
command -v sha256sum >/dev/null || { echo "get.sh needs sha256sum (coreutils)." >&2; exit 1; }

version=${TUNNELS_VERSION:-}
if [ -z "$version" ]; then
  # The latest release's tag, from where /releases/latest redirects to.
  url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest")
  version=${url##*/v}
  case $version in
  [0-9]*) ;;
  *) echo "Could not find the latest release of Tunnels." >&2; exit 1 ;;
  esac
fi

# The download has the window too. Before 4.0 there was one without it.
case $version in
[0-3].*) name="tunnels-$version-linux-$arch" ;;
*) name="Tunnels-$version-linux-desktop-$(echo "$arch" | sed s/aarch64/arm64/)" ;;
esac
base=${TUNNELS_BASE_URL:-"https://github.com/$repo/releases/download/v$version"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading Tunnels $version for $arch…"
curl -fsSL -o "$tmp/$name.tar.gz" "$base/$name.tar.gz"
curl -fsSL -o "$tmp/$name.tar.gz.sha256" "$base/$name.tar.gz.sha256"
(cd "$tmp" && sha256sum -c --quiet "$name.tar.gz.sha256") || { echo "The download's checksum does not match; nothing was installed." >&2; exit 1; }
if [ -n "$release_key" ]; then
  command -v ssh-keygen >/dev/null || { echo "get.sh needs ssh-keygen (openssh-client) to check the signature." >&2; exit 1; }
  curl -fsSL -o "$tmp/$name.tar.gz.sig" "$base/$name.tar.gz.sig" || { echo "This release isn't signed yet; nothing was installed." >&2; exit 1; }
  printf 'release@tunnels %s\n' "$release_key" >"$tmp/signers"
  ssh-keygen -Y verify -f "$tmp/signers" -I release@tunnels -n tunnels-release -s "$tmp/$name.tar.gz.sig" <"$tmp/$name.tar.gz" >/dev/null ||
    { echo "The download's signature is not from Tunnels; nothing was installed." >&2; exit 1; }
fi
tar -xzf "$tmp/$name.tar.gz" -C "$tmp"
# A server, or a desktop without what the window needs: all but the window.
window="$tmp/$name/window"
case " $* " in
*" --uninstall "* | *" --help "* | *" -h "*) ;;
*)
  if [ -d "$window" ] && ! "$window/bin/tunnels-app" --version >/dev/null 2>&1; then
    rm -rf "$window"
    echo "The window can't run here, so only the command and the service are installed."
    ! command -v pacman >/dev/null || echo "For the window, run this and then the installer again: sudo pacman -S --needed gtk4 libadwaita vte4 libsecret"
  fi
  ;;
esac
"$tmp/$name/install.sh" "$@"
