# User guide

- [The menu](#the-menu)
- [Creating a tunnel](#creating-a-tunnel)
- [The three kinds of forward](#the-three-kinds-of-forward)
- [Jump hosts](#jump-hosts)
- [Keys](#keys)
- [Test connection](#test-connection)
- [What each status means](#what-each-status-means)
- [The log](#the-log)
- [Notifications](#notifications)
- [Settings](#settings)

## The menu

Click the Tunnels icon in the menu bar. The icon itself shows whether all
tunnels are up, some are reconnecting, some have failed, or all are paused.

Each tunnel is listed with a status dot, its name and a short status line,
such as "Up for 2 h" or "Reconnecting in 40 s". Its submenu first describes
each forward in words ("Forward local port 9443 to the server's port 9443")
and, when the tunnel is not up, its last problem. Then come:

| Item | What it does |
| --- | --- |
| **Pause** / **Resume** | Stops the tunnel or starts it again. Tunnels remembers this when it quits and starts again. |
| **Reconnect now** | Starts a new connection at once. This still counts toward the [login limit](staying-unbanned.md#at-most-3-logins-per-server-in-any-10-minutes). |
| **Edit…** | Opens the editor. If you save a change to a running tunnel, the tunnel restarts. |
| **Copy the command** | Copies the exact `ssh` command Tunnels runs for this tunnel. |
| **Show log** | Opens [the log](#the-log). |
| **Remove…** | Asks first, then stops the tunnel and deletes it from the list. |

Below the list are **New tunnel…**, **Pause all** and **Resume all**, **Open
at login**, **Settings…** and **Quit Tunnels**. Quitting closes every tunnel
that Tunnels started.

## Creating a tunnel

Choose **New tunnel…**. Fill in:

- **Name:** any name you like, for example "Cloud web". The `tunnels` command
  finds tunnels by name.
- **From ~/.ssh/config:** optional. Pick a `Host` and Tunnels fills in the
  server, port, user, key, jump host and any forwards written there. Tunnels
  reads that file, but never writes to it, and it does not pass it to `ssh`.
  If a setting cannot be carried over, the editor tells you.
- **Server, Port, User:** where to log in. The port is usually 22.
- **Key:** the private key file (not the `.pub` file). Tunnels stores only
  its path.
- **Forwards:** one or more. See below.
- **Go through a jump host:** optional. See below.

When you save, Tunnels checks:

- every port is between 1 and 65535;
- no local port is used twice, by another tunnel, or by another program;
- the key file exists and is readable, and is the private half of the key;
- the server name (and the jump host's name) can be found.

Anything wrong is listed in plain words, and nothing is saved until it is
fixed.

## The three kinds of forward

One tunnel is one SSH connection, and it can carry several forwards.

| In the editor | ssh option | What it does | Example |
| --- | --- | --- | --- |
| **Local port to the server** | `-L` | A port on this Mac leads to a port that the server can reach. | Open `localhost:9443` on the Mac and reach the server's web admin on its port 9443. |
| **Server port back to this Mac** | `-R` | A port on the server leads back to a port this Mac can reach. | Let the server reach a development web server on your Mac's port 3000. |
| **SOCKS proxy** | `-D` | A port on this Mac acts as a SOCKS proxy, and traffic leaves from the server. | Set a browser's SOCKS proxy to `localhost:1080`. |

For a local forward, the target is as the **server** sees it: `localhost`
means the server itself. For a reverse forward, the target is as **this
Mac** sees it.

**Reverse forwards and other addresses.** A reverse forward normally listens
on the server's `localhost` only. You can type another address under
**Server listens on**, but it only works if the server's SSH settings
contain `GatewayPorts`. Without that setting, the server quietly uses
`localhost`. With it, anyone who can reach the server can reach that port.
The editor warns you about this.

## Jump hosts

Turn on **Go through a jump host** when the server can only be reached
through another server (`ProxyJump`). Give the jump host its own address,
port, user and key.

Tunnels connects to the jump host with the same strict rules: one key only,
no config file, and host-key checking on. The jump host has its own
[login limit](staying-unbanned.md#at-most-3-logins-per-server-in-any-10-minutes),
so each start of the tunnel is one login on the jump host and one on the
server.

## Keys

Tunnels offers each server **only the key you chose**. It never tries other
keys from the agent or from `~/.ssh`, and never tries a password. That is
what keeps a server's fail2ban from counting extra failures against you.

If the key has a passphrase, unlock it once into the macOS Keychain:

```bash
ssh-add --apple-use-keychain ~/.ssh/your_key
```

Before connecting, Tunnels checks whether the key has a passphrase and, if
so, whether the agent or the Keychain has it unlocked. If not, the tunnel
stops with a message telling you to run that command. That check costs no
login attempt.

## Test connection

**Test connection** in the editor runs one login with
`ssh -o BatchMode=yes … true` and reports the result in plain words, for
example "Logged in to server.example.com as deploy with id_ed25519." It
first runs the same key check as a real start. It also counts toward the
login limit like any other login: if the server has already had 3 logins in
the last 10 minutes, the test does not run and says how long to wait.

## What each status means

| Status | Meaning |
| --- | --- |
| **Up for 2 h** | Connected, and every forward is listening. |
| **Connecting…** | ssh has started and is logging in. |
| **Reconnecting in 40 s** | The connection dropped. Tunnels will try again after the [wait](staying-unbanned.md#reconnecting). |
| **Waiting 6 min (login limit)** | This server has had 3 logins in the last 10 minutes. Tunnels holds back until one of them is older than 10 minutes. |
| **Waiting for the network** | The Mac is offline or asleep. Tunnels tries again as soon as the network is back. |
| **Paused** | You paused it. |
| **Failed: …** | Stopped for good until you act. The rest of the line says why. See [Troubleshooting](troubleshooting.md). |

## The log

**Show log** opens a window for the tunnel. At the top are its status and,
if there is one, its last problem in full. Below that are:

- **Events**, newest first, each with a time: Started, Connected, Dropped,
  Refused by the server, Waiting, Reconnected, Paused, Resumed and Stopped.
- **ssh output**: the last 500 lines that `ssh` printed (at `VERBOSE`
  level).

**Copy log** copies the ssh output, ready to paste into a bug report. Check
it before you share it: it contains server names and user names.

## Notifications

Tunnels sends a notification only in two cases:

- a tunnel stops for good (for example, the server refused the key twice);
- a tunnel comes back after being down for more than 5 minutes.

Short drops that fix themselves stay quiet.

## Settings

| Setting | What it does |
| --- | --- |
| **Open at login** | Starts Tunnels when you log in. |
| **Import…** / **Export…** | Loads or saves the tunnel list as a JSON file. See [Files](files.md#import-and-export). |
| **Show in Finder** | Shows `tunnels.json` in Finder. |
| **Keys with a passphrase** | The `ssh-add` command to copy. |
| **Command line** | The command that installs the `tunnels` tool. |

The version of Tunnels is shown at the bottom of Settings.
