#!/bin/bash
# Tries the APT repository with throwaway keys: builds it from the .deb in
# build/, checks that changed files are refused, then installs from it with
# apt on each system given (needs Docker), or only makes the site without any:
#
#   scripts/test-apt.sh [ubuntu:24.04 debian:13 …]
set -euo pipefail
cd "$(dirname "$0")/.."
v=$(cat VERSION)
tmp=$(mktemp -d)
trap 'gpgconf --homedir "$tmp/gpg" --kill all 2>/dev/null || true; rm -rf "$tmp"' EXIT
mkdir -m 700 "$tmp/gpg"
mkdir -p "$tmp/debs" "$tmp/new/DEBIAN"
key() { gpg --homedir "$tmp/gpg" --batch --quiet --passphrase '' --quick-generate-key "$1" ed25519 sign never; }
key "Test repository" 2>/dev/null
key "Somebody else" 2>/dev/null
gpg --homedir "$tmp/gpg" --armor --export "Test repository" >"$tmp/tunnels.asc"

# The index needs both processors; the test systems use only amd64. The
# window's package is in it too when build/ has one.
for p in tunnels tunnels-app; do
  [ "$p" = tunnels ] || [ -f "build/${p}_$v-1_amd64.deb" ] || continue
  cp "build/${p}_$v-1_amd64.deb" "$tmp/debs/"
  printf 'Package: %s\nVersion: %s-1\nArchitecture: arm64\nMaintainer: Test <test@example.com>\nDescription: A stand-in\n' "$p" "$v" >"$tmp/new/DEBIAN/control"
  dpkg-deb -Zgzip --build "$tmp/new" "$tmp/debs/${p}_$v-1_arm64.deb" >/dev/null
done

sign() { # sign INDEX_FOLDER KEY_NAME
  local d="$1/dists/stable"
  rm -f "$d/InRelease" "$d/Release.gpg"
  gpg --homedir "$tmp/gpg" --batch --local-user "$2" --digest-algo SHA512 --clearsign --output "$d/InRelease" "$d/Release"
  gpg --homedir "$tmp/gpg" --batch --local-user "$2" --digest-algo SHA512 --armor --detach-sign --output "$d/Release.gpg" "$d/Release"
}
site() { rm -rf "$tmp/site"; tar -cf "$tmp/dists.tar" -C "$1" dists; APT_KEY="$tmp/tunnels.asc" scripts/apt-site.sh "$tmp/dists.tar" "$tmp/debs" "$tmp/site"; }
refused() { if site "$2" >/dev/null 2>&1; then echo "NOT refused: $1" >&2; exit 1; fi; echo "refused: $1"; }
copy() { rm -rf "$tmp/try"; cp -R "$tmp/index" "$tmp/try"; }

python3 scripts/apt-index.py make "$tmp/index" "$tmp"/debs/*.deb
sign "$tmp/index" "Test repository"

copy; sign "$tmp/try" "Somebody else"; refused "another key's signature" "$tmp/try"
copy; echo "Extra: 1" >>"$tmp/try/dists/stable/Release"; refused "a changed Release" "$tmp/try"
copy; echo >>"$tmp/try/dists/stable/main/binary-amd64/Packages"; refused "a changed Packages" "$tmp/try"
copy; ln -sf /etc/hostname "$tmp/try/dists/stable/main/binary-arm64/Packages"; refused "a link in the index" "$tmp/try"
copy; sed 's/^SHA256:$/&\n 0 0 ..\/x/' "$tmp/index/dists/stable/Release" >"$tmp/try/dists/stable/Release"; sign "$tmp/try" "Test repository"; refused "a Release that lists more files" "$tmp/try"
cp "$tmp/debs/tunnels_$v-1_amd64.deb" "$tmp/keep"; echo >>"$tmp/debs/tunnels_$v-1_amd64.deb"; refused "a changed package" "$tmp/index"
mv "$tmp/keep" "$tmp/debs/tunnels_$v-1_amd64.deb"
site "$tmp/index"

[ $# -gt 0 ] || { [ -z "${KEEP_SITE:-}" ] || cp -R "$tmp/site" "$KEEP_SITE"; exit 0; }
cp -R "$tmp/site" "$tmp/bad"
echo >>"$tmp/bad/pool/main/t/tunnels/tunnels_$v-1_amd64.deb"
# The first block of commands under "Ubuntu and Debian", without the service.
awk '/^### Ubuntu and Debian/ { on = 1 } on && /^```$/ { exit } on && code { print } on && /^```bash$/ { code = 1 }' docs/linux.md |
  grep -v systemctl >"$tmp/setup.sh"
grep -q 'apt-get install' "$tmp/setup.sh" || { echo "docs/linux.md has no apt setup." >&2; exit 1; }
chmod -R a+rX "$tmp"
for img in "$@"; do
  echo "== $img"
  # The very commands from docs/linux.md, with the site on this machine.
  docker run --rm -v "$tmp":/t:ro "$img" sh -ec '
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends curl ca-certificates python3 >/dev/null 2>&1
    printf "#!/bin/sh\nexec \"\$@\"\n" >/usr/local/bin/sudo; chmod +x /usr/local/bin/sudo
    (cd /t/site && python3 -m http.server 8080 >/dev/null 2>&1 &)
    (cd /t/bad && python3 -m http.server 8081 >/dev/null 2>&1 &)
    sleep 1
    sed "s|https://k4but0s4n.github.io/tunnels|http://localhost:8080|; s|k4but0s4n.github.io|localhost|g" /t/setup.sh >/tmp/setup.sh
    sh -e /tmp/setup.sh >/tmp/log 2>&1 || { cat /tmp/log; exit 1; }
    if grep -E "^(W|E):" /tmp/log; then exit 1; fi
    tunnels --version; tunnelsd --version
    test -f /usr/lib/systemd/user/tunnels.service
    apt-get remove -y -qq tunnels >/dev/null 2>&1
    apt-get clean
    sed -i "s|:8080|:8081|" /etc/apt/sources.list.d/tunnels.list
    apt-get update -qq
    if apt-get install -y -qq tunnels >/dev/null 2>&1; then echo "NOT refused by apt: a changed package"; exit 1; fi
    echo "refused by apt: a changed package"'
done
