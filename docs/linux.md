# Tunnels on Linux

Tunnels on Linux is four small pieces:

- **tunnelsd**, a background service (a systemd user unit) that runs your
  tunnels with exactly the same rules as the Mac app;
- **tunnels**, the command, with a full-screen terminal interface
  (`tunnels ui`);
- on a desktop, **the window** (`tunnels-app`, a package of its own): your
  tunnels, and terminal sessions on your servers (see [The window](#the-window));
- on [Omarchy](https://omarchy.org) 4.6 and later, a **bar plugin**: an icon in
  the top bar and a panel in Omarchy's own style that follows your theme.

<img src="images/linux-panel.png" width="460" alt="The Tunnels panel in the Omarchy bar: five tunnels with their state, route and a switch each; the selected one shows its server, its service check and the Reconnect, Open, Edit and Log buttons">

It runs on x86_64 and arm64, with systemd and OpenSSH, on Omarchy, Arch,
Ubuntu 22.04, Debian 12 and newer. Every change is installed and run on each
of those Ubuntu and Debian versions, and run on Arch. The bar plugin needs
Omarchy 4.6 or later (the Quickshell bar); on other desktops (GNOME, KDE,
Xfce, Cinnamon…) Tunnels puts a menu in the top bar instead (see [The tray menu](#the-tray-menu-gnome-kde-xfce)).

## Install

Pick the way that fits your system. Each one gives you the same `tunnels`
and `tunnelsd`; only where the files go differs.

| System | Install with |
| --- | --- |
| Ubuntu, Debian, Mint, Pop!_OS | the APT repository, or the `.deb` |
| Omarchy, Arch | the one-line installer |
| A server with no desktop | the one-line installer: it leaves out the window |
| Another system with systemd and glibc 2.35 | the one-line installer may work, but we don't test it |

The downloads on
[Releases](https://github.com/k4but0s4n/tunnels/releases/latest), where `CPU`
is `x86_64` (Intel and AMD) or `arm64`:

| File | What it installs |
| --- | --- |
| `Tunnels-X.Y.Z-linux-desktop-CPU.tar.gz` | The window, the service and the command |
| `tunnels_…deb` and `tunnels-app_…deb` | The service and the command, and the window, as Debian packages |

### Ubuntu and Debian

Add the Tunnels repository once, and updates then come with your system's own:

```bash
curl -fsSL https://k4but0s4n.github.io/tunnels/tunnels.asc | sudo tee /etc/apt/keyrings/tunnels.asc >/dev/null
echo "deb [signed-by=/etc/apt/keyrings/tunnels.asc] https://k4but0s4n.github.io/tunnels stable main" | sudo tee /etc/apt/sources.list.d/tunnels.list >/dev/null
printf 'Package: *\nPin: origin k4but0s4n.github.io\nPin-Priority: -1\n\nPackage: tunnels tunnels-app\nPin: origin k4but0s4n.github.io\nPin-Priority: 500\n' | sudo tee /etc/apt/preferences.d/tunnels >/dev/null
sudo apt-get update
sudo apt-get install -y tunnels
systemctl --user enable --now tunnels
```

Your system trusts the key for this repository only, and the third line lets
the repository install nothing but Tunnels' own packages. The key stays on the
maintainer's own computer, never on GitHub.

**Without the repository:** download `tunnels_X.Y.Z-1_amd64.deb` (or
`_arm64.deb`) from
[Releases](https://github.com/k4but0s4n/tunnels/releases/latest), then:

```bash
sudo apt install ./tunnels_X.Y.Z-1_amd64.deb
systemctl --user enable --now tunnels
```

It puts `tunnels` and `tunnelsd` in `/usr/bin` and the unit in
`/usr/lib/systemd/user`, and pulls in the OpenSSH client. The service runs as
you, with your keys, so each person who uses Tunnels on the computer starts
it for themselves with the `systemctl --user` line (no sudo). To remove it:
`sudo apt remove tunnels` (your `~/.config/tunnels` stays).

### The window, on Ubuntu 24.04, Debian 13 and newer

```bash
sudo apt-get install -y tunnels-app
```

Then open **Tunnels** from your apps, or run `tunnels app`. If you added the
repository before 3.6, run its third line above once more first: it now lets
the repository install `tunnels-app` too. Without the repository, download
`tunnels-app_X.Y.Z-1_amd64.deb` (or `_arm64.deb`) beside the `tunnels` one and
give both to `apt install`.

It needs GTK 4.14, libadwaita 1.5 and VTE 0.76, so Ubuntu 22.04 and Debian 12
keep `tunnels ui`.

On Arch and Omarchy, the one-line installer adds it with everything else, in
your home folder, once the libraries it needs are there:

```bash
sudo pacman -S --needed gtk4 libadwaita vte4 libsecret
curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh | sh
```

On Omarchy the window's `install.sh` also binds **Super + Ctrl + Alt + K**
(Connect or find) and **Super + Ctrl + Alt + S** (Quick share), in a marked
block in `~/.config/hypr/bindings.lua`; `--no-keys` leaves that file alone. On
other desktops, give `tunnels-app --find` and `tunnels-app --quick-share` a key
in the keyboard settings.

### From the .rpm

Up to 3.4.1 there was an `.rpm` for Fedora, RHEL and openSUSE. There is no
newer one, and `tunnels update` can't update it. To move to the one-line
installer, which should run on a current Fedora but isn't tested there:

```bash
systemctl --user disable --now tunnels
sudo dnf remove tunnels        # openSUSE: sudo zypper remove tunnels
```

Then install it as below. Your tunnels stay in `~/.config/tunnels`.

### Omarchy and Arch, in one line

```bash
curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh | sh
```

[`get.sh`](../linux/get.sh) downloads the latest release for your processor,
checks its signature and SHA-256, and runs its `install.sh`, which works in your home
folder only and never asks for sudo. On Omarchy it also adds the bar panel.
Where the window can't run, such as on a server, it says so and installs the
command and the service.
Run the same line again, or `tunnels update`, to update. Options go after `sh -s --`, for example
`… | sh -s -- --no-omarchy`.

### From the release download (.tar.gz)

What `get.sh` does, by hand. Download
`Tunnels-X.Y.Z-linux-desktop-x86_64.tar.gz` (or `-arm64`) from
[Releases](https://github.com/k4but0s4n/tunnels/releases/latest), check it
against the `.sha256` next to it, then:

```bash
tar xzf Tunnels-X.Y.Z-linux-desktop-x86_64.tar.gz
cd Tunnels-X.Y.Z-linux-desktop-x86_64
./install.sh
```

Without a desktop, delete its `window` folder first.

The `.sha256` shows that the download is complete, not who made it. For that,
check its `.sig`, as `get.sh` does: see
[Downloads](privacy-and-security.md#downloads).

Swift is built into the binaries, so nothing else is needed. `install.sh`
puts everything in your home folder:

| What | Where |
| --- | --- |
| `tunnels`, `tunnelsd` | `~/.local/bin` |
| The service | `~/.config/systemd/user/tunnels.service`, enabled and started |
| Omarchy bar plugin | `~/.config/omarchy/plugins/k4but0s4n.tunnels`, enabled on the right of the bar |
| Omarchy key | **Super + Ctrl + U** opens the panel (a marked block in `~/.config/hypr/bindings.lua`) |
| Omarchy window | `tunnels ui` opens as a floating window (a marked block in `~/.config/hypr/hyprland.lua`) |

`./install.sh --no-omarchy` skips the Omarchy parts. Running it again
updates everything in place and restarts the service.
`./install.sh --uninstall` removes it all (your tunnels stay in
`~/.config/tunnels`).

### Omarchy with a package

Installed with the `.deb` or the AUR? Omarchy only loads bar
plugins from your home folder, so add the panel with:

```bash
/usr/share/tunnels/install.sh --omarchy-only
```

It copies the plugin and adds the key and the window rule, and nothing
else. Run it again after an upgrade to update the panel.

### On Arch, from the AUR

Not published yet: the AUR isn't accepting new accounts at the moment. Once
it is there:

```bash
yay -S tunnels-bin
systemctl --user enable --now tunnels
```

(On Omarchy, add the panel as above.)

### From source

With Swift 6 installed:

```bash
git clone https://github.com/k4but0s4n/tunnels.git
cd tunnels
linux/install.sh
```

## Use it

### The window

<img src="images/linux-window.png" width="820" alt="The Tunnels window on Omarchy: the Terminal page, with hosts in groups and the selected host's details">

Close it whenever you like: the service keeps your tunnels up. Only your open
terminal sessions need it, so it asks first when there are any.

- **Tunnels** has every tunnel with its state, a switch, its traffic and its
  last 24 hours, the editor, **Test connection**, the log, and the server's
  ports.
- **Terminal** has your hosts, from your tunnels, from `~/.ssh/config` and
  the ones you add, in groups and with tags. A session goes over a tunnel that
  is already up when there is one, so it costs no login. Otherwise its login
  counts toward the same limit as your tunnels: 3 for a server in 10 minutes.
- **Files** shows the server's folders beside a session: upload, download,
  rename, delete, and edit a file in your own editor. See [Files](user-guide.md#files).
- **Open in VS Code…** or **Open in Cursor…**, in a host's or session's menu
  and on a folder in Files, opens it in the editor over SSH. It needs the
  editor (not just `cursor-agent`) with its Remote SSH extension. Tunnels asks
  first, and shows the lines to add to `~/.ssh/config` when the host needs an
  entry there.
- A session can be split in up to four, searched, and set to reopen in tmux or
  zellij. **Type in several** sends what you type to more than one.
- With **command marks** (bash and zsh, offered once for each server; fish 4
  has its own), each command shows whether it worked and how long it took, and
  you can copy its output.
- A host can log in with a password. It is kept in your desktop's keyring and
  counts as one try. Tunnels themselves still never use passwords.
- **Shared links** gives a port of this computer a public address, through your
  own server or a free relay, and shows the requests that reached it. **Quick
  share** (Ctrl Shift S) lists the dev servers running here. See
  [Sharing](sharing.md#in-the-linux-window).
- **Keys** has the keys in `~/.ssh`, whether each can be used now, and the ssh
  agents on this computer. **Generate key** makes one; `ssh-keygen` itself asks
  for the passphrase, in a small terminal, and Tunnels doesn't keep it.
  **Install on a server** takes two logins: one the way you log in now, to add
  the key, and one with only the key, to see that it works. An **identity** is
  a user name and its login, shared by several hosts.
- **Known servers** has what is in `~/.ssh/known_hosts`. When a server's
  identity changed, compare both fingerprints there. Tunnels never accepts the
  new one for you: once you know why it changed, **Forget this server**, and the
  next connection asks you to check it again.
- **Tunnels from a project**, in the menu, shows what a project's
  [`.tunnels.toml`](projects.md) asks for and adds its tunnels once you approve
  it. If the file changes, its group says so and shows what is different.
- When an [AI agent](agents.md) wants to start a tunnel, share a port or suggest a
  new tunnel, the window asks you. Enter alone never says yes, so what you type in a terminal
  can't answer it. **Settings → AI** has what you always allowed.
- **An AI you connect** in **Settings → AI** helps in the same places as on the
  Mac: **Explain this** for a tunnel, a computer under **Connect** or a request to
  a shared link that failed, **Describe it** in **New tunnel** and **Share a
  port**, and **Ask** in a session. A key or sign-in for it is kept in your
  desktop's keyring. See [AI in Tunnels](ai.md).
- **Connect** uses one computer from another when it can't be reached, in both
  directions. See [Connect](#connect) below.
- **Connect or find** (Ctrl Shift K) opens anything by name: a host, a tunnel,
  a snippet, a setting. The other shortcuts are in **Settings → Shortcuts**.

<img src="images/linux-ai.png" width="820" alt="The Linux window: a tunnel that is up while nothing answers behind it, and the AI's answer on the right with the log line, the ports button and a command to put in a terminal">

It follows your desktop's light or dark look and, on Omarchy, its theme. Its
text grows with the desktop's large text setting. It also opens `tunnels://`
[links](command-line.md#links-for-shortcuts), from a bookmark or a launcher.

### Connect

<img src="images/linux-connect.png" width="820" alt="The Connect page on Omarchy, before anything is paired: use another computer from here, or let another computer use this one">

The [user guide](user-guide.md#connect) explains how to pair two computers. On
Linux:

- The background service holds the connections, so they go on with the window
  closed, and on a server without a desktop.
- **On a server**, `tunnels connect invite` makes the invitation in a terminal,
  then shows the other computer's key without its last 4 characters, and asks
  for those: read them from the other screen.
  `tunnels connect help` lists the rest. AI agents get none of these commands.
- **A firewall** may keep the other computer out. If ufw or firewalld is on,
  Tunnels says so and shows the command that lets your network in. It never
  changes a firewall.
- The part that others reach, `tunnels-receiver`, locks itself in before it
  listens: it can't open files, start programs or connect anywhere. If the
  kernel can't do that, it doesn't start.
- Its key is `~/.config/tunnels/connect/receiver.key`, for you alone. A backup
  of your home folder contains it. If someone else may have it, choose **New key
  for this computer…** and pair again.

### Networks behind your firewall

`tunnels vpn` reaches services behind a firewall with OpenVPN, such as OPNsense,
without root and without changing this computer's network:

```bash
tunnels vpn add Home home.ovpn
tunnels vpn service Home Elasticsearch=https://192.168.1.20:9200
tunnels vpn connect Home
```

The profile with its key is then in `~/.config/tunnels/networks`, for you alone; a
backup of your home folder contains it. The password is saved there only with
`tunnels vpn connect Home --keep-password`. Without a profile file, use
`tunnels vpn add Home --server vpn.example.com`. More in the
[user guide](user-guide.md#networks-behind-your-firewall). The window doesn't show
these networks yet.

### In the Omarchy bar

The icon shows all your tunnels at a glance, by shape as well as colour:

| Icon | Meaning |
| --- | --- |
| Arch | Every tunnel that should be up is up |
| Arch with a pulsing dot | One is connecting or waiting to reconnect |
| Arch with **!** | One stopped and needs you (it says why) |
| Arch with two bars, dim | Everything is paused |
| Arch struck through, dim | The service is not running |

- **Click** (or **Super + Ctrl + U**): the panel. Each tunnel has a switch to
  pause or resume it, a live status ("Up · 2 h 14 m", "Retry in 11 s") and
  its route. The selected one shows the server, the service check and
  **Reconnect**, **Open** and **Log**.
- **+** (or `n`) opens the new-tunnel form right in the panel: paste the ssh
  command you'd type and the fields fill in, or pick the kind and fill in the
  server, key and ports. Checks run as you type. A server this computer
  doesn't know yet shows its fingerprint before the tunnel starts. **Edit**
  (or `e`) opens a tunnel in the same form.
- **Log** (or `l`) opens the tunnel's log and history in the panel: the last
  24 hours as a bar ("96% up · 2 drops · longest 18 min"), what happened in
  plain words, and ssh's own output, with **Copy**. The service keeps the
  24-hour history in `~/.config/tunnels/history.json`.
- **The gear** (or `,`) opens Settings: start with your session,
  notifications, diagnostics for a bug report (names hidden unless you ask),
  the keys your tunnels use and whether each is ready, and About. Settings
  live in `~/.config/tunnels/settings.json`.
- **Right click** on the bar icon: `tunnels ui`.

<p>
<img src="images/linux-new-tunnel.png" width="300" alt="The new-tunnel form in the panel: a pasted ssh command filled in the kind, name, server, key and ports; the checks say the port is free, the key is ready and the server is new, with its fingerprint to check on save">
<img src="images/linux-log-history.png" width="300" alt="A tunnel's log and history in the panel: the last 24 hours as a bar, 97% up with 2 drops, what happened, the ssh output with Copy, and the ssh command">
<img src="images/linux-settings.png" width="300" alt="Settings in the panel: start with your session, the two notification switches, the daily update check with an Update button, diagnostics for a bug report, and the tunnel list">
</p>

- **Middle click:** pause or resume everything.

The panel works with the keyboard: `j`/`k` or the arrows move, `Enter`
pauses or resumes, `a` pauses or resumes the selected tunnel's group, `r`
reconnects, `o` opens, `l` shows the log and history, `n` adds a tunnel, `,`
opens Settings, `Esc` goes back or closes.

**Groups:** give a tunnel a group in the form (Work, Home lab…). The panel
shows tunnels under their group with how many are up, and a switch that
pauses or resumes the whole group.

### In a terminal (any desktop)

<img src="images/linux-tui.png" width="720" alt="tunnels ui in a terminal: three tunnels up, the selected one's server, key and forward, its history, and the keys along the bottom">

`tunnels ui` (or plain `tunnels` in a terminal) is the full-screen interface,
and the way to use Tunnels on GNOME, KDE and other desktops. **n** opens the
new-tunnel form (the panel's **+** opens it too): pick the kind, fill in the
server, key and ports, or paste the ssh command you'd type and the fields fill
in. Checks run as you type, and saving a tunnel to a server this computer
doesn't know yet shows its fingerprint first. **e** edits a tunnel in the same
form. **S** shares a port of this computer through a free relay (with a
password if you want one), and **c** opens a shell on the selected tunnel's
server, over its own login when it's up. It draws with your terminal's 16
colours, so it follows the Omarchy theme too. Press `?` there for every key.

```
tunnels list                  Each tunnel and its state (--json for scripts)
tunnels add NAME -- ssh …     Add a tunnel from the ssh command you'd type
tunnels import [HOST…]        Bring in Host entries from ~/.ssh/config (paused)
tunnels pause NAME            Pause one (resume, reconnect work the same way)
tunnels pause @GROUP          Pause every tunnel in a group (resume too)
tunnels group NAME GROUP      Put a tunnel in a group (--none: no group)
tunnels pause-all             Pause every tunnel (resume-all)
tunnels ssh NAME [--tmux]     A shell on its server: over the tunnel's own
                              login when it's up, else one login (--zellij too)
tunnels test NAME             One test login, within the login limit
tunnels explain NAME          Why it doesn't work, from the AI you connected
                              (--show: only print what would be sent)
tunnels trust NAME            Check and trust a server's identity, once
tunnels edit NAME             Edit a tunnel as JSON in $EDITOR
tunnels log NAME [-f]         Its history and ssh's own output
tunnels diagnostics [--names] A report for a bug report (names hidden)
tunnels remove NAME           Delete it (kept 30 days: tunnels removed)
tunnels restore NAME          Put a removed one back, paused
tunnels completion SHELL      Completion for bash, zsh or fish
tunnels watch                 One JSON line per change (what the bar uses)
tunnels update [--check]      Install the latest version (see Updates)
tunnels ui [--new|--import]   The full-screen interface
```

For example:

```bash
tunnels add "Cloud web" -- ssh -N -L 9443:localhost:9443 deploy@server.example.com
```

### Notifications

tunnelsd tells you when a tunnel stops for good (with **Reconnect** and
**Show log** buttons on Omarchy) and when one comes back after a long time
down. Everything else (a dropped connection that comes back) stays quiet.
On Omarchy they go through Omarchy's own notifications; elsewhere through
`notify-send` (the `libnotify-bin` or `libnotify` package). With the window
installed, a click opens it at that tunnel. Either kind can
be turned off in the panel's Settings, or in `~/.config/tunnels/settings.json`:

```json
{ "checkUpdates" : true, "notifyBack" : true, "notifyStops" : true }
```

## The tray menu (GNOME, KDE, Xfce…)

On desktops other than Omarchy, `tunnels tray` shows Tunnels in the top
bar: a line with what needs you ("2 up · 1 needs you"), each tunnel with its
state and a submenu (Pause, Resume, Reconnect, Open its page, Open a
shell on the server), then **Share a
port…**, **Pause all**, **Open Tunnels** (the window, or `tunnels ui` in your terminal without it) and
**Quit**. Every state has a symbol as well as a colour: ✓ up, ❙❙ paused,
! failed, … waiting.

`install.sh` and the .deb package start it at each login (an entry in
`~/.config/autostart` or `/etc/xdg/autostart`). It only shows what the
service knows and sends it the same requests as `tunnels`, so quitting the
menu stops no tunnel.

KDE, Xfce, Cinnamon, MATE and Budgie show it as is. GNOME needs the
**AppIndicator and KStatusNotifierItem Support** extension; Ubuntu ships it,
and elsewhere it's in your distribution's packages (often
`gnome-shell-extension-appindicator`). Without a tray, `tunnels tray` says so
and stops.

## Updates

Once a day tunnelsd asks GitHub which release is the latest (one request
to `github.com/k4but0s4n/tunnels/releases/latest`, the same one a browser
makes; nothing about you or your tunnels is sent). When there is a newer
one, you get one notification for it (with an **Update** button on
Omarchy), the panel shows **Tunnels X is available**, and so do
`tunnels list` and `tunnels ui`. Turn the check off in the panel's
Settings, or set `"checkUpdates" : false` in `settings.json`.

To update, press **Update** in the panel, **U** in `tunnels ui`, or run:

```bash
tunnels update           # install the latest version
tunnels update --check   # only look
```

It updates the way you installed Tunnels:

| Installed with | `tunnels update` |
| --- | --- |
| `get.sh` or the `.tar.gz` | Downloads the new release, checks its signature and runs its `install.sh`, in your home folder, without sudo |
| The APT repository | Runs `apt-get update` and installs the new version with `apt-get` (sudo asks for your password) |
| The `.deb` | Downloads the new `.deb`, checks its signature and installs it with `apt-get` (sudo asks for your password) |
| The AUR | Tells you to use your AUR helper (`yay -Syu tunnels-bin`) |

After a package update it restarts the service and, on Omarchy, updates the
bar panel. Your tunnels reconnect once, which stays well inside the login
limit. After `sudo apt upgrade` instead, restart the service yourself:
`systemctl --user restart tunnels`. Started from the panel or a notification, it opens in a terminal, so
it can ask for your password. `--yes` skips the question.

## Keys and the ssh agent

Each tunnel uses exactly one key file. If that key has a passphrase, it must
be unlocked in your ssh agent first: Tunnels never asks for a passphrase and
never starts a login that would fail. On Omarchy, turn on the agent in
**Setup → Security → SSH Agent**; GNOME and KDE start one for you. Then,
once per login:

```bash
ssh-add ~/.ssh/id_ed25519
```

A tunnel whose key is locked stops with "…has a passphrase and is not unlocked
in your ssh agent" without contacting the server. In the window, **Unlock
key…** asks for the passphrase in a small terminal and then starts the tunnel
again. The notification has the button too.

### What's on the server

`tunnels ports NAME` lists what listens on the tunnel's server, in one
login, and `tunnels forward NAME PORT` adds a forward to one of them. In
`tunnels ui`, press `f` on a tunnel, pick a port and press ↵.

### Sharing a port

`tunnels share NAME 3000 --url share.example.net --for 8h` shares port 3000
on this computer at that address, through NAME's server. In the window, use
**Shared links → Share a port**. See [Sharing](sharing.md).

### On demand and Wi-Fi rules

`tunnels on-demand NAME 10` and `tunnels networks NAME only Home` work the
same as on the Mac (see [When it connects](user-guide.md#when-it-connects));
the forms in `tunnels ui` and the Omarchy panel have **On demand** and
**Wi-Fi** fields. The service reads the Wi-Fi name with `nmcli`, or
`iwgetid` or `iw` when NetworkManager isn't there; `tunnels wifi` shows what
it reads. A tunnel waiting on demand or held by a rule shows a hollow
square in the Omarchy panel and `○` in `tunnels ui`.

## Staying unbanned

The Linux service uses the same core as the Mac app, so every rule in [Staying
unbanned](staying-unbanned.md) holds unchanged: one key per tunnel and no ssh
config file read, at most 3 logins per server in 10 minutes (10 on your own
network), a tunnel stops after 2 refused logins, a locked key is caught before
ssh runs, and a server's identity is never accepted automatically (`tunnels
trust` shows its fingerprint and asks you).

## Files

| What | Where |
| --- | --- |
| Your tunnels | `~/.config/tunnels/tunnels.json` |
| Tunnels removed in the last 30 days | `~/.config/tunnels/removed.json` |
| Settings (notifications) | `~/.config/tunnels/settings.json` |
| The last 24 hours, for the history bar | `~/.config/tunnels/history.json` |
| Control socket | `$XDG_RUNTIME_DIR/tunnels.sock` |
| Service log | `journalctl --user -u tunnels` |

## Uninstall

- **.deb:** `systemctl --user disable --now tunnels`, then `sudo apt remove tunnels`.
  To remove the repository too: `sudo rm /etc/apt/sources.list.d/tunnels.list
  /etc/apt/preferences.d/tunnels /etc/apt/keyrings/tunnels.asc`
- **The one-line installer or the .tar.gz:** `./install.sh --uninstall`
  from the download folder, or in one line:
  `curl -fsSL https://raw.githubusercontent.com/k4but0s4n/tunnels/main/linux/get.sh | sh -s -- --uninstall`.
  It stops and removes the service, the binaries, the plugin and the marked
  blocks in your Hyprland config.

Your tunnels stay in `~/.config/tunnels` either way.

## Troubleshooting

- **The bar icon is struck through.** The service isn't running:
  `systemctl --user enable --now tunnels`, or press **Start the service** in
  the panel. `journalctl --user -u tunnels` says why it stopped.
- **"…not unlocked in your ssh agent".** Press **Unlock key…** in the window,
  or run `ssh-add` with that key (see above). If you use the Omarchy agent and
  the service started before you
  turned it on, restart it: `systemctl --user restart tunnels`.
- **"This computer doesn't know the server yet".** Run `tunnels trust NAME`
  (or press `i` in `tunnels ui`) and compare the fingerprint with the one
  your server's admin gives you.
- **"version `GLIBC_2.35' not found".** The system is older than Debian 12
  or Ubuntu 22.04, which Tunnels doesn't support.
- **The panel doesn't show up in the bar.** `omarchy plugin list` should list
  `k4but0s4n.tunnels` as enabled; if not, `omarchy plugin enable
  k4but0s4n.tunnels`.
