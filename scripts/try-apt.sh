#!/bin/bash
# Installs Tunnels from the published APT repository, with the very commands
# in docs/linux.md, on each system given (needs Docker), and checks that it is
# the version expected and that nothing else may come from there:
#
#   scripts/try-apt.sh 3.5.0 ubuntu:24.04 debian:13 …
set -euo pipefail
cd "$(dirname "$0")/.."
v="${1:?Usage: scripts/try-apt.sh VERSION IMAGE...}"
shift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# The first block of commands under "Ubuntu and Debian", without the service.
awk '/^### Ubuntu and Debian/ { on = 1 } on && /^```$/ { exit } on && code { print } on && /^```bash$/ { code = 1 }' docs/linux.md |
  grep -v systemctl >"$tmp/setup.sh"
grep -q 'apt-get install' "$tmp/setup.sh" || { echo "docs/linux.md has no apt setup." >&2; exit 1; }
chmod -R a+rX "$tmp"
for img in "$@"; do
  echo "== $img"
  docker run --rm -e "V=$v" -v "$tmp":/t:ro "$img" sh -ec '
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends curl ca-certificates >/dev/null 2>&1
    printf "#!/bin/sh\nexec \"\$@\"\n" >/usr/local/bin/sudo; chmod +x /usr/local/bin/sudo
    sh -e /t/setup.sh >/tmp/log 2>&1 || { cat /tmp/log; exit 1; }
    if grep -E "^(W|E):" /tmp/log; then exit 1; fi
    tunnels --version; tunnelsd --version
    test "$(tunnels --version)" = "tunnels $V"
    apt-cache policy tunnels | sed -n 1,6p
    apt-cache policy | grep "k4but0s4n.github.io/tunnels" | grep -q "^ *-1 " || { echo "Other packages could come from the repository"; exit 1; }'
done
