<img src="docs/images/icon.png" width="96" alt="">

# Tunnels

[![Linux tests](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml/badge.svg)](https://github.com/k4but0s4n/tunnels/actions/workflows/linux-tests.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)
![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-black.svg)
![Linux x86_64 and arm64](https://img.shields.io/badge/Linux-x86__64%20%2B%20arm64-black.svg)

[Download for the Mac](https://github.com/k4but0s4n/tunnels/releases/download/v5.5.1/Tunnels-5.5.1.dmg) ·
[Install on Linux](docs/linux.md#install) ·
[User guide](docs/user-guide.md) ·
[All documentation](docs/README.md) ·
[Changelog](CHANGELOG.md) ·
[Roadmap](ROADMAP.md)

**Your servers and private networks, in one app for the Mac and Linux.**

Reach a server over SSH or through your firewall, work on it in a terminal, see how it is
doing, and give a port of your own a public link. Everything comes back by itself after sleep
or a change of network. There is no account, no telemetry and no service of ours in between.

<p align="center">
  <a href="docs/media/tunnels-5.4.mp4"><img src="docs/media/tunnels-5.4.gif" width="100%" alt="Tour of Tunnels. The Tunnels page shows each tunnel with its address on this Mac and its state. The Servers page shows the disk, memory, load and containers of each server, with Proxmox machines below them. Under Connect, a network is reached through its OpenVPN server: it is turned on, a graph shows its traffic, and the whole network is opened as a split tunnel, with the choice of what goes through it and which DNS server answers. The SASE page shows a Check Point SASE tenant: its networks with their regions, gateways and tunnels, the details of one tunnel, the applications and who may open them, and the firewall rules, where a change is looked over before it is saved. Then the menu bar's menu, the widgets, and an AI you connected that says why a container keeps restarting."></a>
</p>

## What you can do

### Reach your servers

| Part | What you get |
| --- | --- |
| [SSH tunnels](docs/user-guide.md#creating-a-tunnel) | A port there is a port here, and stays up: always, only when used, or only on some Wi-Fi networks. A button opens each service in the app that fits it. |
| [Networks behind a firewall](docs/networks.md) | Through the firewall's own OpenVPN server, without another VPN app: the services you choose, or [the whole network](docs/networks.md#the-whole-network) as a split or a full tunnel, with its DNS and your traffic as a graph. Nothing to install on the servers there. |
| [Check Point SASE](docs/sase.md) | On the Mac: your tenants' networks, gateways and tunnels, ZTNA applications, policies, members and groups, read through Check Point's own MCP and API, and changed from here once you allow it. |
| [Another computer of yours](docs/user-guide.md#connect) | Use a Mac or a Linux computer from another one. Both sides approve, and Remote Login stays off. |
| [More than one way in](docs/user-guide.md#more-than-one-way-in) | At home directly, elsewhere over a VPN or through another server. Tunnels takes the way that fits. |

<p align="center">
  <img src="docs/images/networks.png" width="820" alt="Networks under Connect: Office is connected, with three services that are ready and its whole network as a split tunnel. Home lab is off.">
</p>

### Work on them

| Part | What you get |
| --- | --- |
| [Terminal](docs/user-guide.md#terminal) | All your hosts in one list, and up to four sessions side by side, with files, snippets and 30 themes. |
| [Workspaces](docs/user-guide.md#workspaces) | A job's tunnels, sessions and folders in one click. After a restart, you [pick up where you left off](docs/user-guide.md#pick-up-where-you-left-off). |
| [Run on several servers](docs/user-guide.md#run-on-several-servers) | One command, one server after another. One that could change something waits after the first. |
| [Replace a key everywhere](docs/user-guide.md#replace-a-key-everywhere) | The old key goes only after the new one has logged in, so you are never locked out. |

### See how they are

| Part | What you get |
| --- | --- |
| [Servers](docs/user-guide.md#servers) | Disk, memory, load and containers at a glance, and a notice when one needs a look. Tunnels only reads, and installs nothing. |
| [Proxmox and ESXi](docs/user-guide.md#proxmox-and-esxi) | Hosts, virtual machines and storage, with addresses and network traffic, and a login that can't change anything. |

<p align="center">
  <img src="docs/images/servers.png" width="820" alt="The Servers page: disk, memory, load and containers of each server, with one that needs a look.">
</p>

### Share, and keep it the same everywhere

| Part | What you get |
| --- | --- |
| [Shared links](docs/sharing.md) | A public address for a port on your computer, through your own server or a free relay, with a password and a list of the requests. |
| [The same setup](docs/user-guide.md#the-same-setup-on-all-your-computers) | Your tunnels, hosts and snippets on each of your Macs, straight from one to the other, never with keys or passwords. |
| [Works with the rest](docs/command-line.md) | The `tunnels` command, [`.tunnels.toml`](docs/projects.md) for a project, [Shortcuts and widgets](docs/user-guide.md#shortcuts-and-widgets), and [AI agents](docs/agents.md), which have to ask you before they start or share anything. |

## On the Mac and on Linux

| Part | Mac | Linux |
| --- | :---: | :---: |
| SSH tunnels, terminal, files, keys, shared links, another computer | ✓ | ✓ |
| Help from your own AI | ✓ | ✓ |
| Chosen services on a network behind a firewall | ✓ | with `tunnels vpn` |
| The whole network, as a split or a full tunnel | ✓ | |
| Check Point SASE | ✓ | |
| Servers, Proxmox and ESXi | ✓ | |
| Workspaces, run on several servers, replace a key everywhere | ✓ | |
| More than one way in, the same setup | ✓ | |

The Mac app needs macOS 14 or later, on Apple silicon or Intel. On Linux, a background service
and the `tunnels` command run on Ubuntu 22.04 and Debian 12 or newer, Arch and
[Omarchy](https://omarchy.org), on x86_64 and arm64. The window needs Ubuntu 24.04 or Debian 13,
or newer, Arch or Omarchy.

## Install

### macOS

- **Download:** get [Tunnels-5.5.1.dmg](https://github.com/k4but0s4n/tunnels/releases/download/v5.5.1/Tunnels-5.5.1.dmg), open it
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

## Start

1. **Add a tunnel** with **New tunnel**: paste the `ssh` command you already use, or fill in
   the form.
2. **Or [add a network](docs/networks.md)** under **Connect › Networks**: choose the `.ovpn` file
   from your firewall, or type its address. On Linux, use `tunnels vpn`.
3. **Or add a server** under **Servers**, on the Mac, to see how it is.
4. **Or add a [Check Point SASE](docs/sase.md) tenant** under **SASE**, on the Mac, with an API key.
5. **Something wrong?** [Troubleshooting](docs/troubleshooting.md) explains the messages and
   what to do.

The [user guide](docs/user-guide.md) has the rest.

## Ask your own AI

Connect the AI you already have: your **ChatGPT** Plus or Pro plan, **Grok** through xAI's Grok
Build, a model **on your computer** (Apple's, or Ollama) or **on your own server** (LM Studio,
vLLM, LiteLLM…), or an **API key** for Claude, Gemini, OpenAI or xAI. It is off until you do.

<p align="center">
  <img src="docs/images/ai-ask.png" width="820" alt="A terminal session where Grafana keeps restarting. Beside it, Ask has read the result of its last command, says that Grafana can't write to its data folder, and has the next command ready to put at the prompt. Below it says that one secret was hidden.">
</p>

It says why a tunnel, a computer under Connect or a shared link fails, fills in a new tunnel
from a sentence, and answers questions about a terminal session or a server.

- **You see what is sent**, and it goes straight to the AI you chose. It reads a session only
  after you allow that.
- **Passwords stay here.** What looks like a password, a key or a token is taken out first, and
  Tunnels asks when it isn't sure.
- **You press the button.** A command is put at the prompt and runs only when you press Return.
  One that deletes can only be copied.

[AI in Tunnels](docs/ai.md) has the details.

## Safe by design

- **It is built so that it can't get you banned.** Many servers block an address after a few
  failed logins. A tunnel offers one key only, logs in at most 3 times in 10 minutes (10 on your
  own network), and stops after 2 refusals. No setting loosens that.
  [The exact rules](docs/staying-unbanned.md).
- **It never trusts a server by itself.** A new or changed identity stops the connection until
  you have checked it.
- **Your secrets are yours.** Tunnels uses the system's own `ssh` and stores only the path of
  your SSH keys. An OpenVPN profile, and its password if you choose to keep it, go into the Mac's
  Keychain, or on Linux into a file that only you can read. A password is sent only to the server it is for, never to us or to an AI.
- **On a network, you stay in control.** Only the services you add are open, and only to your
  computer. For the whole network, an administrator first has to allow a small helper.
- **Signed releases.** The Mac app is notarized by Apple, and the Linux downloads are signed.

[Privacy and security](docs/privacy-and-security.md) says what Tunnels stores and connects to.
Found a problem? See the [security policy](SECURITY.md).

## Build and contribute

```bash
git clone https://github.com/k4but0s4n/tunnels.git && cd tunnels
swift test
scripts/build-app.sh    # on a Mac: build/Tunnels.app
linux/install.sh        # on Linux: builds and installs for your account
```

You need Xcode on a Mac, or Swift 6 on Linux, and Go for Connect and Networks:
[Building and testing](docs/building.md) has the details. [Architecture](docs/architecture.md)
says how the code is laid out, and [Contributing](CONTRIBUTING.md) how to propose a change. What
comes next is in the [roadmap](ROADMAP.md), and what changed in the [changelog](CHANGELOG.md).

## Licence

[MIT](LICENSE). Anyone can use, change and redistribute Tunnels, also in closed apps, as long as
the copyright notice and licence text stay with it.

It is built with [Sparkle](https://sparkle-project.org) for the Mac's updates,
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for its terminal,
[gVisor](https://gvisor.dev)'s network stack for networks, and terminal themes from
[iTerm2 Color Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes)
([notice](Sources/TunnelsCore/TerminalThemes.swift)). The download also holds
[OpenVPN](https://github.com/OpenVPN/openvpn) as a program of its own, under GPL-2.0, built with
[OpenSSL](https://www.openssl.org) (Apache-2.0); the source of both is attached to each release.
