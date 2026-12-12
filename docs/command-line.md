# Command line

On Linux, `tunnels` is installed with Tunnels itself and has more commands:
see [Tunnels on Linux](linux.md#in-a-terminal-any-desktop). This page is
about the Mac.

The Mac app contains a `tunnels` command. Install it from **Settings → General →
Command line → Install**, which links it into `~/.local/bin`. To install it
for every user instead:

```bash
sudo ln -sf /Applications/Tunnels.app/Contents/Helpers/tunnels /usr/local/bin/tunnels
```

## Commands

```
tunnels list             Show each tunnel and its state
tunnels pause NAME       Pause a tunnel
tunnels resume NAME      Resume a tunnel
tunnels reconnect NAME   Reconnect now (app must be running)
tunnels update           Install the latest version (Linux; --check only looks)
tunnels --version        Show the version
tunnels --help           Show this list
```

`NAME` is the tunnel's name, in any case, or a unique start of it. A name
with spaces can be typed as is or in quotes: `tunnels pause Cloud web`.

### `tunnels list`

```
$ tunnels list
Cloud web  Up for 2 h
           deploy@server.example.com: Forward local port 9443 to the server's port 9443
Home NAS   Paused
           me@nas.local: SOCKS proxy on local port 1080, through the server
```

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
