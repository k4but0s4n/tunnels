# Tunnels documentation

Tunnels is a small macOS menu bar app. It keeps your SSH tunnels up without
ever getting your address banned by a server.

## For people who use Tunnels

| Page | What it covers |
| --- | --- |
| [Installing](installing.md) | System requirements, installing, the `tunnels` command, updating and removing |
| [Tunnels on Linux](linux.md) | Installing on Linux, the Omarchy bar panel, `tunnels ui`, the service and the ssh agent |
| [User guide](user-guide.md) | The menu, creating and editing tunnels, the three kinds of forward, jump hosts, keys, the log, notifications and settings |
| [How Tunnels keeps you from being banned](staying-unbanned.md) | The exact ssh command, the login limits, reconnect timing and host keys |
| [Command line](command-line.md) | `tunnels list`, `pause`, `resume`, `reconnect` and `--version` |
| [Files and settings](files.md) | Where Tunnels keeps its files, the `tunnels.json` format, import and export |
| [Troubleshooting](troubleshooting.md) | Every message Tunnels can show, what it means, and what to do |
| [Privacy and security](privacy-and-security.md) | What Tunnels stores, what it never touches, and how to report a problem |

## For people who work on Tunnels

| Page | What it covers |
| --- | --- |
| [Building and testing](building.md) | Building from source, running the tests, the real-sshd tests |
| [Architecture](architecture.md) | How the code is laid out and how a tunnel is supervised |
| [Versioning](versioning.md) | What the version numbers mean, the changelog, bumping and tagging |
| [Releasing](releasing.md) | Signing, notarizing and publishing a release |
| [Contributing](../CONTRIBUTING.md) | How to propose a change |
| [Roadmap](../ROADMAP.md) | What comes next |
| [Changelog](../CHANGELOG.md) | What changed in each version |
