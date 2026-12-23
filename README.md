<img src="docs/images/icon.png" width="96" alt="">

# Tunnels

[![Linux tests](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml/badge.svg)](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-black.svg)
![Linux x86_64 and arm64](https://img.shields.io/badge/Linux-x86__64%20%2B%20arm64-black.svg)

[Download](https://github.com/k4but0s4n/tunnels/releases) ·
[Documentation](docs/README.md) ·
[Changelog](CHANGELOG.md) ·
[Roadmap](ROADMAP.md)

A small app for macOS and Linux that keeps SSH tunnels up: local forwards
(`-L`), reverse forwards (`-R`) and SOCKS proxies (`-D`). Each tunnel is
started, paused, resumed, edited or removed with a click, reconnects by
itself after sleep or a network change, and **cannot get your address
banned** by the server's fail2ban.

- **macOS 14 or later**, Apple silicon and Intel: an app with a window, a
  built-in terminal and a menu bar icon, distributed as a notarized
  Developer ID app (not the App Store).
- **Linux**, x86_64 and arm64 (Debian 11, Ubuntu 20.04, Fedora, RHEL 9,
  openSUSE, Arch and newer): a background service with the `tunnels` command
  and a full-screen terminal interface, and on
  [Omarchy](https://omarchy.org) a panel in the top bar.

Both share one core, so the rules that keep you unbanned are the same code
on both. No account, no telemetry. The Mac app uses two third-party
libraries: [Sparkle](https://sparkle-project.org) for signed automatic
updates and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for the
terminal. Current version: see [VERSION](VERSION) and the
[changelog](CHANGELOG.md).

<p align="center">
<img src="docs/images/window.png" width="100%" alt="Tunnels on the Mac: the sidebar with Tunnels, Terminal and its open sessions, Shared links and Files; tunnels in two groups with their route, status and a switch; and the details of Postgres staging">
</p>

<p>
<img src="docs/images/terminal.png" width="620" alt="Four terminal sessions side by side in one window, each with its name and address, and boxed together in the sidebar">
<img src="docs/images/menu.png" width="230" alt="The menu under the menu bar icon: how many tunnels are up, and a switch for each">
</p>

<p align="center">
  <a href="docs/media/demo.mp4"><img src="docs/media/demo.gif" width="100%" alt="Demo: a new port on the server is offered and forwarded with one click; a session opens on web-1 in the same window; sessions dragged together until four share the view; web-1 gets its own theme from its details; Quick share (⌃⌥S) gives a public link and a QR code; a webhook arrives in Requests; and the menu bar menu switches a tunnel on."></a>
</p>

<p>
<img src="docs/images/linux-panel.png" width="320" alt="Tunnels on Linux: the panel in the Omarchy bar, with five tunnels, their state and route">
<img src="docs/images/linux-log-history.png" width="320" alt="Tunnels on Linux: a tunnel's last 24 hours, what happened, and ssh's output">
</p>

## What it does

- **Keeps tunnels up:** forwards, reverse forwards and SOCKS proxies, through
  jump hosts if needed, always on, on demand, or only on some Wi-Fi networks.
- **Opens what's behind them:** a database in TablePlus, a web page in the
  browser, with a button for each service. New ports on the server are
  offered as they appear.
- **A terminal** (Mac): sessions go over a tunnel's own connection, up to four
  side by side, with files, ports, snippets and 31 themes.
- **Shares a port** at a public address, through your own server or a free
  relay, with a QR code, a password and a list of the requests that came in.
- **Works with the rest:** the `tunnels` command, `.tunnels.toml` for a
  project's tunnels, Shortcuts, widgets, Raycast, VS Code, and AI agents that
  have to ask you first.

## Install

### macOS

- **Download:** get `Tunnels-X.Y.Z.dmg` from
  [Releases](https://github.com/k4but0s4n/tunnels/releases/latest), open it
  and drag Tunnels onto Applications. It is notarized by Apple, so it opens
  without a Gatekeeper warning. Each release lists the DMG's SHA-256.
  Tunnels then updates itself.
- **Homebrew:** `brew trust k4but0s4n/tap` once (Homebrew asks you to
  trust a tap that isn't its own), then
  `brew install --cask k4but0s4n/tap/tunnels`. This also installs the
  `tunnels` command.

Then open Tunnels from Applications. See
[Installing](docs/installing.md) for details and uninstalling.

### Linux

From [Releases](https://github.com/k4but0s4n/tunnels/releases/latest):

| System | Install |
| --- | --- |
| Ubuntu, Debian | `sudo apt install ./tunnels_X.Y.Z-1_amd64.deb` (or `_arm64`) |
| Fedora, RHEL, openSUSE | `sudo dnf install ./tunnels-X.Y.Z-1.x86_64.rpm` (or `.aarch64`) |
| Omarchy, and any other distribution | `curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh \| sh` |

Then start the service for your account with
`systemctl --user enable --now tunnels` (the one-line installer does this
for you) and run `tunnels ui`. On [Omarchy](https://omarchy.org) 4.6 and
later, the one-line installer also adds an icon and a panel to the top bar,
in Omarchy's own style and theme, with **Super + Ctrl + U** to open it. See
[Tunnels on Linux](docs/linux.md).

## How it keeps you from being banned

Every connection runs the system's own `/usr/bin/ssh` as a child process
(this is the Mac's; on Linux the two Keychain options are left out):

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
  that server (host + port; a jump host counts as its own server). A server
  on your own network (a private address, or a `.lan`, `.local`, `.internal`
  or `.lab` name) gets 10. Each ssh
  start counts *before* it runs. An attempt is given back only when ssh never
  reached the server's login (name not found, timed out, connection refused).
- **2 refused logins within 10 minutes stop the tunnel** for good, with
  "The server refused the key. Check the key and user, then press Reconnect."
  Pressing Reconnect is still subject to the 3-in-10-minutes limit.
- A key with a passphrase that is not unlocked is caught *before* connecting
  (the app checks the ssh agent, and on the Mac the Keychain), so it costs
  no attempt.
- An unknown or changed host key stops the tunnel with a clear warning. Host
  key checking is never turned off.

Network drops are counted separately from login failures. A dropped tunnel
waits 5 s, 15 s, 30 s, 1 min, 2 min, then every 3 min. While the computer
sleeps or has no network nothing is tried; when the network comes back it
reconnects at once (`NWPathMonitor` and the wake notification on the Mac,
netlink and the boot clock on Linux).

## Using it

- **Install:** see above, [Installing](docs/installing.md) for the Mac and
  [Tunnels on Linux](docs/linux.md).
- **Add a tunnel:** **New tunnel** (⌘N) on the Mac, **+** in the
  Omarchy panel, or `n` in `tunnels ui`. Paste the ssh command you already
  use, or fill it in (on the Mac, also from a `Host` in `~/.ssh/config`). See
  the [user guide](docs/user-guide.md).
- **Keys with a passphrase:** run `ssh-add --apple-use-keychain ~/.ssh/key`
  once on the Mac, or `ssh-add ~/.ssh/key` once per login on Linux. Tunnels
  never asks for a passphrase or password.
- **From a terminal:** `tunnels list | pause NAME | resume NAME | reconnect
  NAME | --version`. See [Command line](docs/command-line.md).
- **Something wrong?** Every message is explained in
  [Troubleshooting](docs/troubleshooting.md).

## Documentation

| For users | For contributors |
| --- | --- |
| [Installing on the Mac](docs/installing.md) | [Building and testing](docs/building.md) |
| [Tunnels on Linux](docs/linux.md) | |
| [User guide](docs/user-guide.md) | [Architecture](docs/architecture.md) |
| [How it keeps you from being banned](docs/staying-unbanned.md) | [Versioning](docs/versioning.md) |
| [Command line](docs/command-line.md) | [Releasing](docs/releasing.md) |
| [Sharing a port](docs/sharing.md) | |
| [Project tunnels](docs/projects.md) | |
| [AI agents](docs/agents.md) | |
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

On Linux, with Swift 6 or Docker:

```bash
swift test                      # or: docker run --rm -v "$PWD":/w -w /w swift:6.0-noble swift test
scripts/build-linux.sh --docker # build/tunnels-X.Y.Z-linux-ARCH.tar.gz
linux/install.sh                # builds and installs for your account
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
The terminal's themes are from
[iTerm2 Color Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes)
(MIT); its notice is in
[TerminalThemes.swift](Sources/TunnelsCore/TerminalThemes.swift).
