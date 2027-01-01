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

**Your servers and private networks, in one app.** Tunnels started as an app that keeps SSH
tunnels up. Now it is one place to reach, watch and work on your servers, at home, at work
or behind a firewall, from a Mac or from Linux:

- **Reach them:** SSH tunnels that stay up, [private networks](docs/user-guide.md#networks-behind-a-firewall)
  through your firewall's OpenVPN server, as a split or a full tunnel on the Mac, and
  [another computer](docs/user-guide.md#connect) of yours without opening it to the world.
- **Work on them:** a terminal with split view, files, one command on several servers,
  and workspaces that open a whole job in one click.
- **Watch them:** disk, memory, load and containers of each server, with Proxmox and
  VMware ESXi.
- **Share from them:** a public link for a local port, with a password if you like.
- **Understand them:** the AI you already use says what went wrong, and you press the button.

Everything reconnects by itself after sleep or a network change, your keys and passwords
stay on your computer, and Tunnels **cannot get your address banned** by a server's fail2ban.

- **On the Mac** (macOS 14 or later, Apple silicon and Intel): all of this in one window,
  and a menu bar icon for a quick look. It is notarized by Apple and updates itself.
- **On Linux** (x86_64 and arm64; Omarchy, Arch, Ubuntu 22.04,
  Debian 12 and newer): a background service with the `tunnels` command
  and a full-screen terminal interface, a menu for GNOME, KDE and Xfce, and on
  [Omarchy](https://omarchy.org) a panel in the top bar. On Omarchy, Arch,
  Ubuntu 24.04, Debian 13 and newer there is also the full window, with
  tunnels, terminal, files, Connect, shared links and keys. Networks are there with
  `tunnels vpn`. Servers, workspaces, one command on several servers and the whole
  network are on the Mac only for now.

No account and no telemetry, and the AI is off until you connect one. Both systems share one core, so the rules that
keep you unbanned are the same code on each. The Mac app uses two open-source
libraries: [Sparkle](https://sparkle-project.org) for signed updates and
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for the terminal. See
what's new in the [changelog](CHANGELOG.md).

<p align="center">
  <a href="docs/media/tunnels-5.3.mp4"><img src="docs/media/tunnels-5.3.gif" width="100%" alt="Tour of Tunnels. A short introduction opens the first time. Under Connect, a network behind a firewall is turned on and its services are ready, one of them on a page of its own; then the whole network, as a split or a full tunnel, with its DNS; and the same networks in the menu bar's menu. The Servers page shows the disk, memory, load and containers of each server, and one container that keeps restarting; an AI you connected says why. Then Proxmox and ESXi hosts side by side, with the IP addresses and the network traffic of a machine; that machine added over SSH with its address filled in, and restarted with a command that waits at the prompt; a server added in one step, or found on your own network; a workspace that opens its tunnels and sessions in one click; one command on several servers, waiting after the first; an old key replaced on every server; a tunnel that goes by home or by VPN; the same setup on several Macs; and sessions brought back after a restart. Click for the video."></a>
</p>

## New in 5, on the Mac

| | What you get |
| --- | --- |
| **[Servers](docs/user-guide.md#servers)** | Disk, memory, load and containers of each server at a glance, and a word when one needs a look. Docker and Podman by Compose project. Tunnels only reads, and installs nothing. |
| **[Proxmox and ESXi](docs/user-guide.md#proxmox-and-esxi)** | Hosts, virtual machines, containers and storage, with their IP addresses and network traffic, and a login that can't change anything. **Restart…** puts the command at the prompt of the right host, for you to run. AI agents can read it too, if you allow it. |
| **[Networks](docs/user-guide.md#networks-behind-a-firewall)** | Reach what is behind your firewall through its OpenVPN server, without another VPN app: only the services you add, or the whole network as a split or a full tunnel. Nothing to install on the servers there. |
| **[Workspaces](docs/user-guide.md#workspaces)** | A job's tunnels, sessions and folders in one click. After a restart, you [pick up where you left off](docs/user-guide.md#pick-up-where-you-left-off). |
| **[Run on several servers](docs/user-guide.md#run-on-several-servers)** | One command, one server after another. One that could change something waits after the first. |
| **[Replace a key everywhere](docs/user-guide.md#replace-a-key-everywhere)** | The old key goes only after the new one has logged in, so you are never locked out. |
| **[More than one way in](docs/user-guide.md#more-than-one-way-in)** | At home, over a VPN or through another server: the tunnel takes the way that fits. |
| **[The same setup on all your computers](docs/user-guide.md#the-same-setup-on-all-your-computers)** | Straight from one Mac to the other, never with keys or passwords. |

<p align="center">
  <img src="docs/images/servers.png" width="820" alt="The Servers page: disk, memory, load and containers of each server, with one that needs a look.">
</p>

On Linux, 5.3 has the parts both share, and networks with `tunnels vpn`.

## Ask your own AI

Connect the AI you already have, and it helps in every part of
Tunnels: with your **ChatGPT** Plus or Pro plan, with **Grok** through xAI's
Grok Build, with a model **on your computer** (Apple's, or Ollama) or **on your
own server** (LM Studio, vLLM, LiteLLM…), or with an **API key** for Claude,
Gemini, OpenAI or xAI.

<p align="center">
  <img src="docs/images/ai-ask.png" width="820" alt="A terminal session where Grafana keeps restarting. Beside it, Ask has read the result of its last command, says that Grafana can't write to its data folder, and has the next command ready to put at the prompt. Below it says that one secret was hidden.">
</p>

| Where | What you get |
| --- | --- |
| **A tunnel that fails** | **Explain this** says why, shows the line of the log it comes from, and lists what to try. |
| **A new tunnel** | **Describe it** in a sentence, "the Postgres on db-staging, on port 5433 here", and the form is filled in for you to check. |
| **Terminal** | **Ask** answers questions about what the session shows, once you allow it, and writes the command. **Explain these lines…** says what the output you selected means. |
| **Servers**, on the Mac | **Ask** about a server or a container, answered from what Tunnels read. |
| **Connect** | Why another computer can't connect, or why pairing failed. |
| **Shared links** | A port shared from a sentence, and why a request to it failed. |

**It suggests, you decide:**

- **You see what is sent first**, and can edit it. **Ask** reads your sessions
  only after you allow that AI to: the newest lines, with each question and when a
  command from it has ended. Names and addresses are replaced where it explains
  a problem, and addresses in a session.
- **Passwords stay here.** Tunnels takes out what looks like a password, a key
  or a token, and your saved passwords, before anything is sent. It asks when it
  isn't sure, and you can shut AI out of a host.
- **It can't do anything by itself.** Its buttons come from a fixed list. A
  command is put at the prompt and runs only when you press Return; one that
  deletes can only be copied.
- **No service in between.** Your question goes straight from your computer to
  the AI you chose.

[AI in Tunnels](docs/ai.md) has the details. Working in Claude Code, Codex or
Cursor? [They can use your tunnels](docs/agents.md) too, and have to ask you first.

## What it does

- **Keeps tunnels up:** local forwards (`-L`), reverse forwards (`-R`) and
  SOCKS proxies (`-D`), through jump hosts if needed, always on, on demand, or
  only on some Wi-Fi networks.
- **Unlocks your key:** when a key is locked, the tunnel stops before any login,
  and **Unlock key…** asks for the passphrase in a terminal, never in Tunnels.
- **Opens what's behind them:** a database in TablePlus, a web page in the
  browser, with a button for each service. New ports on the server are
  offered as they appear.
- **A terminal** (in the Mac app and the Linux window): all your hosts in one list, to filter by group and tag.
  Sessions go over a tunnel's own connection, up to four side by side, with
  files, ports, snippets and 31 themes.
- **Reaches networks behind a firewall** through their own OpenVPN server, without another
  VPN app and with nothing in between: only the services you choose, or on the Mac the whole network.
  See [Networks](docs/user-guide.md#networks-behind-a-firewall).
- **Connects two computers:** use a Mac or a Linux computer from
  another one, both ways, with each side approving, without turning on Remote
  Login or opening it to anyone else. See [Connect](docs/user-guide.md#connect).
- **Shares a port** at a public address, through your own server or a free
  relay, with a QR code, a password and a list of the requests that came in.
- **Explains what went wrong**, with the AI you connect: see
  [above](#ask-your-own-ai).
- **Works with the rest:** the `tunnels` command, `.tunnels.toml` for a
  project's tunnels, Shortcuts, widgets, Raycast, VS Code, and AI agents that
  have to ask you first.

## Install

### macOS

- **Download:** get `Tunnels-X.Y.Z.dmg` from
  [Releases](https://github.com/k4but0s4n/tunnels/releases/latest) (if that
  one is only for Linux, its first line links the Mac's), open it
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
| Ubuntu, Debian | [Add the repository](docs/linux.md#ubuntu-and-debian) once, then `sudo apt install tunnels` (and `tunnels-app` for the window) |
| Omarchy, Arch | `curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh \| sh` |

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
- **Add a tunnel:** **New tunnel** (⌘N) on the Mac, **New tunnel** (Ctrl N)
  in the Linux window, **+** in the
  Omarchy panel, or `n` in `tunnels ui`. Paste the ssh command you already
  use, or fill it in (on the Mac, also from a `Host` in `~/.ssh/config`). See
  the [user guide](docs/user-guide.md).
- **Keys with a passphrase:** run `ssh-add --apple-use-keychain ~/.ssh/key`
  once on the Mac, or `ssh-add ~/.ssh/key` once per login on Linux. Tunnels
  never asks for a passphrase or password.
- **Ask an AI:** connect one in **Settings › AI**, then press **Explain this**
  beside a problem, or **Describe it** in a new tunnel. See
  [AI in Tunnels](docs/ai.md).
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
| [AI in Tunnels](docs/ai.md) | |
| [AI agents](docs/agents.md) | |
| [Project tunnels](docs/projects.md) | |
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
The download also holds [OpenVPN](https://github.com/OpenVPN/openvpn) as a
program of its own, under GPL-2.0; its source is attached to each release.
The terminal's themes are from
[iTerm2 Color Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes)
(MIT); its notice is in
[TerminalThemes.swift](Sources/TunnelsCore/TerminalThemes.swift).
