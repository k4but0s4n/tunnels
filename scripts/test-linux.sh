#!/bin/bash
# Runs the whole test suite in Docker, including the end-to-end tests that
# start a real sshd (they edit ~/.ssh/known_hosts, so they only run in a
# throwaway container). Needs Docker.
set -euo pipefail
cd "$(dirname "$0")/.."
docker build -q -t tunnels-test Tests/docker >/dev/null
# The Linux build removes Package.resolved, which the Mac build needs: put it back.
docker run --rm -e TUNNELS_REAL_SSHD=1 -v "$PWD":/w -w /w tunnels-test \
  bash -c 'cp -p Package.resolved /tmp/ && trap "cp -p /tmp/Package.resolved /w/" EXIT
    swift build --build-tests -Xswiftc -suppress-warnings && .build/debug/TunnelsPackageTests.xctest'
