<img src="docs/images/icon.png" width="96" alt="">

# Tunnels

[![Linux tests](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml/badge.svg)](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-black.svg)

[Download](https://github.com/k4but0s4n/tunnels/releases) ·
[Documentation](docs/README.md) ·
[Changelog](CHANGELOG.md) ·
[Roadmap](ROADMAP.md)

A small macOS menu bar app that keeps SSH tunnels up: local forwards (`-L`),
reverse forwards (`-R`) and SOCKS proxies (`-D`). Each tunnel is started,
paused, resumed, edited or removed with a click, reconnects by itself after
sleep or a network change, and **cannot get your address banned** by the
server's fail2ban.

macOS 14 or later, Apple silicon and Intel. Distributed as a notarized
Developer ID app (not the App Store). One third-party library,
[Sparkle](https://sparkle-project.org), for signed automatic updates; no
account, no telemetry. Current version: see [VERSION](VERSION) and the
[changelog](CHANGELOG.md).

<img src="docs/media/demo.gif" width="640" alt="Demo: an ssh command is pasted into New tunnel and every field fills in; then the panel shows three tunnels up, the server drops, all three show Reconnecting with a countdown, and they come back up by themselves with Service answers">

## Install

- **Download:** get `Tunnels-X.Y.Z.dmg` from
  [Releases](https://github.com/k4but0s4n/tunnels/releases/latest), open it
  and drag Tunnels onto Applications. It is notarized by Apple, so it opens
  without a Gatekeeper warning. Each release lists the DMG's SHA-256.
- **Homebrew:** `brew trust k4but0s4n/tap` once (Homebrew asks you to
  trust a tap that isn't its own), then
  `brew install --cask k4but0s4n/tap/tunnels`. This also installs the
  `tunnels` command.

Then open Tunnels from Applications: it lives in the menu bar. See
[Installing](docs/installing.md) for details and uninstalling.

### Linux and Omarchy

Tunnels also runs on Linux, as a background service (`tunnelsd`), the
`tunnels` command and a full-screen terminal interface (`tunnels ui`). On
[Omarchy](https://omarchy.org) 4.6 and later it adds an icon and a panel to
the top bar, in Omarchy's own style and theme, with **Super + Ctrl + U** to
open it. The same rules keep you unbanned. Download
`tunnels-X.Y.Z-linux-x86_64.tar.gz` (or `-aarch64`) from
[Releases](https://github.com/k4but0s4n/tunnels/releases/latest), unpack it
and run `./install.sh`. See [Tunnels on Linux](docs/linux.md).

## How it keeps you from being banned

Every connection runs Apple's `/usr/bin/ssh` as a child process:

```
/usr/bin/ssh -N -F none \
  -o IdentitiesOnly=yes -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ConnectTimeout=15 \
  -o StrictHostKeyChecking=yes -o PreferredAuthentications=publickey \
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
  -o ConnectionAttempts=1 -o LogLevel=VERBOSE \
  -o UseKeychain=yes -o AddKeysToAgent=yes \
  -i ~/.ssh/the_one_key -p 22 -l user -L 9443:localhost:9443 -- server
```

- **One key only.** `IdentitiesOnly=yes` plus `-F none`: no ssh config file
  is read, so no `IdentityFile` line can add a second key, and keys in the
  agent are never offered unless they are the chosen one. No password or
  keyboard-interactive tries either. (Values from `~/.ssh/config` are read by
  the app when you pick a `Host`, and the file is never written.)
- **At most 3 logins per server in any 10 minutes**, across all tunnels to
  that server (host + port; a jump host counts as its own server). Each ssh
  start counts *before* it runs. An attempt is given back only when ssh never
  reached the server's login (name not found, timed out, connection refused).
- **2 refused logins within 10 minutes stop the tunnel** for good, with
  "The server refused the key. Check the key and user, then press Reconnect."
  Pressing Reconnect is still subject to the 3-in-10-minutes limit.
- A key with a passphrase that is not unlocked is caught *before* connecting
  (the app checks the agent and the macOS Keychain), so it costs no attempt.
- An unknown or changed host key stops the tunnel with a clear warning. Host
  key checking is never turned off.

Network drops are counted separately from login failures. A dropped tunnel
waits 5 s, 15 s, 30 s, 1 min, 2 min, then every 3 min. While the Mac sleeps
or has no network nothing is tried; when the network comes back it
reconnects at once (`NWPathMonitor` and the wake notification).

## Using it

- **Install:** download the DMG from
  [Releases](https://github.com/k4but0s4n/tunnels/releases) and drag Tunnels
  to Applications. See [Installing](docs/installing.md).
- **Add a tunnel:** menu bar icon → **New tunnel…**, paste the ssh command you
  already use, or fill it in from a
  `Host` in `~/.ssh/config`. See the [user guide](docs/user-guide.md).
- **Keys with a passphrase:** run `ssh-add --apple-use-keychain ~/.ssh/key`
  once. Tunnels never asks for a passphrase or password.
- **From Terminal:** `tunnels list | pause NAME | resume NAME | reconnect
  NAME | --version`. See [Command line](docs/command-line.md).
- **Something wrong?** Every message is explained in
  [Troubleshooting](docs/troubleshooting.md).

## Documentation

| For users | For contributors |
| --- | --- |
| [Installing](docs/installing.md) | [Building and testing](docs/building.md) |
| [User guide](docs/user-guide.md) | [Architecture](docs/architecture.md) |
| [How it keeps you from being banned](docs/staying-unbanned.md) | [Versioning](docs/versioning.md) |
| [Command line](docs/command-line.md) | [Releasing](docs/releasing.md) |
| [Files and settings](docs/files.md) | [Contributing](CONTRIBUTING.md) |
| [Troubleshooting](docs/troubleshooting.md) | [Roadmap](ROADMAP.md) |
| [Privacy and security](docs/privacy-and-security.md) | [Security policy](SECURITY.md) |

## Build from source

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # if xcode-select points at the Command Line Tools
swift test
scripts/build-app.sh            # build/Tunnels.app, universal, ad-hoc signed
open build/Tunnels.app
```

Details are in [Building and testing](docs/building.md).

## Versioning

Tunnels follows [Semantic Versioning](https://semver.org). The `VERSION`
file is the source of truth, every release is tagged `vX.Y.Z`, and every
change users would notice goes in [CHANGELOG.md](CHANGELOG.md). See
[Versioning](docs/versioning.md).

## Licence

[MIT](LICENSE). Anyone can use, change and redistribute Tunnels, also in
closed apps, as long as the copyright notice and licence text stay with it.
