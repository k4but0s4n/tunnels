# Tunnels documentation

Tunnels is one app to reach, watch and work on your servers and private networks. It runs on
macOS (a window, a built-in terminal and a menu bar icon) and Linux (a window, a background
service, `tunnels ui`, and a panel in the Omarchy bar). It keeps SSH tunnels up without ever
getting your address banned by a server, reaches networks behind a firewall through their
OpenVPN server, shows and changes your Check Point SASE tenants, and with an AI that you
already use it explains what went wrong.

## For people who use Tunnels

| Page | What it covers |
| --- | --- |
| [Installing](installing.md) | On the Mac: system requirements, installing, the `tunnels` command, updating and removing |
| [Tunnels on Linux](linux.md) | On Linux: the downloads, the window, the Omarchy bar panel, `tunnels ui`, the service and the ssh agent |
| [User guide](user-guide.md) | The window and the menu, creating tunnels, your servers with their containers, Proxmox and ESXi, workspaces, the terminal and its split view, replacing a key, files, themes, sharing, asking an AI, keys, the log, notifications and settings |
| [Networks behind a firewall](networks.md) | Reaching a private network through its OpenVPN server: setting up the server, chosen services or the whole network, split and full tunnel, DNS, your traffic |
| [Check Point SASE](sase.md) | Adding a tenant with an API key, what each part shows, and changing networks, tunnels, rules, members and objects |
| [How Tunnels keeps you from being banned](staying-unbanned.md) | The exact ssh command, the login limits, reconnect timing and host keys |
| [Command line](command-line.md) | The `tunnels` command, on both systems |
| [Sharing](sharing.md) | A public address for a port on your computer, through your own server or a free relay |
| [Project tunnels](projects.md) | `.tunnels.toml`: the tunnels a repository needs, and `tunnels run` |
| [AI in Tunnels](ai.md) | Connecting ChatGPT, Grok, a model of your own or an API key; what it can do for tunnels, servers, the terminal, Connect and shared links; and what it is sent |
| [AI agents](agents.md) | Letting Claude Code or another agent see your tunnels and ask to start one |
| [Files and settings](files.md) | Where Tunnels keeps its files, the `tunnels.json` format, import and export |
| [Troubleshooting](troubleshooting.md) | Every message Tunnels can show, what it means, and what to do |
| [Privacy and security](privacy-and-security.md) | What Tunnels stores, what it never touches, and how to report a problem |

## For people who work on Tunnels

| Page | What it covers |
| --- | --- |
| [Building and testing](building.md) | Building from source, running the tests, the real-sshd tests |
| [Architecture](architecture.md) | How the code is laid out and how a tunnel is supervised |
| [Versioning](versioning.md) | What the version numbers mean, the changelog, bumping and tagging |
| [Releasing](releasing.md) | Signing, notarizing and publishing a release, with its Linux packages |
| [Contributing](../CONTRIBUTING.md) | How to propose a change |
| [Roadmap](../ROADMAP.md) | What comes next |
| [Changelog](../CHANGELOG.md) | What changed in each version |
