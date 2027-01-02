# User guide

![The Tunnels window](images/window.png)

**New in 5.3 and 5.4:** [networks behind a firewall](networks.md), through their own OpenVPN server,
and on the Mac [the whole network](networks.md#the-whole-network) as a split or a full tunnel, with your
traffic as a graph · [Check Point SASE](sase.md), on the Mac · [widgets](#shortcuts-and-widgets) for networks and
servers.

**New in 5.0, on the Mac:** [how your servers are](#servers), with their
[containers](#containers) and [Proxmox and ESXi](#proxmox-and-esxi) · [workspaces](#workspaces) ·
[one command on several servers](#run-on-several-servers) ·
[replacing a key everywhere](#replace-a-key-everywhere) ·
[more than one way in](#more-than-one-way-in) ·
[the same setup on all your computers](#the-same-setup-on-all-your-computers) ·
[picking up where you left off](#pick-up-where-you-left-off).

- [First run](#first-run)
- [The window](#the-window)
- [The menu](#the-menu)
- [Find anything](#find-anything)
- [Creating a tunnel](#creating-a-tunnel)
- [The three kinds of forward](#the-three-kinds-of-forward)
- [Editing a forward](#editing-a-forward)
- [Jump hosts](#jump-hosts)
- [More than one way in](#more-than-one-way-in)
- [Keys](#keys)
  - [Replace a key everywhere](#replace-a-key-everywhere)
- [Test connection](#test-connection)
- [Meeting a new server](#meeting-a-new-server)
- [When it connects](#when-it-connects)
- [Checking the service](#checking-the-service)
- [Opening in the browser](#opening-in-the-browser)
- [What's on this server](#whats-on-this-server)
- [New ports and Open with](#new-ports-and-open-with)
- [Traffic](#traffic)
- [Terminal](#terminal)
  - [Run on several servers](#run-on-several-servers)
  - [Split view](#split-view)
  - [Type in several sessions](#type-in-several-sessions)
  - [Status and lost connections](#status-and-lost-connections)
  - [Saved hosts](#saved-hosts)
  - [Files](#files)
  - [The library](#the-library)
  - [Themes](#themes)
- [Connect](#connect)
  - [Networks behind a firewall](#networks-behind-a-firewall)
  - [The same setup on all your computers](#the-same-setup-on-all-your-computers)
- [SASE](#sase)
- [Servers](#servers)
  - [Add a server](#add-a-server)
  - [Monitor a server all the time](#monitor-a-server-all-the-time)
  - [Containers](#containers)
  - [Proxmox and ESXi](#proxmox-and-esxi)
  - [Find machines on your network](#find-machines-on-your-network)
- [Workspaces](#workspaces)
  - [Pick up where you left off](#pick-up-where-you-left-off)
- [Sharing a port](#sharing-a-port)
- [Asking an AI](#asking-an-ai)
- [Shortcuts and widgets](#shortcuts-and-widgets)
- [What each status means](#what-each-status-means)
- [Log and history](#log-and-history)
- [Notifications](#notifications)
- [Settings](#settings)

## First run

The first time you start Tunnels, an introduction opens before the main window. It
walks you through each part: Tunnels, Servers, Workspaces, Terminal, Connect, Shared
links and the Library. **Next** and **Back** turn the pages, the list on the left goes to
any of them, and **Skip the introduction** goes to the last one. The examples in it are
made up, and nothing is sent anywhere.

![The introduction, at its page about Servers](images/introduction.png)

The last page, **Bring your servers**, shows each `Host` in `~/.ssh/config`, with one of
these badges:

- **Ready**: it has a key.
- **Key has a passphrase**: it has a key, and the key has a passphrase.
- **Jump host**: it goes through another server.
- **Needs a key**: it has no key, so it can't be picked. Tunnels never uses
  passwords.

Tick the servers you want, then press **Continue**. An editor opens for each
one, already filled in, so that you can choose what to forward. **Start with none of
these** opens the main window. If the file lists no servers, the page offers **Make a
tunnel**, **Open a terminal** and **Look around first** instead.

To see the introduction again, choose **Help › Introduction to Tunnels**. **File › Add
Servers from ~/.ssh/config…** opens its last page. It doesn't open by itself if you
already have tunnels or saved servers, for example after an update.

Tunnels reads `~/.ssh/config`, but never writes to it.

## The window

This guide is written for the Mac. The Linux window has the same pages, with
Ctrl Shift where the Mac uses ⌘; [Tunnels on Linux](linux.md#the-window) says
what differs.

Tunnels is one window with a sidebar:

- **Tunnels**: your tunnels, by group.
- **Servers**: how your servers are, with their containers, and Proxmox and
  ESXi. On the Mac.
- **Workspaces**: a job's tunnels and sessions, opened together. On the Mac.
- **Terminal**: pick a host and work on it. Open sessions are listed under
  it, each with its folder and what is running.
- **Connect**: reach a network behind a firewall through its OpenVPN server, and use one
  computer from another when it can't be reached.
- **SASE**: your Check Point SASE tenants, with their gateways and applications. On the Mac.
- **Shared links**: the ports on this Mac that have a public address.
- **Library**: **Keys**, **Snippets** and **Known servers**.
- **Settings**, at the bottom, opens in the same window (⌘,). **Back to
  Tunnels**, or esc, returns to where you were.

⌘1 to ⌘3 open Tunnels, Terminal and Shared links, and ⌃⌘S hides the sidebar. Drag the
sidebar's edge to make it wider or narrower; double-click it for the usual
width. Closing the window stops nothing: tunnels and sessions keep running,
and the menu bar icon or the Dock icon opens it again.

**Each group is a table, with a row for each tunnel**: its name and server, its
address on this Mac, its status in words, the last 24 hours, and a switch. On,
Tunnels keeps it up; off, it is paused. The field on top finds a tunnel by its name,
server, group or port (⌘F), and **Filter** shows only those that are up, not up or
paused, or some groups.

A tunnel with several ports says how many, and has an arrow. Click the arrow to see
each port: its name, its address on this Mac, where it goes on the server, and how many
connections are open through it now. **Add a port…** lists what runs on the server.

Click a tunnel to see it on the right:

- The last 24 hours: a bar for each stretch of time, with the drops in words.
- Its ports. With one port, **Open in TablePlus**, or whichever app fits the
  service, and **Copy**; the arrow next to them picks another app. Double-clicking the
  row does the same.
- Its server, its login, its key, the jump hosts it goes through, and how many logins
  are left before the limit.
- The traffic now, and the service check with **Check now**.
- **Terminal**, **Files** and **Share**, over the tunnel's own connection.
- The **⋯** button and a right-click hold the rest: **Pause**, **Reconnect now**,
  **Test connection…**, **What's on this server…**, **Edit…**, **Show log**, **Copy the
  command**, **Group**, **Remove** and more.

Click a port to see it instead, with **Copy**, **Open** and **Stop**. Stopping a port
leaves the tunnel and its other ports connected, and **Undo** shows for a few seconds.

A tunnel that stopped says why there, with the one button that fixes it:
**Choose a key**, **Unlock key…**, **Check its identity** or **Edit tunnel**,
then **Try again** and **See the log**. With an AI connected, **Explain this**
says what the log means and what to try: see [Asking an AI](#asking-an-ai).

**Groups.** Give tunnels a **Group** in the editor (Work, Home lab…), or
right-click a row → **Group**. Each group shows how many tunnels it has, with
**Pause group** or **Resume group** in its **⋯** menu; click its name to fold it.

**Removing a tunnel** takes it off the list at once; **Undo** shows for a few
seconds. For 30 days it also stays under **Tunnels › Recently removed** in the
menus, where a click puts it back, paused.

**Tunnels follows your Mac's light or dark look.** Pick one in **Settings ›
Appearance**; the terminal's theme is separate and never changes the rest.

## The menu

Click the Tunnels icon in the menu bar: a line drawing of a hill with a
tunnel at its foot. A small round badge at its top right tells you the
overall state. Each badge has its own symbol as well as its colour, so you
can read it without relying on colour:

| Badge | Meaning |
| --- | --- |
| Green, with a check | At least one tunnel or network is up, or a tunnel is ready on demand. |
| Yellow, with circling arrows | Nothing is up yet: a tunnel is connecting or reconnecting. |
| Yellow, with a pause sign | Every tunnel is paused, or held by its Wi-Fi rule. |
| Red, with "!" | A tunnel or a network needs you. Red shows even when others are up. |
| No badge | There are no tunnels yet. |

The menu is for a glance and a quick switch, and the way into the window and into
Terminal. **Networks** come first, each with a square icon and a switch. **Tunnels** are
under them, with **Pause all**, and every tunnel has a round badge and a switch. Your groups
are in one list, each under a band with its name and how many are up; click the band to
fold it. Click a tunnel for **Open**, **Terminal** and **Copy address**. A tunnel that stopped
is at the top, with what to do, and **Explain this** if you connected an AI. Servers with a session open are at the
bottom; point at **Connected** there and it turns into **Disconnect**.

The gear has **Settings…**, **Check for Updates…**, **Open at login**,
**Quick share**, **Log and history**, **Copy diagnostics** and **Quit
Tunnels**. Quitting closes every tunnel that Tunnels started.

**From any app:** **⌃⌥T** opens and closes the menu, **⌃⌥S** is Quick share
and **⌃⌥K** opens the window ready to connect or find something. Change them
in **Settings › Shortcuts**. Shortcuts, Raycast or a bookmark can use
`tunnels://` links: see [Command line](command-line.md#links-for-shortcuts).

**Settings › Appearance** also decides where Tunnels shows up: the menu bar
icon (on or off), the Dock icon (always, while a window is open, or never),
and whether a click on the menu bar icon opens the menu or the window
(⌥-click then opens the menu). One of the two icons is always there.

## Find anything

**⌘K**, or **⌃⌥K** from any app, finds hosts, tunnels, snippets, commands and
settings by typing part of a name. ↑ and ↓ move, ↵ does what the row says,
esc closes. On a host, ↵ connects, ⌘↵ opens a split and ⌥↵ shows its files.
Type `user@server` or a whole ssh command to add a host that isn't saved yet.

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

**Rather say it in a sentence?** Once an AI is connected in **Settings › AI**,
**Describe it** is at the top of the right side: write what you want, and the AI
fills in the form for you to check. The templates are under it. See [Describe a tunnel](ai.md#describe-a-tunnel).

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
holds an ssh command, it is already in the box. **File › New Tunnel from an
ssh Command…** (⇧⌘N) opens it directly.

Below the templates is **the exact command Tunnels will run**, which updates
as you type. You can copy it. With **Describe it** on, it is folded: click its
name to see it.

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

## Editing a forward

The pencil next to a forward opens its editor:

- **Reach**: a port on the server (or on a host it can reach), a Docker
  container from the list Tunnels reads from the server, or a Unix socket on
  the server, such as `/var/run/docker.sock` or
  `/var/run/postgresql/.s.PGSQL.5432`. A forward to a container follows it
  by name when it restarts on another port.
- **Label**: the name it shows, such as "Grafana".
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

## Jump hosts

Turn on **Go through a jump host** when the server can only be reached
through another server (`ProxyJump`). Give the jump host its own address,
port, user and key.

Tunnels connects to the jump host with the same strict rules. The jump host
also has its own [login
limit](staying-unbanned.md#at-most-3-logins-per-server-in-any-10-minutes), so
each start of the tunnel counts as one login on the jump host and one on the
server.

## More than one way in

On the Mac, a tunnel can have other ways to the same server: at home by its
local address, elsewhere over a VPN or through another server. Tunnels takes the
first one that fits the network you are on, and the next one when nothing
answers. The port on your Mac stays the same whichever way it goes.

![A tunnel with three ways to its server, the VPN in use](images/ways.png)

1. Right-click the tunnel and choose **Ways to reach …**. The first way,
   **Direct**, is the one it has now.
2. Press **Add a way**. Choose when it is used: **On a Wi-Fi**, **Over a VPN**,
   **Through a server** or **Anywhere**. Give it a name and the address there.
3. Put them in order: drag a row, or use **Move up** in its **⋯** menu. The first
   that fits is taken. Press **Save**.

The tunnel's details show each way, with **In use** beside the one it goes by.

- **For a way on a Wi-Fi, allow Location Services.** macOS counts the name of a
  Wi-Fi as your location. Until you allow it, Tunnels can't see the name and
  skips that way. It says so, with a button to the setting. Tunnels keeps no
  location.
- **A way that works stays.** When you come home, the tunnel goes on over the VPN
  until that ends, because changing would cut what goes over it. **Reconnect
  now** takes the first way that fits.
- **Always the same server.** Every way has to show the identity you trusted for
  it. If one shows another, Tunnels stops there and logs in nowhere.
- **One login limit** for all ways. A key that was refused is never tried on the
  next one.

## Keys

Tunnels offers each server **only the key you chose**. It never tries other
keys from the agent or from `~/.ssh`, and it never tries a password.

Before connecting, Tunnels checks that the key is unlocked. If it has a
passphrase and is locked, the tunnel stops, and no login attempt is used:

![A tunnel stopped because its key is locked, with the Unlock key button](images/unlock.png)

Press **Unlock key…**. Terminal opens and asks for the passphrase, which goes
into the macOS Keychain; Tunnels never sees it. The tunnel then starts by
itself. The notification about it has the same button.

To do it by hand, or before you add the tunnel, run this once:

```bash
ssh-add --apple-use-keychain ~/.ssh/your_key
```

**Settings › Keys and logins** lists every key your tunnels use, with its state.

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

### Replace a key everywhere

On the Mac, this swaps an old key for a new one on every server where a tunnel or
host in Tunnels uses it. It never locks you out: the old key goes only after the
new one has logged in.

![Replacing a key: the servers that use it, one after another](images/replace-key.png)

1. Make the new key first, with **Generate key** under **Keys**, or bring one of
   your own. Unlock it if it has a passphrase.
2. Under **Keys**, press **Check-up**, or **Replace everywhere…** in the old key's
   details, and pick the old key and its new key. The page lists the servers that use the old one.
3. Press **Start**, at the top right. Each server gets the new key, Tunnels logs
   in with it once, and only then takes the old one off.
4. After the first server it waits. Look at it, then press **Go on**. **Stop
   here** ends it at any point.

Your tunnels stay connected and use the new key from then on. If anything fails,
that server keeps the old key and the rest wait. All servers in the list are done: you don't
pick single ones.

**Other computers and programs** that still use the old key can't log in there
afterwards. Give them the new key first. Another copy of Tunnels counts too.

### Your servers and their encryption

On the Mac, **Keys** opens on **Servers**: every account that Tunnels logs in to, with a password or
a key, how the connection is encrypted, and whether the server still takes passwords. Press
**Check servers…** to fill it in. A check connects to each server once and doesn't log in. That
connection counts toward the [login limit](staying-unbanned.md). A server behind a jump host isn't
checked.

**Move from passwords to a key.** Press **Move … to keys…**, pick the servers and the key. Tunnels
logs in with the password once, adds the key, and logs in again with only the key. It forgets the
password only after that worked. A server where it didn't work stays as it was, and the list says why.
Afterwards, **Show me how…** has the lines that make a server refuse passwords. You run them yourself.

**Post-quantum** means that someone who records your traffic today can't read it later with a quantum
computer. Tunnels shows three kinds:

| It says | Means |
| --- | --- |
| **Post-quantum** | ML-KEM, NIST's standard, together with an elliptic curve. OpenSSH 9.9 and later |
| **Post-quantum, not NIST** | sntrup761, which OpenSSH used before |
| **Classical** | Only an elliptic curve or Diffie-Hellman |

Nothing has to be turned on: when both sides can do it, ssh uses it. For a server that can't,
**See what helps…** lists the ways, the best first: a newer system, or going through a newer server of
yours. Tunnels tries that way once before it uses it, and never upgrades a server itself.

**Require post-quantum encryption**, for one server or everywhere, makes Tunnels refuse a server that
can't do it with NIST's standard. It is off at first. Behind a jump host it is the first one that has
to do it, because everything else travels inside that connection. What is connected when you turn it
on stays connected until it reconnects. New terminals and file windows don't go over such a
connection: they log in again, the post-quantum way.

### Who can get in

**Read its keys**, in a server's details, lists the keys in that account's `authorized_keys`. It goes
over a connection that is open, or takes one login. Keys that aren't on this Mac show under
**Keys**, **Found on your servers**, with every server they open. Give one a name when it is yours.

For a computer you lost, use **Remove from … servers…**. Tunnels logs in to each server with your own
key first, and only then takes the other one out. It keeps a copy of the file next to it
(`authorized_keys.tunnels-old`). Someone who is logged in at that moment stays logged in.

### Post-quantum keys

Logging in with a post-quantum key (ML-DSA) needs OpenSSH 10.6 on both sides. When your Mac's ssh has
it, **Generate key** offers it. Your recorded traffic doesn't depend on this: that is the encryption
above.

## Test connection

**Test connection** in the editor, or **Test connection…** in a tunnel's
**⋯** menu, runs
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

**When the server refuses your key**, type your password on that server once and
press **Add my key**. Tunnels adds the public key to the server, tests it, and
doesn't keep the password. **Do it by hand instead** gives the command to run
on the server, with your key already in it.

The test sends **at most one login**. It sends none when the result is
already known: if this Mac doesn't know the server's identity yet, or if the
key is locked. For a locked key it shows **Unlock key…**, which asks for the
passphrase in Terminal, and then tests again. At the bottom, the test shows how
many of the 3 logins allowed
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

## When it connects

Two settings in the editor, under **When it connects**, decide when a tunnel
logs in at all.

**Only while something uses it** (on demand). Tunnels holds the tunnel's
ports on this Mac itself and starts ssh when an app first connects to one.
The first connection waits the second or two the login takes; after that
everything goes straight through. With no connection open for the minutes
you chose (10 by default), ssh stops and the tunnel shows **Ready · connects
when used** again. While it is up, its details say how many connections are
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

The row says **Service not answering** when it is down, and the details on
the right say why. Editing the
check, the name or **In the browser** does not restart the tunnel.

## Opening in the browser

A forward from this Mac that is a web page gets an **Open** button. Tunnels
guesses how to open it from the port numbers:

- a port ending in 443 (443, 8443, 9443…) opens as `https://localhost:PORT`;
- database, mail and other ports that are not web pages (5432, 3306, 6379,
  22…) get no **Open** button;
- any other port opens as `http://localhost:PORT`.

If the guess is wrong, change **In the browser** under the forward in the
editor: **https://**, **http://** or **Not a website**.

## What's on this server

Choose **What's on this server…** in a tunnel's **⋯** menu, or **Ports** in a
session. Tunnels logs in once with that tunnel's key and lists the ports
listening on the server: the port, the program when the server says (it only
tells about your own user's programs), Docker containers by name (or start from
**⋯ › Forward a Docker container…**, which opens the forward editor on a
container), and whether the port is open on the server's network or only
reachable on the server itself (so a tunnel is the only way in). **Forward**
adds a forward from this Mac to that port, on the same number when it is free
here (ports below 1024 move up by 8000, so 80 becomes 8080). It becomes
part of this tunnel, not a tunnel of its own. A tunnel that is connected stays
connected and takes it on at once. **Stop** takes a forward away again, except
the tunnel's only one: pause the tunnel for that. **Stop a forward** in the tunnel's
right-click menu does the same, and so does **Stop** when you click the port on the
Tunnels page.

When the tunnel is connected, the listing goes over its open connection: no
new login, nothing counted. Otherwise it is one ordinary login, so it counts
as one of the 3 logins allowed per server in 10 minutes (10 on your own
network). The command it runs only reads: `ss`
(or `netstat`, or `lsof`) and `docker ps`. A server that is itself a Mac lists
only your own user's programs.

## Web consoles without a tunnel

On the Mac, **Check a web console…** on the **Tunnels** page looks at a console that you open in the
browser without a tunnel, such as Kibana or Proxmox. Tunnels connects once, without signing in, and
says whether it is encrypted, and whether a recent browser gets post-quantum encryption there. It
then stays under your tunnels, in **Without a tunnel**.

**Make the tunnel…** fills in a tunnel to it: through its own machine when that is one of your
servers, else through one beside it that has post-quantum encryption. Look at the server before you
save, because it has to reach the console. The browser's traffic then travels inside the tunnel, up
to that server, and the console leaves this list. How it talks to other machines behind it, such as
Elasticsearch, isn't visible from here.

## New ports and Open with

While a tunnel is connected, Tunnels lists its server's ports every 30 seconds
over the tunnel's own connection (no new login, nothing counted). When
something new starts listening, such as a dev server on port 3000, the row says
**New port** and its details show **New on Cloud: 3000** with the program's
name. **Forward** adds a forward to it; **Ignore** stops offering that port. A
forward made from a Docker container keeps the container's name and follows it
if it comes back on another port. Turn this off in **Settings › Open with**.

Each forward has a button for the app it opens in, picked from what listens
there:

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

## Traffic

The details of a connected tunnel show the connections open through its
forwards and how fast data goes each way: **↓** is coming down from the server
to this computer, **↑** is going up. The line next to it is the last minute.
With several forwards, the tunnel's table of ports says how many connections each has
("2 connections") or "Not now".

Tunnels reads these every 2 seconds from the system's counters for ssh's
own sockets (`nettop` on a Mac, `ss` on Linux). Nothing is relayed through
Tunnels to count it, and nothing is kept: the numbers are gone when the
tunnel stops. Remote forwards (a port on the server pointing here) aren't
counted.

## Terminal

**Terminal** in the sidebar (⌘T) is where you connect to a server. Type a
host's name, `user@server` or a whole ssh command and press ↵, or pick a host
in the list: the ones you saved, the servers of your tunnels and the hosts in
`~/.ssh/config`, each on one line, by group, the ones used last first. Click a
group's name to fold it.

Every line has a pencil to edit the host and a button to connect. Click the
line for its details, double-click to connect; a right-click also opens it
beside the session you have open (**Open as a split**) or shows its files.
**Hide from this list** puts a host you never open (a Git server, say) under
**Hidden** at the end of the list; you still find it by typing its name.

**Delete…** takes a host off the list for good, wherever it came from: press
the bin in its details, or right-click it. With several picked, it deletes them
all. Tunnels asks first. A saved host's settings and its saved password go;
your tunnels, your keys and `~/.ssh/config` stay as they are. To have the host
back, add it with **New host**.

![Your hosts by group, with their tags, and the selected host on the right](images/hosts.png)

**Filter** in the search field shows only some groups or tags. Tick them in
its menu, or click a tag on a host's line. With two groups you see the hosts
of either; with two tags, the hosts that have both. What you picked stays in
the field: click one to take it off, or type to look further in those hosts.
Typing the name of a group or a tag, without the filter, lists its hosts
first. The filter lasts until you quit Tunnels.

Set groups and tags by right-clicking a host, or on several at once: ⌘-click
the hosts (⇧-click for a range), then right-click one of them or use the panel
on the right. A host from `~/.ssh/config` or a tunnel is saved in Tunnels when
you do; the original stays as it is.

A host is listed once. When one you saved has the same name as a tunnel's
server or an entry in `~/.ssh/config`, the saved one is used, and its details
show the other address under **Also**.

A session opens in the same window, and is listed under **Terminal** with its
server's address, the folder it is in and what is running. It keeps running
while you look at another page or close the window. A tunnel's **Terminal**
button opens one on its server.

Each session uses the same rules as a tunnel: one key, the server's identity
checked, no password tries. When a tunnel to the same server is up, the
session goes over its connection and no new login is counted; otherwise it is
one login, and the 3-in-10-minutes limit applies (a fourth waits). A host you
type for the first time shows its identity to check, then its settings,
filled in.

Above a session:

- **Ask** answers a question about the session, or gets you a command, once you
  connected an AI. It reads the session only after you allowed that AI, without
  passwords, and never on a host with **Never let AI read this host** on. A
  command runs only when you press Return, and Ask then reads what it printed. It knows
  every command you ran since the session opened, and looks up what an earlier one printed.
  To understand some output,
  select it, right-click and choose **Explain these lines…**. See
  [AI in Tunnels](ai.md#in-a-terminal-session).
- **Files** (⌘4) shows the server's folders beside the terminal. See
  [Files](#files).
- **Ports** lists what's listening on a tunnel's server.
- **Snippets** are saved commands. One that looks risky (`sudo`, `rm`,
  `reboot`…) asks before it runs. Edit them under **Library › Snippets**. A
  project's `.tunnels.toml` can add its own (see
  [Project tunnels](projects.md#terminal-snippets)); those always ask.
- **Split** opens another session on the same server beside this one, over the
  same connection. See [Split view](#split-view).
- **Find** (⌘F) searches the terminal and its scrollback.
- **⌥←** and **⌥→** go from word to word. On a router, switch or access point whose own
  command line doesn't know these keys, Tunnels moves the cursor with plain arrow keys
  instead. The first press there takes a moment, while Tunnels finds that out.
- **Select All** (⌘A) and **Copy** (⌘C) take the whole session, not only what
  you see: its last 25,000 lines. In a program that fills the window (`less`,
  `vim`, `tmux`) they take only what's on screen, because the program keeps the
  rest to itself.
- **⌘+** and **⌘−** make the text larger or smaller (9 to 28 pt), and the size
  is kept. A host with a size of its own keeps it for that host only; for any
  other session it's the size in **Settings › Appearance**.
- The window button moves the session to a window of its own, and back.
- **⌘W** closes the session you are in and ends its connection. In a split it closes the
  side with the keyboard. When a command still runs, Tunnels asks first. On any other
  page it closes the window, and **File › Close Window** does that from a session too.

### Commands

**⌘↑** and **⌘↓**, or the two arrows in the bar, go from one command to the
next. Each command shows a tick or a cross and how long it took. The one you
went to has a frame, with **Copy output** (⇧⌘C) and **Copy command**.

The server's shell has to say where its commands start and end. fish 4 does.
For bash (4.4 or later) and zsh, click an arrow: Tunnels shows a small file it
can add on that server, and adds it only when you click **Add it**. It works
from the next session. To take it out, right-click the host and choose
**Remove the command marks**. If you said no on a host, **Mark commands on…** in
the same menu asks again. This needs a connection that Tunnels can share, so it
isn't possible for a session without one.

A session you aren't looking at shows **Done** in the sidebar when a long
command ends, and **Needs you** when a program there rings the bell or asks for
attention, as coding agents do. See [Notifications](#notifications).

### Open in VS Code or Cursor

Right-click a host, or a folder in **Files**, and choose **Open in VS Code…**
or **Open in Cursor…**. The menu lists the ones on your computer; on Linux,
those with a `code` or `cursor` command or an entry
in the desktop's menu (`cursor-agent` is not the editor). A host opens in the folder
its session is in, so it needs an open session. The editor needs its Remote SSH
extension.

Tunnels first tells you what this means: a server open in these editors can
run commands on your computer, and the editor logs in by itself. The host must be in
your `~/.ssh/config` with one key, or with a password and no key; its jump
hosts too. If it isn't, Tunnels shows the lines to add. An entry with the host's
name but another address counts only when your `known_hosts` has the same host
key for both.

### Run on several servers

On the Mac, one command runs on a group or on the servers you pick, one after
another.

![One command on several servers, waiting after the first](images/run-on-several.png)

1. Open **Snippets** and press **Run on several**.
2. Press **Pick servers…**, tick groups or single hosts, then **Done**.
3. Type the command. A tag says what Tunnels thinks of it: **Only reads** or
   **Could change something**. Each row says whether it needs a login.
4. Press **Run**.

A command that only reads runs on all of them. One that could change something
runs on the first server only: look at its answer, then press **Go on with the
rest**. When one fails, the rest wait, and nothing is tried again by itself.

Equal answers are counted together, and the server that says something else is on
top. Click a row to read its whole answer, **Open** starts a session there, and
**Copy as text** copies all answers. **Save as a snippet** keeps the command.

### Split view

![Four sessions in one view, with Ask above them because an AI is connected](images/terminal.png)

Up to four sessions fit in one view, on the same server or on different ones.
Drag a session from the sidebar onto the one that's open: the half it will
take turns blue, and it opens there when you let go. Drop on the left, right,
top or bottom half. Without dragging, right-click a session and pick the one
to show it beside.

- Each session has its name and address above it. Drag that bar to move it
  somewhere else in the view.
- Drag the space between two sessions to resize them (each keeps at least a
  few columns), or double-click it to make them the same size.
- What you type goes to the session with the blue outline; click another to
  switch. **Ports**, **Snippets** and **Find** follow it. **Files** stays with
  the session you opened it for; the folder button above another session
  switches it to that one.
- The window button in a session's bar takes it out of the split, still
  running. The cross ends it.
- In the sidebar, sessions shown together are in one box, with a small
  picture of where each one is.

### Type in several sessions

In a split, **Type in several** (⌥⌘I) lists the sessions of the view. Tick two
or more, and every key you press in one goes to all of them. Those that get it
have an amber outline and say **Typing here too**; the banner names them.
**Stop**, or ⌥⌘I again, ends it.

- It starts only with that button or its key, and is never on again after a
  restart.
- It stops by itself when one of the sessions drops, when you open, close or
  move a session, and when a program in one of them reads keys differently.
- **Left out: asks for a password** means that a session seems to ask for one.
  It gets nothing more from the others, and what you type there stays there. To
  include it again, press **Typing in 2** and tick it. Tunnels goes by the words
  on the screen for this, so look before you type a password.
- Pasting several lines asks first and shows them. Snippets go only to the
  session you run them in.

### Status and lost connections

The strip below says how the session is connected and what it logged in with.

When a dev server starts in a session ("Local: http://localhost:3000"), Tunnels
offers to use that port on this Mac: **Forward and open** adds the forward to
that server's tunnel and opens it. A session whose connection dropped because
the Mac slept or changed Wi-Fi opens again by itself when the network is back
(twice at most, and within the login limit); a shell you exited stays closed.
Several sessions on one server come back with one login: the first logs in and
the others use its connection. **Settings › Appearance › Keep sessions** makes
each one join the tmux or zellij session "tunnels" on the server (when it is
there, else a plain shell), so a closed session loses nothing.

### Saved hosts

**New host** saves a host with every option, in a panel on the right: the
address (or paste an ssh command such as `ssh -J bastion deploy@db -p 2222`),
a label, group and tags, and how to log in: **Key**, **Password**, **Agent**
(1Password, Secretive…) or **Security key**. A password is kept in your Mac's
Keychain, for terminal hosts, and for monitoring one if you allow it; tunnels never use one. Each password login
gets one try and counts toward the limit, and **Set up a key** switches the
host to a key: Tunnels logs in once with the password, adds the key to
`~/.ssh/authorized_keys` (keeping the others), checks the key with a fresh
login, then forgets the password. The rows below set jump hosts or a proxy
(SOCKS5, HTTP or your own command), agent forwarding (off, with a warning), a
snippet typed once the shell is up, tmux or zellij sessions, environment
variables, the theme and font for this host only (a red one for production,
say), keep alive, what Backspace sends, and the charset. Right-click a host
to edit, duplicate or delete it. Any host can be edited, also a tunnel's
server or one from `~/.ssh/config`: your changes are saved in Tunnels, and the
tunnel and `~/.ssh/config` stay as they are. An entry there without an
`IdentityFile` says **No key**: Edit fills in your first key, and you can pick
another before you save. Deleting it
takes it off the list, and leaves the original where it is.

### Files

**Files** opens beside the terminal of an open session: click **Files** above
it, or press ⌘4 (Ctrl Shift O on Linux). It starts in the folder the terminal is
in, and browses over the session's own connection, so it costs no login. In a
narrow window it covers the terminal until you close it.

- **Upload** picks files, and you can drop files and folders on the list. Drop
  them on a folder to put them in there.
- **Nothing is replaced without asking.** When a name is taken, you see both
  files, with their size and date, and choose **Replace**, **Keep both** or
  **Skip**, for each file or for all of them. A folder that exists can be
  merged or uploaded under a second name. The same goes for downloads.
- **Download** saves a file or a folder in Downloads; right-click for
  **Download to…**, **Rename…**, **New folder…** and **Delete…**. A server has
  no trash, so deleting asks first and can't be undone.
- **Transfers** shows how far each one is, and can stop it or try it again. An
  upload gets its name only when all of it is there, so one that stops never
  leaves half a file in the place of a whole one. Only a file that belongs to
  someone else, or a link, is written over directly.

**Open in editor** opens a copy in VS Code (or Cursor, Zed, Sublime Text, else
TextEdit), and on Linux in your text editor; every save goes back to the
server, and if the server's copy changed since you opened it, Tunnels asks
before replacing it. The copy always opens as text: a script or an app from
the server never runs, whatever its name says. A file whose name can't be used
safely on your Mac (one with a line break in it, say) isn't listed.

### The library

**Keys** lists the keys in `~/.ssh` with their fingerprint, public key
(**Copy public key**, **Install on a server…**) and what uses each one;
**Generate key** makes an ed25519 key (or one on a security key).
**Identities** are a user and a way to log in shared by several hosts: change
one and they all follow. **Known servers** lists `~/.ssh/known_hosts` with
fingerprints, flags a server whose identity changed, and can forget one.

On the Mac, **Key check-up** names keys that are short, have no passphrase or are
used nowhere, and [Replace a key everywhere](#replace-a-key-everywhere) swaps an
old one for a new one.

### Themes

![The terminal themes in Settings](images/themes.png)

The terminal's theme is **Same as the app** unless you pick another in
**Settings › Appearance**: 31 of them, dark and light, each shown with its
own colours, among them Dracula, Nord, Gruvbox, Tokyo Night, Catppuccin and
Solarized.

![Picking a theme for one host](images/host-theme.png)

A host can have its own theme: click it on the **Terminal** page,
then **Theme** in its details. It changes at once, also in sessions that are
open on that host, and **As in Settings** takes it back. For a server from
`~/.ssh/config` or from a tunnel, picking a theme saves it as a host in
Tunnels; your `~/.ssh/config` stays as it is. The colours come from
[iTerm2 Color Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes)
(MIT). The terminal is
[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT).

## Connect

Some computers can't be reached from yours: a virtual machine, a home server
behind a router, a cloud server that lets nobody in. With **Connect** they
connect out to yours instead, and you use their SSH, databases and web apps on
`127.0.0.1`. It works between two Macs, two Linux computers, or one of each,
with Tunnels 4 on both. With 3.6, only a Mac can use a Linux computer.

![A server you can already reach needs only a terminal host or a tunnel. One
you can't reach connects out to your computer with Connect, and you use what it
offers back through that connection. It has to be able to reach your computer,
on the same network, over a VPN or at a public address.](images/connect-when.png)

![The Connect page: two paired Macs with their SSH, Postgres and dev server, each on a port of this Mac](images/connect.png)

The page has both directions:

- **Computers you use from here.** They connect to this one. It is off until
  you turn it on.
- **Computers that use this one.** This one connects out to them, so no port
  opens here.

To pair two computers:

1. On the computer that you **work on**, choose **Pair a computer…**, then **Use
   another computer from here**. Say where the other one is, and copy the
   invitation. It works once, for 10 minutes. Treat it like a password.
2. On the computer that you **want to use**, choose **Pair a computer…**, then
   **Let another computer use this one**, and paste it. Choose what may be used:
   SSH, a database, a web app. In a terminal it is `tunnels connect pair`.
3. The first one shows the other's key. Compare it on both screens, choose a
   port for each service, and approve.

From then on Tunnels keeps the connection by itself. SSH on port 2223, say, is
then `ssh -p 2223 you@127.0.0.1`.

- **Both sides decide.** Each computer has a key of its own and can open only
  the ports you allowed, for programs on your computer alone. It gets no shell,
  files or commands there. And you reach only what is switched on at the other
  end.
- A service offered later waits for your approval.
- **Revoke…** ends a computer's connection at once, and its key never works
  again. **Forget…**, on the computer that is used, deletes its key.
- **Who can reach this Mac…** starts at this Mac and its virtual machines only
  (`127.0.0.1`). For a computer on your network, choose the network there.
- **To use a Mac by SSH**, turn on Remote Login on it: System Settings, General,
  Sharing. Tunnels says so when it is off, and never turns it on.
- A port that leads to one computer can't be offered to another: only its owner
  can let others use it.
- **When a computer can't connect, or pairing fails**, and you connected an AI,
  **Explain this** says why. The invitation is never sent to it. See
  [Explain a computer](ai.md#explain-a-computer-under-connect).

### Networks behind a firewall

**Networks**, the first part of the page, reaches servers and services on a private network through
its firewall's own **OpenVPN** server. OpenVPN is built in, so you need no VPN app, and nothing has to be
installed on the servers there.

![Networks: one that is connected, with three services and its whole network as a split tunnel, and one that is off](images/networks.png)

1. Choose **Add a network…**, and use the profile file (`.ovpn`) you got for that server, or type its
   address and how you sign in.
2. **Add a service…** in its card: a name and its address there, such as `http://192.168.1.20:3000`.
3. Turn the network on. The service is then on `127.0.0.1`, on the port that its row shows, with
   **Open** and **Copy**.

**Your traffic** and its **Graph** show what goes through it. **[Networks behind a
firewall](networks.md)** has all of it: setting up the server, signing in, routing, DNS, and the
`tunnels vpn` command.

#### The whole network

On the Mac, **Whole network**, in the card, lets every app reach every address there, as a VPN app does.
An administrator allows that once.

![Routing: a split tunnel with the two networks that the server sends](images/networks-routing.png)

- **[Split tunnel or full tunnel](networks.md#split-tunnel-or-full-tunnel)**: only the networks there go
  through it, or all your traffic.
- **[DNS](networks.md#dns)**: this Mac's, the one the server sends, or your own, for every name or only
  for some.

### The same setup on all your computers

On the Mac, **Same setup**, at the top of the page, keeps your tunnels, terminal
hosts and snippets the same on the Macs you paired. Both need Tunnels 5.0.

![The same setup on three Macs, with the latest changes](images/same-setup.png)

1. Pair the two Macs, as above. One of them has to reach the other: over your
   network, a VPN or a public address.
2. Open **Connect › Same setup** and press **Use the same setup…** beside the
   other computer.
3. The other Mac shows what would arrive and asks for a yes as well.

- **What arrives is paused**, so nothing logs in until you turn it on. If a key
  isn't there, choose one of that computer's. If a port is taken, Tunnels offers
  a free one.
- **Keys and passwords are never sent.** Each computer uses its own.
- **Each computer keeps its own on and off.**
- **Changed on both?** Each keeps its own until you choose under **Latest
  changes**. You are also asked before a change from there leads a tunnel that
  is on somewhere else.
- **Undo** takes a change back, on both, for 30 days.
- **Save a copy to a file…** writes the setup to a file, without keys and
  passwords. **Add from a file…** is in the menu beside this Mac.

It goes over the connection you paired, straight from one to the other. Use it
only with computers of your own: the other one gets your addresses and user
names. Not shared: the other ways of a tunnel, workspaces, shares, project
tunnels, and hosts with a proxy command. **Stop sharing with …** ends it; each
Mac keeps what it has.

## SASE

On the Mac, **SASE** shows one or more Check Point SASE (Harmony SASE, formerly Perimeter 81) tenants:
networks with their regions, gateways and tunnels, ZTNA applications, policies, members and groups, and
the objects that rules name. It reads them through Check Point's own MCP server and API, with your API key.

![SASE, Networks: a network with its regions, gateways and tunnels, and the details of one tunnel](images/sase-networks.png)

1. Make an API key in the SASE portal, with read access.
2. Choose **Add a tenant…**, say how Check Point's MCP server runs, and paste the key.
3. **Check** says what it found, and **Add** keeps it.

**[Check Point SASE](sase.md)** has all of it, from the access that the key needs to each part of the page.

### Change a tenant

Tunnels changes nothing in a tenant until you choose **Read and change** for it under **Settings** on the
SASE page. Rules are saved only after you looked at the changes, deleting asks first, and **Recent changes**
puts many of them back. See [what can be changed](sase.md#change-a-tenant).

## Servers

On the Mac, **Servers** shows how your servers are: disk, memory, load and
containers, and whether one waits for a restart. Tunnels only reads. It installs
nothing on a server.

![The Servers page: disk, memory, load and containers of each server](images/servers.png)

**Where the numbers come from.** Tunnels reads a server over a connection that a
tunnel or session has open anyway, so it takes no new login. For a server with
nothing open to it, turn on [monitoring](#monitor-a-server-all-the-time).

**How fresh they are.** The panel says how old its numbers are, in amber after 2
minutes. The round arrow at the top, or ⌘R, reads all now, without a login.

| | Read every |
| --- | --- |
| The server you picked, and those whose containers you opened (up to four) | 10 seconds |
| The others, while the page is on screen | 30 seconds |
| All, while it isn't | 1 minute |

In Low Power Mode the first two are 30 seconds and a minute, and a server that
takes more than 3 seconds to answer is read less often.

**Find one.** The field at the top, or ⌘F, finds a server by its name, address,
group, tag, node, VM number, system or containers. **Filter** keeps those that
need a look, run, are stopped or weren't read, or one kind, group or node. Click a
title to fold its table.

**When a disk is nearly full.** At 85% you are told once, and the menu shows it
until it is better. **See what takes space** opens a session with a command at the
prompt, and **Ask** beside it if you connected an AI: press Return, and Ask
[explains what it printed](ai.md#in-a-terminal-session).

**Ask**, with an AI connected, answers
[questions about a server](ai.md#about-a-server) in the panel.

### Add a server

**New server** has four ways:

- **Over SSH…**: its address, a user, and a key or a password, which goes to your
  Keychain. With **Show how it is all the time** on, **Add and monitor** saves the
  server and shows its numbers in one step. Turn it off to only save the server.
- **From Your Terminal List…**: pick several that you have already.
- **Find on Your Network…**: [looks for machines](#find-machines-on-your-network)
  near you.
- **Proxmox or ESXi…**: a [Proxmox server or an ESXi host](#proxmox-and-esxi) with all
  its machines.

The first time your Mac meets a server, it shows you its identity to accept, before
anything is logged in to.

**Edit…**, in a server's **⋯** menu or with a right-click, changes its name,
address, port, user, key or password. **More options…** has the rest, on the
Terminal page. A server that you know only from a tunnel or `~/.ssh/config` is
saved in Tunnels by it; the tunnel and the file stay as they are. When a session
couldn't log in, the server's panel says why, with **Edit…** and **Try again**.

**Delete…** is in the same menu. It takes the server off this page and off the
Terminal list, with its saved password and its last week, and stops monitoring
it. Your tunnels, `~/.ssh/config`, a shared login's password and an open session
stay. Hosts with the same address and port are one server here: they all go, and
the question names them. In Terminal you choose between **Delete This One** and
**Delete Both**.

### Monitor a server all the time

Tunnels can keep one connection to a server, so that you see how it is with
nothing else open. **Add and monitor** turns it on for a new server. For others,
right-click a host in Terminal and choose **Monitor in Servers…**, or pick several
under **New server › From Your Terminal List…**.

Tunnels logs in to each once and keeps that connection. After a break or a restart
it logs in again by itself, one server after the other and within the
[login limits](staying-unbanned.md). If a server refuses the login, it stops and the
panel says so. **Stop monitoring** is in the same menus.

**With a key**, it has to work without a question, and you have to have accepted
the server's identity.

**With a password**, a server shows **Needs your OK** until you choose:

- **Use the saved password** lets Tunnels log in with the password from your
  Keychain by itself, to this server only. It is there for servers on your own
  network: a private address such as 192.168.1.20, or a name such as `nas.lan`.
  **Add and monitor** says so and is that OK too; for several servers at once there
  is a tick for each. A refusal stops it after one try. When you change the
  server's address, port or user, the OK is gone. **Stop using its password** is in
  the server's menu.
- **Set up a key…** logs in once with the password, adds your key and checks it.
  Monitoring then starts by itself, on a server that allows 3 logins in 10 minutes
  after up to 10 minutes. A key is the safer choice, and for a server on the
  internet the only one.

A server that asks for a one-time code besides the password can't be monitored
that way.

### Containers

A server with Docker or Podman has an arrow beside its name. Click it to see its
containers under the row, also the stopped ones: a box for each Compose project,
with processor and memory while the row is open. At most 200 are listed.

![A server's containers by Compose project, and the panel of one of them](images/containers.png)

Click a container for its image, ports, memory limit, restarts and what it does
after a crash. When its health check fails or it keeps restarting, the panel says
so on top, and so does the server's row.

- **New tunnel to port…** opens the tunnel editor with that port filled in. Nothing
  starts until you save. A port that the server gives only to itself works too.
- **Log**, **Shell** and, in the **⋯** menu, **Restart…** open a session with the
  command at the prompt. You press Return.
- **Ask**, with an AI connected, answers
  [questions about it](ai.md#about-a-server).

The search field finds containers and images too, and shows only those that fit;
**Show all 14 containers** under them shows the others. **Filter › A container
needs a look** does the same for problems. Under **Notify me when** in a server's
panel, **A container has a problem** tells you once when one keeps restarting or its
health check fails.

Tunnels sees what the login may see, and never uses `sudo`. **Docker answers only
root and its group there** means that this login isn't allowed to. Docker's group
gives a user as much power as root, so think before you add one. Of Podman you see
that user's own containers. Kubernetes isn't read.

### Proxmox and ESXi

**New server › Proxmox or ESXi…** shows the hosts, virtual machines, containers and
storage of Proxmox servers and VMware ESXi hosts, all under **Virtualization**. Each
host is a box with its machines in it, the stopped ones last. All storage is in a box
of its own at the end.

![Virtualization: a box for each Proxmox or ESXi host, with its machines](images/proxmox.png)

**A Proxmox server:**

1. In Proxmox, make a user and an API token for it. Give both the role
   `PVEAuditor` on `/`. Tunnels refuses a token that can do more than read.
2. In Tunnels, choose **New server › Proxmox or ESXi…**, then **Proxmox**. Start from a
   server in your Terminal list to fill in its name and address. Of a cluster, add one
   server: it reports all nodes.
3. Compare the certificate once, before the token is sent.

**An ESXi host**, with ESXi 8.0 U3j (build 25429389) or newer. A host that was updated
with the offline bundle may say build 25410958, which is the same update:

1. On the host, make a user with a password of its own, and give it the role
   **Read-only** under **Host › Actions › Permissions**. Tunnels refuses a user that can
   do more than read.
2. In Tunnels, choose **New server › Proxmox or ESXi…**, then **ESXi**. Add each host by
   itself: a vCenter isn't read.
3. Compare the certificate once, before the password is sent. The window shows the
   command that prints it on the host.

Click a row for its details with its IP addresses, its last week, its network traffic of
the last hour, and what to tell you about. Tunnels tells
you once when a host's, a machine's or a storage's disk is over 85%, or a Proxmox node is
offline, and, if you turn it on, when a machine stops or an ESXi host can't be reached.
The arrow folds a host, and a folded one still says when a machine in it needs a look.
**Fold all** leaves only the hosts.

- **A VM's disk and IP addresses** come from the QEMU guest agent in it, on Proxmox 9, or
  from VMware Tools on ESXi. Without one its disk shows **–**, and its address isn't
  known. Addresses that only work inside the machine, such as Docker's, are left out.
- **Add it over SSH…** fills in the machine's address. When it has several, choose
  another one under **Its addresses**.
- **Restart…**, beside **Started**, opens a terminal on the host the machine runs on, with
  the command at the prompt: `qm reboot 104`, `pct reboot 200` for a container, or
  `vim-cmd vmsvc/power.reboot 12` on ESXi. Nothing happens until you press Return. The
  host has to be in your Terminal list, and if it isn't, Tunnels offers to add it first.
  On ESXi the machine needs VMware Tools for a clean restart. Without them the command is
  a hard reset, and Tunnels says so before.
- **An ESXi host's disk** is its fullest datastore. One that several hosts share shows
  once under **Storage**.
- **An ESXi host that can't be reached** three times in a row shows as offline. The
  notification for it is off at first, as a Mac that leaves the network can't reach it
  either.
- **Docker inside a machine.** Proxmox and ESXi can't see it. When a server in your
  Terminal list is the same machine, with the same name, as many cores and about the
  same memory, **Monitor over SSH** or an open session shows its containers in its row,
  and **Terminal** and **Files** open there.
- **AI agents.** **Agents may read it**, in the **⋯** menu on the right, lets an agent
  that uses [Tunnels' MCP server](agents.md) read the same numbers. It is off until
  you turn it on.
- **One behind SSH.** Forward its port, 8006 for Proxmox and 443 for ESXi, with a tunnel
  and add `127.0.0.1` with the tunnel's port.

A new name for the connection needs nothing more; another address, port, login or
certificate needs the secret or password again.

### Find machines on your network

**New server › Find on Your Network…** looks for machines on the Wi-Fi or cable
your Mac is on. Pick the network and press **Search**. You get each machine's name,
address and what answered, with **Add…** beside it.

Tunnels opens a connection to port 22 (SSH), 8006 (Proxmox) and 902 (ESXi) of each address once,
sends nothing and logs in nowhere. It never looks over a VPN, and of a big network
only at the 254 addresses around your Mac.

**With several networks**, type the others, such as `10.40.20.0/24`, or tick those that
Tunnels suggests: up to eight at once, each of at most 254 addresses, through your
router. There, only machines that answer show, and a firewall between the networks can
hide them all.

The first time, macOS asks whether Tunnels may find devices on your local network. On
a network that isn't yours, ask first: a search can look like an attack.

## Workspaces

On the Mac, a workspace opens a job in one click: its tunnels, its sessions side by
side, and the folder of each.

![A workspace, with its tunnels and sessions](images/workspaces.png)

1. Open the tunnels and sessions that belong together, then press **Save as a
   workspace…** under **Workspaces** (**Save what is open now** for your first one).
2. Give it a name and, if you like, a shortcut from ⌃⌥1 to ⌃⌥9 that works in any app.
3. Next time, open it from **Workspaces**. You see how many new connections it makes, if any. When it
   is open already, **Go to it** shows it.

A command you add to a session waits at its prompt until you press Return. Don't put
a password in one.

**Close all of it** closes its sessions and pauses its tunnels, except those that
another session needs. The **×** above its sessions in the sidebar does the same.
Sessions that are only side by side have that button too, and ⇧⌘W does it from the
keyboard. When a command still runs, Tunnels names the sessions and asks first. If it
can't tell, it says so and asks as well.

### Pick up where you left off

After a restart, Tunnels offers to bring back the sessions you had open, in their
folders and layout. It never keeps what a session printed: each starts a new shell in
the same folder, and one kept in tmux or zellij goes on where it was. **Settings ›
Appearance › After a restart** chooses between asking, always bringing them back, and
starting empty.

## Sharing a port

**Share a port from this Mac…** in a tunnel's **⋯** menu gives a port on
this Mac a public address, such as `https://share.example.net`, through
that tunnel's server: your own, so no account and no one else's relay. The
share shows under **Shared links** with the address, a Copy button, a QR code
and when it stops. Without a server of your own, a free relay works too. See
[Sharing](sharing.md).

**Requests** in a share's details lists what reached it and what your app
answered. With an AI connected, you can share a port from a sentence
(**Describe it**), and a request that failed has **Explain this**.

## Asking an AI

Tunnels can ask an AI that you already use: your ChatGPT plan, Grok, a model
on this Mac or on your own server, or one with an API key. Connect it in
**Settings › AI**. Until then nothing in Tunnels asks an AI, and these buttons
stay out of the way.

![A tunnel that is up while nothing answers behind it, and the answer on the right](images/ai-explain.png)

| Where | What it does |
| --- | --- |
| A tunnel that stopped, or is up without an answer | **Explain this**: why, the log line that shows it, and what to try |
| **New tunnel** | **Describe it**: a sentence fills in the form |
| Above a session | **Ask**: answers about what the session shows, and commands put at the prompt, not run |
| Lines you selected in a session | Right-click › **Explain these lines…** |
| **Connect** | **Explain this**, for a computer that can't connect and a pairing that failed |
| **Share a port** | **Describe it**: the port, the time and a password from a sentence |
| A request that failed, under **Requests** | **Explain this**: what went wrong in your app |

For your first question:

1. Select a tunnel that stopped and press **Explain this**.
2. Read what is sent. Names and addresses are replaced, and **Edit the text…**
   lets you change it. Below, choose which AI and which model gets it.
3. Press **Send**. (A model on this Mac is asked at once, because nothing leaves
   it.) The answer opens beside the list, with a button for each
   thing to try. You can ask a follow-up, or have another model answer.

An AI can be wrong, and it can't do anything by itself: nothing changes until
you press something, and every login still counts toward the
[limit](staying-unbanned.md). [AI in Tunnels](ai.md) says exactly what each
question sends, and what is never sent.

## Shortcuts and widgets

**Shortcuts** (macOS 14 or later) lists Tunnels' own actions: **Start
Tunnel**, **Pause Tunnel**, **Reconnect Tunnel**, **Get Tunnel Status**,
**Get Share Link**, **Share a Port** (an hour through the free relay; it
gives back the public address), **Pause All Tunnels** and **Resume All
Tunnels**. Pick the tunnel from the list in each action. They go through the
same rules as the window, so the login limit still applies. The older
`tunnels://` links keep working too.

![The widgets: Connect, Servers and the large one with tunnels, networks and servers together](images/widgets.png)

**Widgets**: right-click the desktop › **Edit Widgets…** › Tunnels. Each
has its own name and description:

- **Tunnels at a glance** (small): a ring with how many tunnels are up, the
  last hour of traffic, and the speed down and up.
- **Tunnels list** (medium): three tunnels with their traffic and a button
  each (**Open**, **Pause**, **Resume**, **Reconnect**, **Copy**).
- **Connect** (small or medium): the networks you connect to, with what you
  received and sent over the last hour. The medium one has **Connect** and
  **Disconnect**.
- **Servers** (small or medium): how your servers are, those that need a look
  first, with their processor or load, memory and disk. Only servers that are
  open or monitored are read, as on the **Servers** page.
- **Tunnels dashboard** (large): your tunnels, networks and servers together,
  with **Quick share**, **Terminal** and **Pause all tunnels**.
- **Tunnels overview** (extra large): the same with an hour of traffic, plus
  your shares, open shells and what happened lately.
- **Shared**: your share's address as a QR code, its requests so far, the
  time left, and **Copy**.
- **One tunnel**: pick it in **Edit Widget**. Its traffic, connections, and
  **Open** (in its app, such as psql) and **Shell**.

Every row has a symbol (✓ up, ↗ shared, ❙❙ paused, ! failed) as well as its
colour. The widgets only read what the app writes for them; they never connect
to anything. macOS decides when they are drawn again, so their numbers can be
about five minutes old. Builds signed by a developer account have them; a build you make
yourself without one shows only a placeholder.

## What each status means

| Status | Shape | Meaning |
| --- | --- | --- |
| **Up · 2 h** | check mark | Connected, and every forward is listening. |
| **Connecting…** | circling arrows | ssh has started and is logging in. |
| **Reconnecting in 40 s** | circling arrows | The connection dropped. Tunnels tries again after the [wait](staying-unbanned.md#reconnecting). |
| **Waiting 6 min · login limit** | clock | This server has had 3 logins in the last 10 minutes. Tunnels holds back until the oldest of them is more than 10 minutes old. |
| **Waiting for the network** | crossed-out Wi-Fi | The Mac is offline or asleep. As soon as the network is back, a connection that survived goes on without a new login, and any other is made again. |
| **Ready · connects when used** | bolt circle | An on-demand tunnel, waiting for an app to connect. Nothing is wrong. |
| **Held on this network** | crossed-out Wi-Fi | Its network rule doesn't allow this network. It starts when you join one that is. |
| **Paused** | pause circle | You paused it. |
| **Stopped** | warning triangle | Stopped for good until you act. The window says why. See [Troubleshooting](troubleshooting.md). |

## Log and history

**Log**, or **Tunnels › Log and History** in the menus, opens a window with
every tunnel in a sidebar. For the selected tunnel it shows:

- **Last 24 hours:** a bar that is green while the tunnel was up, red while
  it was down and grey while it was paused. It is faint where Tunnels was not
  running or your Mac had no network. Next to it is a summary, such as "96% up · 3 drops · longest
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
  key twice. The notification has **Reconnect** and **Show log** buttons. For
  a locked key it has **Unlock key** instead of **Reconnect**.
- **A tunnel is back** after being down for more than 5 minutes.
- **A long command ended** in a session you aren't looking at. You choose how
  long: 10 or 30 seconds, 1 or 5 minutes. This needs a shell that marks its
  commands: see [Commands](#commands).
- **A program on a server needs you**, such as a coding agent waiting for an
  answer. At most one a minute for each session.
- **A disk is nearly full**, a container has a problem, a Proxmox node is
  offline or, if you turn it on, an ESXi host can't be reached, once each. A server's panel under [Servers](#servers) has the switches.
- **An update is available**, once per version. If macOS blocks it, Tunnels
  sends it once you allow notifications.

Short drops that fix themselves never notify. When several tunnels stop at
once, you get one notification for all of them. You can turn each kind of
notification off in **Settings › General**.

macOS can block all of them. **Settings › General** then says so, and **Open
System Settings…** takes you to the switch that allows them.

## Settings

⌘, opens Settings in the window. The search field finds a page by the
settings on it, and ⌘K finds a single setting.

| Page | What's there |
| --- | --- |
| **General** | **Open at login** (starts Tunnels without opening the window), which notifications you get, **Import** and **Export** the tunnel list, with key paths but never the keys or share passwords (see [Files](files.md#import-and-export)), and **Add servers from ~/.ssh/config**. |
| **Appearance** | The look (match the Mac, light or dark), the terminal's theme and font, keeping sessions with tmux or zellij, what happens to your sessions after a restart, the menu bar icon, the Dock icon, and what a click on the menu bar icon does. |
| **Shortcuts** | The keys that work from any app, the ones in the window, and `tunnels://` links. |
| **Open with** | Which app opens each service, your own rules, and whether new ports on the server are offered. |
| **Keys and logins** | Every key your tunnels use, and whether each is ready, has a passphrase that is unlocked, or still needs unlocking. Agent keys show whether the agent offers them right now. |
| **AI** | **AI in Tunnels**: connect ChatGPT, Grok, a model on this Mac or on your own server, or an API key; choose the model, where AI may help, and what a question may include. See [AI in Tunnels](ai.md). **Agents that use Tunnels**: connect Claude Code, Codex or Grok Build with one click, see what they may do and what they did lately. See [AI agents](agents.md). |
| **Advanced** | **Keep the Mac awake while sharing**. **Install** puts the `tunnels` command in `~/.local/bin`, with no administrator password. **Diagnostics** copies a report for a bug report: versions, each tunnel's setup and state, recent events and ssh's last lines. With **Include tunnel, server and user names** off (the default), names, IP addresses, key paths, key fingerprints and your home folder are replaced, so it is safe to post. It never contains keys or passphrases. **Show in Finder** shows `tunnels.json`. |
| **About and updates** | The version, **Check now**, **Check for updates automatically**, and links to releases, the documentation and the issue tracker. Updates are signed; Tunnels verifies the signature before installing. |

Tunnels looks for a new version every 6 hours. When there is one, you see it
in four places, and the first three don't need macOS's notifications:

- a card at the bottom of the sidebar, with **Install…** and **What's new**;
- a blue dot at the top left of the menu bar icon;
- a line in the menu, with the same two buttons;
- one notification per version.

The × on the card is **Not now**: the card and the dot go away until the next
version, and the line in the menu stays.
