# Command line

On Linux, `tunnels` is installed with Tunnels itself and has more commands:
see [Tunnels on Linux](linux.md#in-a-terminal-any-desktop). This page is
about the Mac.

The Mac app contains a `tunnels` command. Install it from **Settings ›
Advanced**, which links it into `~/.local/bin`. To install it
for every user instead:

```bash
sudo ln -sf /Applications/Tunnels.app/Contents/Helpers/tunnels /usr/local/bin/tunnels
```

## Commands

```
tunnels list             Show each tunnel and its state, under its group
tunnels status --json    The same, as JSON
tunnels pause NAME       Pause a tunnel (@GROUP: every tunnel in a group)
tunnels resume NAME      Resume a tunnel (@GROUP: a whole group)
tunnels reconnect NAME   Reconnect now (app must be running)
tunnels group NAME GROUP Put a tunnel in a group (--none: no group)
tunnels on-demand NAME MIN  Connect only when used; stop after MIN unused (off: always on)
tunnels networks NAME only|not WIFI[, WIFI…]  Run only on, or never on, these Wi-Fi networks (any: everywhere)
tunnels wifi             Show the Wi-Fi network's name as Tunnels reads it
tunnels ports NAME       What listens on the tunnel's server (no login if it is up; --json)
tunnels forward NAME PORT [LOCAL]  Add a forward to PORT on the server
tunnels ignore NAME PORT Stop offering a new port on the server
tunnels open NAME [PORT] Open a forward in its app (psql, redis-cli, the browser…)
tunnels ssh NAME [--tmux|--zellij]  A shell on the tunnel's server, over its own login
tunnels test NAME        One test login (counts toward the limit)
tunnels share-check NAME What the server allows for sharing (no login if it is up)
tunnels share NAME PORT --url URL | --direct [--for 2h]  Share a port at a public address
tunnels share --relay PORT [--for 2h]  Share a port through a free relay
tunnels requests NAME    Requests that reached a share
tunnels servers          Dev servers listening on this Mac
tunnels run [--] COMMAND Start this project's tunnels, then run the command
tunnels up | down        Start or pause this project's tunnels
tunnels project          Review this project's .tunnels.toml and add its tunnels
tunnels hook SHELL       Lines for bash, zsh or fish that start a project's tunnels in its folder
tunnels explain NAME     Why it doesn't work, from the AI you connected (--show: only print what would be sent)
tunnels mcp              The server for AI agents
tunnels agents           Questions from AI agents (allow, always or deny ID; forget). On a Mac, yes comes from the window
tunnels connect devices  The computers you use from here, which connect to this one
tunnels connect pair     Let another computer use services on this one; tunnels connect help lists the rest
tunnels connect invite   On Linux: use another computer from here (on a Mac, in the window under Connect)
tunnels vpn              Services on a network behind an OpenVPN firewall; tunnels vpn help lists the rest
tunnels log NAME [-f]    History and ssh output
tunnels diagnostics      A report for a bug report, names hidden
tunnels remove NAME      Remove a tunnel; it is kept for 30 days
tunnels removed          Tunnels removed in the last 30 days
tunnels restore NAME     Put a removed tunnel back, paused
tunnels completion SHELL Shell completion for bash, zsh or fish
tunnels update           Install the latest version (Linux; --check only looks)
tunnels --version        Show the version
tunnels --help           Show this list
```

`tunnels --help` shows them all, with a few more for Linux. See also
[Project tunnels](projects.md), [Sharing](sharing.md),
[AI in Tunnels](ai.md) and [AI agents](agents.md).

`NAME` is the tunnel's name, in any case, or a unique start of it. A name
with spaces can be typed as is or in quotes: `tunnels pause Cloud web`.
`@GROUP` works the same way for a group: `tunnels pause @work`.

### Shell completion

```bash
eval "$(tunnels completion zsh)"     # in ~/.zshrc  (bash: ~/.bashrc)
tunnels completion fish > ~/.config/fish/completions/tunnels.fish
```

### Links, for Shortcuts

The Mac app and the Linux window open `tunnels://` links, so Shortcuts (**Open URLs**), Raycast,
Alfred or a bookmark can drive it without a terminal:

```
tunnels://pause/Cloud%20web      tunnels://resume/@Work
tunnels://toggle/NAME            tunnels://reconnect/NAME
tunnels://pause-all              tunnels://resume-all
tunnels://open                   opens the menu
tunnels://copy-link/NAME         copies a share's public address
tunnels://open-forward/NAME      opens the first forward in its app
tunnels://shell/NAME             opens a session on its server
tunnels://terminal               opens Terminal in the window
tunnels://quick-share            opens Quick share
tunnels://networks               opens Connect › Networks (Mac)
tunnels://servers                opens Servers (Mac)
```

The Shortcuts app also has Tunnels' own actions (Start Tunnel, Share a
Port…): see the [user guide](user-guide.md#shortcuts-and-widgets).

On Linux, `tunnels://open` shows the window, and `open-forward` opens the
forward's web page.

They go through the same rules as the command, login limit included.

### `tunnels list`

```
$ tunnels list
Cloud web  Up for 2 h
           deploy@server.example.com: Forward local port 9443 to the server's port 9443
Home NAS   Paused
           me@nas.local: SOCKS proxy on local port 1080, through the server
```

### `tunnels explain`

Asks the AI you connected in **Settings › AI** why a tunnel doesn't work, and
prints the cause, the log line that shows it and what to try. It changes
nothing. To see what would be sent, without sending it:

```bash
tunnels explain "Cloud web" --show
```

See [AI in Tunnels](ai.md#explain-a-problem).

### Networks

`tunnels vpn` reaches a [network behind a firewall](networks.md) through its OpenVPN server.

| Command | What it does |
| --- | --- |
| `tunnels vpn [--json]` | Your networks and their services |
| `tunnels vpn add NAME FILE` | Adds one from a profile (`.ovpn`) |
| `tunnels vpn add NAME --server HOST[:PORT] …` | Adds one without a profile: `--tcp`, `--ca`, `--p12`, or `--cert` with `--key`, `--tls-crypt` or `--tls-auth`. Without `--ca` you compare the server's fingerprint yourself |
| `tunnels vpn service NAME SERVICE=ADDRESS [--port LOCAL]` | Opens a service there on `127.0.0.1` here |
| `tunnels vpn edit-service`, `remove-service` | Changes or removes one |
| `tunnels vpn connect NAME [--user USER] [--keep-password]` | Connects. It asks for the password, and keeps it only when you say so |
| `tunnels vpn disconnect NAME` | Disconnects |
| `tunnels vpn whole NAME on\|off` | Mac: lets every program reach every address there |
| `tunnels vpn route NAME …` | Mac: `--split` or `--full`, `--networks`, `--dns usual\|server\|ADDRESS`, `--dns-for DOMAIN`, `--by-itself on`, `--block on\|off` |
| `tunnels vpn pause NAME`, `protect NAME` | Mac: while a full tunnel is away, lets everything out for 5 minutes, and ends that |
| `tunnels vpn here NAME yes\|no` | Mac: whether you are at that network, when the one you are on has the same addresses |
| `tunnels vpn log NAME` | What OpenVPN said |
| `tunnels vpn rename`, `remove`, `forget-password` | The rest |

A Check Point SASE tenant has no command: it is only in the Mac app.

### When the app is not running

The command talks to the running app over a local socket. When the app is
not running, it works on the saved list instead:

| Command | With the app running | With the app closed |
| --- | --- | --- |
| `list` | Live status | The saved list, marked "(Tunnels is not running; showing the saved list.)" Each tunnel shows "Paused" or "Will start with the app". |
| `pause` | Pauses at once | Marks it paused, so it stays paused when Tunnels starts. |
| `resume` | Starts at once | Marks it to start when Tunnels starts. |
| `reconnect` | Reconnects at once, within the login limit | Fails with "Tunnels is not running. Open the app to connect." |

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Done. |
| 1 | The command failed. For example, no tunnel matched the name, or a reconnect was asked for while the app was closed. The reason is printed to standard error. |
| 2 | Wrong usage. The help text is printed. |

## Scripting

The command is safe to use in scripts and in Shortcuts ("Run Shell Script").
For example, to pause a tunnel while on a metered connection:

```bash
tunnels pause "Home NAS" && echo paused
```

The socket protocol is described in [Files](files.md#the-control-socket).
