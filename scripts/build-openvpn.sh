#!/bin/bash
# Builds the openvpn program that Tunnels brings along for networks reached
# through a firewall's OpenVPN server, as build/tunnels-openvpn. It is OpenVPN's
# own source, unchanged, with a current OpenSSL inside it for the post-quantum
# key exchange: what a system has is often older, and macOS has none.
#
#   scripts/build-openvpn.sh            for this computer
#   scripts/build-openvpn.sh --docker   on Linux: on Ubuntu 22.04, as releases are
#
# On a Mac it is built for ARCHS (arm64 x86_64). On Linux it needs gcc or clang,
# make, perl, curl, pkg-config and libcap-ng-dev. OpenVPN is GPL-2.0: it stays a
# program of its own, and its source has to be offered beside every download
# (docs/releasing.md). The two source files are kept in build/sources.
set -euo pipefail
cd "$(dirname "$0")/.."

openvpn=2.7.10
openvpn_sha=0584613ade97a5ab67bf3e7b99feaaf6a70d50f8a2600a66cc32ed2458d64d63
openssl=3.5.10
openssl_sha=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03

if [[ ${1:-} == --docker ]]; then
  # Fetched here: the container gets no network for the build itself.
  FETCH_ONLY=1 "$0"
  exec docker run --rm -v "$PWD":/w -w /w ubuntu:22.04 bash -ec '
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq gcc make perl curl pkg-config libcap-ng-dev >/dev/null
    scripts/build-openvpn.sh; chown -R --reference=/w /w/build'
fi

mkdir -p build/sources
fetch() { # name sha256 url
  local f="build/sources/$1"
  sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
  if [[ ! -f $f || $(sum "$f") != "$2" ]]; then
    curl -fsSL --retry 3 -o "$f.new" "$3"
    [[ $(sum "$f.new") == "$2" ]] || { echo "build-openvpn.sh: $1 is not the file it should be" >&2; rm -f "$f.new"; exit 1; }
    mv -f "$f.new" "$f"
  fi
}
fetch "openvpn-$openvpn.tar.gz" "$openvpn_sha" "https://github.com/OpenVPN/openvpn/releases/download/v$openvpn/openvpn-$openvpn.tar.gz"
fetch "openssl-$openssl.tar.gz" "$openssl_sha" "https://github.com/openssl/openssl/releases/download/openssl-$openssl/openssl-$openssl.tar.gz"
[[ -z ${FETCH_ONLY:-} ]] || exit 0

system=$(uname -s)
if [[ $system == Darwin ]]; then archs=${ARCHS:-arm64 x86_64}; else archs=$(uname -m); fi
# Made before, from these versions and this script?
stamp="$openvpn $openssl $system $archs $(cksum < scripts/build-openvpn.sh)"
if [[ -x build/tunnels-openvpn && $(cat build/tunnels-openvpn.stamp 2>/dev/null) == "$stamp" ]]; then
  echo "build/tunnels-openvpn is up to date"
  exit
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
jobs=$(getconf _NPROCESSORS_ONLN)
quiet() { "$@" >"$work/log" 2>&1 || { tail -40 "$work/log" >&2; exit 1; }; }
bins=()
for a in $archs; do
  d="$work/$a"
  mkdir -p "$d"
  tar -xzf "build/sources/openssl-$openssl.tar.gz" -C "$d"
  tar -xzf "build/sources/openvpn-$openvpn.tar.gz" -C "$d"
  host=() cc=${CC:-cc} flags="-O2 -fstack-protector-strong" link="" extra="" capng=()
  case "$system $a" in
    "Darwin arm64") target=darwin64-arm64-cc ;;
    "Darwin x86_64") target=darwin64-x86_64-cc ;;
    "Linux x86_64") target=linux-x86_64 ;;
    "Linux aarch64") target=linux-aarch64 ;;
    *) echo "build-openvpn.sh: unknown processor: $a" >&2; exit 1 ;;
  esac
  if [[ $system == Darwin ]]; then
    cc="clang -arch $a" flags="$flags -mmacosx-version-min=14.0"
    host=(--host="${a/arm64/aarch64}-apple-darwin")
  else
    command -v "$cc" >/dev/null || cc=clang
    flags="$flags -D_FORTIFY_SOURCE=2 -fPIE" link="-pie -Wl,-z,relro,-z,now" extra="-ldl -lpthread"
    # Linked in, so that nothing has to be installed for it.
    lib=$(find -H /usr/lib /usr/lib64 -name libcap-ng.a 2>/dev/null | head -1 || true)
    [[ -n $lib ]] || { echo "build-openvpn.sh: needs libcap-ng-dev" >&2; exit 1; }
    capng=(LIBCAPNG_CFLAGS=" " LIBCAPNG_LIBS="$lib")
  fi
  echo "OpenSSL $openssl for ${a}…"
  # It reads no settings file: nobody but the system can write in /var/empty.
  (cd "$d/openssl-$openssl"
   quiet env CC="$cc" CFLAGS="$flags" ./Configure "$target" no-shared no-module no-legacy no-tests no-apps no-docs no-comp no-ssl3 no-dtls1 \
     --prefix="$d/ssl" --libdir=lib --openssldir=/var/empty/tunnels
   quiet make -j"$jobs" build_sw
   quiet make install_dev)
  echo "OpenVPN $openvpn for ${a}…"
  (cd "$d/openvpn-$openvpn"
   quiet env CC="$cc" CFLAGS="$flags" LDFLAGS="$link" OPENSSL_CFLAGS="-I$d/ssl/include" OPENSSL_LIBS="$d/ssl/lib/libssl.a $d/ssl/lib/libcrypto.a $extra" \
     ${capng[@]+"${capng[@]}"} ./configure ${host[@]+"${host[@]}"} --disable-lzo --disable-lz4 --enable-comp-stub --disable-plugins --disable-dco --disable-management \
     --disable-port-share --disable-unit-tests
   quiet make -j"$jobs")
  strip "$d/openvpn-$openvpn/src/openvpn/openvpn"
  bins+=("$d/openvpn-$openvpn/src/openvpn/openvpn")
done
if [[ $system == Darwin ]]; then
  lipo -create "${bins[@]}" -output build/tunnels-openvpn
else
  install -m 755 "${bins[0]}" build/tunnels-openvpn
fi
# The licences go along with it.
{
  cat "$d/openvpn-$openvpn/COPYING"
  printf '\n\n===== GNU General Public License, version 2 =====\n\n'
  cat "$d/openvpn-$openvpn/COPYRIGHT.GPL"
  printf '\n\n===== OpenSSL %s: Apache License 2.0 =====\n\n' "$openssl"
  cat "$d/openssl-$openssl/LICENSE.txt"
  printf '\n\nThe source of this program is openvpn-%s.tar.gz and openssl-%s.tar.gz, unchanged,\nbuilt with scripts/build-openvpn.sh from https://github.com/k4but0s4n/tunnels\n' "$openvpn" "$openssl"
} > build/LICENSE-OpenVPN
echo "$stamp" > build/tunnels-openvpn.stamp
echo "Built build/tunnels-openvpn"
