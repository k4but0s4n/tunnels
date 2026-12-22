# User guide

![The Tunnels panel](images/panel.png)

- [First run](#first-run)
- [The panel](#the-panel)
- [Creating a tunnel](#creating-a-tunnel)
- [The three kinds of forward](#the-three-kinds-of-forward)
- [Jump hosts](#jump-hosts)
- [Keys](#keys)
- [Test connection](#test-connection)
- [Meeting a new server](#meeting-a-new-server)
- [What each status means](#what-each-status-means)
- [Log and history](#log-and-history)
- [Notifications](#notifications)
- [Settings](#settings)

## First run

If you have no tunnels yet, and `~/.ssh/config` lists servers, Tunnels opens
**Welcome to Tunnels**. It shows each `Host`, with one of these badges:

- **Ready**: it has a key.
- **Key has a passphrase**: it has a key, and the key has a passphrase.
- **Jump host**: it goes through another server.
- **Needs a key**: it has no key, so it can't be picked. Tunnels never uses
  passwords.

Tick the servers you want, then press **Continue**. An editor opens for each
one, already filled in, so that you can choose what to forward. **Skip, I'll
start from scratch** opens an empty editor instead. You can come back to this
screen from the panel's **⋯** menu → **Add servers from ~/.ssh/config…**.

Tunnels reads `~/.ssh/config`, but never writes to it.

## The panel

Click the Tunnels icon in the menu bar: a line drawing of a hill with a
tunnel at its foot. A small round badge at its top right tells you the
overall state. Each badge has its own symbol as well as its colour, so you
can read it without relying on colour:

| Badge | Meaning |
| --- | --- |
| Green, with a check | At least one tunnel is up, or ready on demand. |
| Yellow, with circling arrows | Nothing is up yet: a tunnel is connecting or reconnecting. |
| Yellow, with a pause sign | Every tunnel is paused, or held by its Wi-Fi rule. |
| Red, with "!" | A tunnel needs you. Red shows even when others are up. |
| No badge | There are no tunnels yet. |

At the top of the panel is a summary, such as "2 up · 1 reconnecting · 1
needs you", and **Pause all** or **Resume all**.

Each tunnel is a card. A card shows:

- the tunnel's name;
- its route, for example "This Mac :9443 → cloud-01 :9443";
- a status label, such as "Up · 2 h 14 min";
- the kind of tunnel: Forward, Reverse or SOCKS;
- while it is up: **Open**, for a forward that is a web page, and the
  service check's result, if the tunnel has one (see
  [Checking the service](#checking-the-service)).

While a tunnel waits to reconnect, a ring empties as the wait runs out. With
**Reduce motion** turned on, the ring does not move.

**A stopped tunnel opens by itself.** It says why it stopped and what to do.
It also has buttons: **Reconnect**, **Edit…** and **Show log**. When the
problem is the server's identity, the first button is **Check its identity…**
or **What changed…** instead.

**Click a card to open it.** An open card shows:

- every forward, in words. A local forward that is up has **Open ↗**, which
  opens it in your browser, as `https://localhost:PORT` or
  `http://localhost:PORT` (see [Opening in the browser](#opening-in-the-browser)).
- the service check, with **Check now**, if the tunnel has one.
- **Recently**: the last three events.
- A bar of the last 24 hours, with the percentage of time the tunnel was up.
- Buttons: **Reconnect now** (or **Resume**), **Copy command**, **Log** and
  **Edit…**. The **⋯** button holds the rest: **Pause**, **Test
  connection…**, **Show log** and **Remove…**.

Right-click a card for the same actions, plus **Open** and **Copy** the
address of each port on this Mac (for example `https://localhost:9443`).

**Groups.** Give tunnels a **Group** in the editor (Work, Home lab…), or
right-click a card → **Group**. The panel then shows each group with how
many of it are up, **Pause group** or **Resume group**, and a chevron that
folds it shut. Tunnels in no group come last.

**Removing a tunnel** takes it off the list at once; **Undo** (⌘Z) shows at
the bottom of the panel for a few seconds. For 30 days it also stays in the
**⋯** menu → **Recently removed**, where a click puts it back, paused.

**From any app:** **⌃⌥T** opens and closes the panel. Change the keys, or
turn this off, in Settings → General → Keyboard. Shortcuts, Raycast or a
bookmark can use `tunnels://` links: see
[Command line](command-line.md#links-for-shortcuts).

At the bottom of the panel, **New tunnel** (⌘N) opens the editor. The **⋯**
menu holds **New tunnel from an ssh command…**, **Log and history**, **Add servers from ~/.ssh/config…**, **Open
at login**, **Settings…** and **Quit Tunnels**. Quitting closes every tunnel
that Tunnels started.

## Creating a tunnel

![The editor](images/editor.png)

**New tunnel** opens the editor. At the top:

- choose **Forward**, **Reverse** or **SOCKS proxy**;
- a diagram shows where the traffic goes, with a sentence that says it in
  words.

On the right is **Start from a template**:

| Template | What it sets up |
| --- | --- |
| Web app on my server | A forward from port 8080 on this Mac to port 8080 on the server |
| Database | A forward from port 5433 on this Mac to port 5432 on the server (change it to 3306 for MySQL) |
| Private browsing proxy | A SOCKS proxy on this Mac's port 1080 |
| Show my local dev server | A reverse forward from the server's port 8080 to port 3000 on this Mac |

**Already have an ssh command?** Click **Paste ssh command…** at the top of
the editor and paste it, for example:

```
ssh -N -L 9443:localhost:9443 -i ~/.ssh/id_ed25519 me@cloud-01.example.net
```

Tunnels fills in the server, user, port, key, forwards (`-L`, `-R`, `-D`)
and jump host (`-J`). It also reads `-p`, `-l`, `ssh://user@host:port`, and
the matching `-o` options (`User`, `Port`, `IdentityFile`, `ProxyJump`,
`LocalForward`…). It leaves out everything else, such as `-v`, a remote
command or other `-o` options, and says what it left out. If the clipboard
holds an ssh command, it is already in the box. The empty panel and the
**⋯** menu also offer this.

Below the templates is **the exact command Tunnels will run**, which updates
as you type. You can copy it.

Fill in:

- **SSH config:** optional. Pick a `Host` from `~/.ssh/config`, and Tunnels
  fills in the server, port, user, key, jump host and any forwards written
  there. If a setting cannot be carried over, the editor says so.
- **Name:** any name, for example "Cloud web". The `tunnels` command finds
  tunnels by name.
- **Server** and **port:** where to log in. The port is usually 22.
- **User:** the user to log in as.
- **Key file:** the private key, not the `.pub` file. Tunnels stores only its
  path.
- **Forwards:** one or more. **Add another forward** adds more. A forward
  from this Mac also has **In the browser**: how **Open** opens it (see
  [Opening in the browser](#opening-in-the-browser)).
- **Check that the service answers:** optional (see
  [Checking the service](#checking-the-service)).

The editor checks what you type as you go:

- **Server:** "Found cloud-01.example.net", or that it can't be found.
- **Key file:** "Readable · only this key is offered", a note that the key
  has a passphrase, or what is wrong with it.
- **Ports:** if another program already uses a port on this Mac, the editor
  names it ("Port 3000 is already used on this Mac by node") and offers a
  free one nearby, such as **Use 3001**. It does the same if another tunnel
  uses the port.

**Save and start** checks everything once more, then saves the tunnel and
starts it. For a tunnel that already exists, the button is **Save**, and the
tunnel restarts if it was running. Anything wrong is listed in plain words,
and nothing is saved until it is fixed.

## Opening in the browser

A forward from this Mac that is a web page gets an **Open** button on its
card. Tunnels guesses how to open it from the port numbers:

- a port ending in 443 (443, 8443, 9443…) opens as `https://localhost:PORT`;
- database, mail and other ports that are not web pages (5432, 3306, 6379,
  22…) get no **Open** button;
- any other port opens as `http://localhost:PORT`.

If the guess is wrong, change **In the browser** under the forward in the
editor: **https://**, **http://** or **Not a website**.

## Checking the service

"Up" means the SSH connection is up. The service behind it, such as your web
app, can still be down. Turn on **Check that the service answers** in the
editor, and Tunnels checks it through the tunnel:

- **A web page answers:** Tunnels asks for a page, such as
  `https://localhost:9443/` or `/health`. Any answer counts, even a login
  page or "not found". A server error (5xx), no answer within 10 seconds, or
  a closed connection means the service is down. Self-signed certificates are
  accepted, for localhost only.
- **The port answers:** for databases and other services that aren't web
  pages. The connection must open and stay open. When nothing runs on the
  server, ssh closes it at once, and Tunnels says so.

The check runs 2 seconds after the tunnel comes up, then every minute, and
every 20 seconds while the service is down. It connects only to the port on
this Mac, so it never logs in to the server again and never counts toward the
3 logins allowed in 10 minutes.

The card shows **Service answers** in green, or **Service not answering ·
5 min** in orange. Hover over it, or open the card, to read why. Editing the
check, the name or **In the browser** does not restart the tunnel.

## What's on this server

Choose **What's on this server…** in a tunnel's **⋯** menu. Tunnels logs
in once with that tunnel's key and lists the ports listening on the server:
the port, the program when the server says (it only tells about your own
user's programs), Docker containers by name (or start from **⋯ › Forward a
Docker container…**, which opens the forward editor on a container), and whether the port is open
on the server's network or only reachable on the server itself (so a tunnel
is the only way in). **Forward** adds a forward from this Mac to that port,
on the same number when it is free here (ports below 1024 move up by 8000,
so 80 becomes 8080), and the tunnel reconnects to use it.

When the tunnel is connected, the listing goes over its open connection: no
new login, nothing counted. Otherwise it is one ordinary login, so it counts
as one of the 3 logins allowed per server in 10 minutes (10 on your own
network). The command it runs only reads: `ss`
(or `netstat`, or `lsof`) and `docker ps`.

## New ports and Open with

While a tunnel is connected, Tunnels lists its server's ports every 30
seconds over the tunnel's own connection (no new login, nothing counted).
When something new starts listening, such as a dev server on port 3000, the
card shows **New on Cloud: 3000** with the program's name. **Forward** adds a
forward to it; **Ignore** stops offering that port. A forward made from a
Docker container keeps the container's name and follows it if it comes back
on another port. Turn this off in **Settings › Open with**.

Each forward on an open card has a button for the app it opens in, picked
from what listens there:

| Service | Found by | Opens in (default) |
| --- | --- | --- |
| PostgreSQL | `postgres`, port 5432 | TablePlus, else Postico, else `psql` in Terminal |
| MySQL | `mysqld`, port 3306 | TablePlus, else `mysql` in Terminal |
| Redis | `redis-server`, port 6379 | `redis-cli` in Terminal |
| MongoDB | `mongod`, port 27017 | `mongosh` in Terminal |
| Web (HTTP) | anything else that answers HTTP | the browser, at the forward's saved path |
| Anything else | | Copy address |

Change the app per service, or add a rule for a program name or a port, in
**Settings › Open with**. A web forward's path (such as `/d/home`) is set in
the editor next to **In the browser**. From a terminal, `tunnels open NAME
[PORT]` runs `psql`, `redis-cli`… right there, or opens the address.

## Traffic on each card

A connected tunnel's card shows the connections open through its forwards
and how fast data goes each way: **↓** is coming down from the server to
this computer, **↑** is going up. The line next to it is the last minute.
On an open card, each forward says how many connections it has ("2 open")
or "idle".

Tunnels reads these every 2 seconds from the system's counters for ssh's
own sockets (`nettop` on a Mac, `ss` on Linux). Nothing is relayed through
Tunnels to count it, and nothing is kept: the numbers are gone when the
tunnel stops. Remote forwards (a port on the server pointing here) aren't
counted.

## Terminal

**Terminal** at the top of the panel opens the terminal window, and
**⌃⌥K** opens its Quick connect from any app. Each tunnel's card has
**Shell** (over the tunnel's own connection when it's up, so no new login)
and **Files**; under the tunnels, **Open shells** lists the hosts with a tab still
connected, one click each; point at **Connected** and it turns into
**Disconnect**, which closes that host's tabs (recent hosts are in ⌘K and the Dock menu). While the terminal is open, Tunnels
is in the Dock and ⌘Tab, and right-clicking its Dock icon lists your shells. On the left are your servers: those of your
tunnels by group, then hosts that are only in `~/.ssh/config`, recent ones
first. Click one to open a tab; right-click for a split. **⌘K** (Quick
connect) finds a host, a snippet, or a new `user@host` by typing: ↵ opens,
⌘↵ opens a split.

Each tab uses the same rules as a tunnel: one key, the server's identity
checked, no password tries. When a tunnel to the same server is up, the tab
goes over its connection and no new login is counted; otherwise it is one
login, and the 3-in-10-minutes limit applies (a fourth tab waits). A new
host typed in Quick connect first shows its identity to check, then opens
the host editor filled in.

**+** (next to the search field) saves a host with every option, in a
panel on the right: the address (or paste an ssh command such as
`ssh -J bastion deploy@db -p 2222`), a label, group and tags, and how to log
in: **Key**, **Password**, **Agent** (1Password, Secretive…) or **Security
key**. A password is kept in your Mac's Keychain, for terminal hosts only;
tunnels never use one. Each password login gets one try and counts toward
the limit, and **Set up a key** switches the host to a key: Tunnels logs in
once with the password, adds the key to `~/.ssh/authorized_keys` (keeping the
others), checks the key with a fresh login, then forgets the password. The
rows below set jump hosts or a proxy (SOCKS5, HTTP or your own command),
agent forwarding (off, with a warning), a snippet typed once the shell is
up, tmux or zellij sessions, environment variables, the theme and font for
this host only (a red one for production, say), keep alive, what Backspace
sends, and the charset. Right-click a host to edit, duplicate or delete it,
or to save a tunnel's server or a `~/.ssh/config` host as one.

The rail on the left switches between **Hosts**, **Keys**, **Snippets** and
**Known** hosts (⌘1 to ⌘4), and **Files** opens the current tab's files.
Tabs sit in the title bar. The strip on the right of the terminal has
**Files**, **Snippets**, **Ports** (what's listening on a tunnel's server),
**Split**, **Find** and **Info** (how this tab is connected). **Split** shows
a second terminal on the same server; it turns blue and reads **Unsplit**
while on, and pressing it again closes the second terminal. Drag the divider
to resize (each side keeps at least a few columns) or double-click it to
even them out; exiting the second shell closes the split. Clicking a host
shows its settings; they close by themselves once it connects. **Keys** lists the keys in `~/.ssh` with
their fingerprint, public key (**Copy public key**, **Install on a
server…**) and what uses each one; **Generate key** makes an ed25519 key (or
one on a security key). **Identities** are a user and a way to log in shared
by several hosts: change one and they all follow. **Known hosts** lists
`~/.ssh/known_hosts` with fingerprints, flags a server whose identity
changed, and can forget one.

When a dev server starts in a tab ("Local: http://localhost:3000"), the tab
offers **Forward and open**: Tunnels adds the forward to that server's tunnel
and opens it. **Sessions** (under the hosts) makes each tab join the tmux or
zellij session "tunnels" on the server (when it is there, else a plain
shell), so a closed tab loses nothing. A tab whose connection dropped
because the Mac slept or changed Wi-Fi opens again by itself when the
network is back (twice at most, and within the login limit); a shell you
exited stays closed.
**Files** (on the rail or the right strip) browses the server's folders over the
tab's own connection, so it costs no login. Upload with **Upload…** or by
dropping files from Finder; **Download** saves one here. **Open in editor**
opens a copy in VS Code (or Cursor, Zed, Sublime Text, else the default
app); every save goes back to the server, and if the server's copy changed
since you opened it, Tunnels asks before replacing it.
**Snippets** are saved commands; one that looks risky (`sudo`, `rm`,
`reboot`…) asks before it runs. A project's `.tunnels.toml` can add its own
(see [Project tunnels](projects.md#terminal-snippets)); those always ask. **Find** (⌘F) searches the terminal and its scrollback. The gear at the bottom of the rail picks the
theme (Tunnels, One Dark, Solarized Dark and Light, Light), the font (any
fixed-width font installed) and its size, for every tab. The terminal is
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).

## Shortcuts and widgets

**Shortcuts** (macOS 14 or later) lists Tunnels' own actions: **Start
Tunnel**, **Pause Tunnel**, **Reconnect Tunnel**, **Get Tunnel Status**,
**Get Share Link**, **Share a Port** (an hour through the free relay; it
gives back the public address), **Pause All Tunnels** and **Resume All
Tunnels**. Pick the tunnel from the list in each action. They go through the
same rules as the panel, so the login limit still applies. The older
`tunnels://` links keep working too.

**Widgets**: right-click the desktop › **Edit Widgets…** › Tunnels. Each
has its own name and description:

- **Tunnels at a glance** (small): a ring with how many tunnels are up, the
  last hour of traffic, and the speed down and up.
- **Tunnels list** (medium): three tunnels with their traffic and a button
  each (**Open**, **Pause**, **Resume**, **Reconnect**, **Copy**).
- **Tunnels dashboard** (large): counts, an hour of traffic for all tunnels,
  four tunnels with what they connect and their connections, and **Quick
  share**, **Terminal** and **Pause all**.
- **Tunnels overview** (extra large): all that, plus your shares, open
  shells and what happened lately.
- **Shared**: your share's address as a QR code, its requests so far, the
  time left, and **Copy**.
- **One tunnel**: pick it in **Edit Widget**. Its traffic, connections, and
  **Open** (in its app, such as psql) and **Shell**.

Every row has a symbol (✓ up, ↗ shared, ❙❙ paused, ! failed) as well as its
colour. The widgets only read what the app writes for them; they never
connect to anything. Builds signed by a developer account have them; a build you make
yourself without one shows only a placeholder.

## Editing a forward

The pencil next to a forward opens its editor:

- **Reach**: a port on the server (or on a host it can reach), a Docker
  container from the list Tunnels reads from the server, or a Unix socket on
  the server, such as `/var/run/docker.sock` or
  `/var/run/postgresql/.s.PGSQL.5432`. A forward to a container follows it
  by name when it restarts on another port.
- **Label**: the name on the card, such as "Grafana".
- **Open on this Mac at**: `grafana.localhost` instead of `localhost:8081`.
  Browsers send every `.localhost` name to this computer. On a Mac, Tunnels
  also answers on port 80 of this computer only, and passes each request to
  the forward with that name, so no port is needed. Where port 80 can't be
  used (most Linux systems), the name opens with its port. An https forward
  always opens with its port.
- **Open at path**: the page **Open** goes to.
- **Through jump hosts**: every hop between this computer and the server,
  in order. Each hop has its own key, offered alone like any other, and
  counts toward its own limit of 3 logins in 10 minutes.

## Sharing a port

**Share a port from this Mac…** in a tunnel's **⋯** menu gives a port on
this Mac a public address, such as `https://share.example.net`, through
that tunnel's server: your own, so no account and no one else's relay. The
share shows on its own card with the address, a Copy button, a QR code and
when it stops. See [Sharing](sharing.md) for the server side.

## When it connects

Two settings in the editor, under **When it connects**, decide when a tunnel
logs in at all.

**Only while something uses it** (on demand). Tunnels holds the tunnel's
ports on this Mac itself and starts ssh when an app first connects to one.
The first connection waits the second or two the login takes; after that
everything goes straight through. With no connection open for the minutes
you chose (10 by default), ssh stops and the tunnel shows **Ready · connects
when used** again. While it is up, the card says how many connections are
open. Each start is one login, so the limit of 3 logins per server in 10
minutes still holds. It needs a forward or a SOCKS proxy on this Mac (a
reverse forward has nothing to wait for here), and it can't be used with
**Check that the service answers**, which would keep it connected all the
time.

**Depends on the Wi-Fi network.** Choose **Only on these networks** (say,
home and the studio) or **Not on these networks** (say, a café, or the office
where you don't need it). **Add "…"** adds the network this Mac is on now,
**Saved networks** lists the ones this Mac has joined before, and you can
also type a name.
On any other network the tunnel shows **Held on this network** and nothing
logs in; it starts by itself when you join an allowed one. With no Wi-Fi, or
when the name can't be read, this Mac counts as on none of the networks
listed.

macOS treats the Wi-Fi name as location, so the first time a tunnel has a
network rule, macOS asks to allow Location Services for Tunnels. Tunnels
reads only the network's name, never where you are. If you say no, allow it
later with **Open Settings** in the editor (System Settings › Privacy &
Security › Location Services).

## The three kinds of forward

One tunnel is one SSH connection, and it can carry several forwards.

| Kind | ssh option | What it does | Example |
| --- | --- | --- | --- |
| **Forward** | `-L` | A port on this Mac leads to a port that the server can reach. | Open `localhost:9443` on the Mac to reach the server's web admin on its port 9443. |
| **Reverse** | `-R` | A port on the server leads back to a port that this Mac can reach. | Let the server reach a development web server on your Mac's port 3000. |
| **SOCKS proxy** | `-D` | A port on this Mac acts as a SOCKS proxy, and the traffic leaves from the server. | Set a browser's SOCKS proxy to `localhost:1080`. |

For a forward, the target is as the **server** sees it: `localhost` means the
server itself. For a reverse forward, the target is as **this Mac** sees it.

**Reverse forwards and other addresses.** A reverse forward normally listens
on the server's `localhost` only. You can type another address under
**Server listens on**, but it only works if the server's SSH settings contain
`GatewayPorts`. Without that setting, the server quietly uses `localhost`
instead. With it, anyone who can reach the server can reach that port. The
editor warns you about this.

## Jump hosts

Turn on **Go through a jump host** when the server can only be reached
through another server (`ProxyJump`). Give the jump host its own address,
port, user and key.

Tunnels connects to the jump host with the same strict rules. The jump host
also has its own
[login limit](staying-unbanned.md#at-most-3-logins-per-server-in-any-10-minutes),
so each start of the tunnel counts as one login on the jump host and one on
the server.

## Keys

Tunnels offers each server **only the key you chose**. It never tries other
keys from the agent or from `~/.ssh`, and it never tries a password.

If the key has a passphrase, unlock it once into the macOS Keychain:

```bash
ssh-add --apple-use-keychain ~/.ssh/your_key
```

Before connecting, Tunnels checks that the key is unlocked. If it isn't, the
tunnel stops and tells you to run that command, and no login attempt is used.
**Settings → Keys** lists every key your tunnels use, with its state.

### Keys in 1Password, Secretive or on a YubiKey

If your key lives in an app that acts as an **ssh agent** (the private key
never leaves it), choose **Key → From an ssh agent** in the editor:

1. **Agent:** Tunnels lists the agents it finds on this Mac: **1Password**,
   **Secretive** (keys in the Secure Enclave) and **yubikey-agent**. For
   another agent, choose **Another agent** and enter its socket path (the
   `IdentityAgent` or `SSH_AUTH_SOCK` value it tells you to use).
2. **Agent key:** pick the key from the list the agent offers. The list shows
   each key's name (its comment) and type.

The anti-ban rule still holds: Tunnels writes that key's *public* half to a
file and tells ssh to offer **only** it, so the server never sees the other
keys in the agent. Before each connection Tunnels asks the agent whether it
offers that key right now. If the app is closed, locked, or the key was
removed, the tunnel stops with a message and no login is spent. The agent may
ask you to approve a login (1Password and Secretive can ask each time;
a YubiKey may want a touch).

Tunnels stores the agent's socket path and the public key, never anything
secret. A `Host` in `~/.ssh/config` with `IdentityAgent` and an
`IdentityFile` that points at a `.pub` file (the usual 1Password and
Secretive setup) is imported this way, and so is a pasted command with
`-o IdentityAgent=…`. A jump host still uses a key file.

## Test connection

![Test connection](images/test.png)

**Test connection** in the editor, or **Test connection…** on a card, runs
the steps in order and stops at the first one that fails:

1. **Find the server:** looks up the name on this Mac.
2. **Connect:** reaches the server, or goes through the jump host.
3. **Check the server's identity:** compares the server's key with
   `~/.ssh/known_hosts`.
4. **Log in with your key:** one login, with `ssh -o BatchMode=yes … true`.

A step that fails says what happened. Under it, **What to check** lists what
to look at. For a refused key, for example, it asks whether the user name is
right and whether the key is in the server's `authorized_keys`, and it offers
**Copy the public key**. Steps after the failure show "Not reached".

The test sends **at most one login**. It sends none when the result is
already known: if this Mac doesn't know the server's identity yet, or if the
key is locked. At the bottom, the test shows how many of the 3 logins allowed
every 10 minutes are left. **Show ssh output** shows ssh's own words.

## Meeting a new server

![A changed server identity](images/trust.png)

**A server this Mac has never seen.** ssh refuses to connect to a server
whose identity (host key) it doesn't know, so Tunnels offers **Check its
identity…**:

- It asks the server for its key and shows the fingerprint, in groups of four
  so that it is easy to compare.
- It shows the command that prints the fingerprint on the server itself:
  `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.
- If the two match, press **It matches: trust cloud-02**. The key is added to
  `~/.ssh/known_hosts`, as ssh would add it, and the stopped tunnels to that
  server reconnect.

Asking for the key counts as one of the 3 logins allowed every 10 minutes.
For a server behind a jump host, Tunnels can't ask for the key directly.
Instead, it shows the `ssh` command to run once in Terminal.

**A server whose identity changed.** Tunnels shows both fingerprints: the
one this Mac knows, and the one the server sends now. It explains that this
happens when a server is reinstalled, or when someone is intercepting the
connection. **Tunnels never accepts a changed key for you.** Once you have
checked with whoever runs the server, run the `ssh-keygen -R …` command it
gives, then check the new identity.

## What each status means

| Status | Shape | Meaning |
| --- | --- | --- |
| **Up · 2 h** | check mark | Connected, and every forward is listening. |
| **Connecting…** | circling arrows | ssh has started and is logging in. |
| **Reconnecting in 40 s** | emptying ring | The connection dropped. Tunnels tries again after the [wait](staying-unbanned.md#reconnecting). |
| **Waiting 6 min · login limit** | hourglass | This server has had 3 logins in the last 10 minutes. Tunnels holds back until the oldest of them is more than 10 minutes old. |
| **Waiting for the network** | crossed-out Wi-Fi | The Mac is offline or asleep. Tunnels tries again as soon as the network is back. |
| **Ready · connects when used** | bolt circle | An on-demand tunnel, waiting for an app to connect. Nothing is wrong. |
| **Held on this network** | Wi-Fi circle | Its network rule doesn't allow this network. It starts when you join one that is. |
| **Paused** | pause circle | You paused it. |
| **Stopped** | warning triangle | Stopped for good until you act. The card says why. See [Troubleshooting](troubleshooting.md). |

## Log and history

**Log**, or **Log and history** in the **⋯** menu, opens a window with every
tunnel in a sidebar. For the selected tunnel it shows:

- **Last 24 hours:** a bar that is green while the tunnel was up, red while
  it was down and grey while it was paused. It is faint where Tunnels was not
  running. Next to it is a summary, such as "96% up · 3 drops · longest
  7 min". The history is kept in `history.json`, so it survives a restart.
- **What happened:** the events, newest first, in plain words: Started,
  Connected, Dropped, Back up, Waiting, Paused, Resumed, Stopped, and "The
  server refused the key".
- **ssh output · last 500 lines:** what `ssh` printed. **Search the output**
  filters the lines, **Copy** copies them, and **Save as…** writes them to a
  file. Check the output before you share it: it names your servers and
  users.

## Notifications

Tunnels notifies you only when it matters:

- **A tunnel stopped for good**, for example because the server refused the
  key twice. The notification has **Reconnect** and **Show log** buttons.
- **A tunnel is back** after being down for more than 5 minutes.

Short drops that fix themselves never notify. When several tunnels stop at
once, you get one notification for all of them. You can turn each kind of
notification off in **Settings → General**.

## Settings

**General**

| Setting | What it does |
| --- | --- |
| **Open at login** | Starts Tunnels when you log in. |
| **Updates** | **Check for updates automatically**, **Tell me when an update is available** (a quiet row at the top of the panel, an **Install update X…** item in the **⋯** menu and one notification per new version; on by default) and **Check Now**. Tunnels asks the first time whether to check by itself. Updates are signed; Tunnels verifies the signature before installing. **Check for Updates…** is also in the panel's **⋯** menu. |
| **Tell me when a tunnel stops for good** | Turns that notification on or off. |
| **Tell me when it's back after a long drop** | Turns that notification on or off. |
| **Command line** | **Install** puts the `tunnels` command in `~/.local/bin`, with no administrator password. **Uninstall** removes it. |
| **Import… / Export…** | Loads or saves the tunnel list as a file, with key paths but never the keys. See [Files](files.md#import-and-export). |
| **Show in Finder** | Shows `tunnels.json` in Finder. |
| **Troubleshooting → Copy** | Copies a diagnostics report for a bug report: versions, each tunnel's setup and state, recent events and ssh's last lines. With **Include tunnel, server and user names** off (the default), names, IP addresses, key paths, key fingerprints and your home folder are replaced, so the report is safe to post. It never contains keys or passphrases. Also in the panel's **⋯** menu (names hidden). |

**Keys:** every key your tunnels use, and whether each is ready, has a
passphrase that is unlocked, or still needs unlocking. Agent keys show
whether the agent offers them right now.

**About:** the version, and links to releases, the documentation and the
issue tracker.
