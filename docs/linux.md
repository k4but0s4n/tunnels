# Tunnels on Linux

Tunnels on Linux is three small pieces:

- **tunnelsd**, a background service (a systemd user unit) that runs your
  tunnels with exactly the same rules as the Mac app;
- **tunnels**, the command, with a full-screen terminal interface
  (`tunnels ui`);
- on [Omarchy](https://omarchy.org) 4.6 and later, a **bar plugin**: an icon in
  the top bar and a panel in Omarchy's own style that follows your theme.

Any recent x86_64 or arm64 distribution with systemd and OpenSSH works. The
bar plugin needs Omarchy 4.6 or later (the Quickshell bar); on other desktops
use `tunnels ui` and the desktop notifications.

## Install

### From a release download

Download `tunnels-X.Y.Z-linux-x86_64.tar.gz` (or `-aarch64`) from
[Releases](https://github.com/k4but0s4n/tunnels/releases/latest), check it
against the `.sha256` next to it, then:

```bash
tar xzf tunnels-X.Y.Z-linux-x86_64.tar.gz
cd tunnels-X.Y.Z-linux-x86_64
./install.sh
```

The binaries are static, so nothing else is needed. `install.sh` works in
your home folder only and never asks for sudo:

| What | Where |
| --- | --- |
| `tunnels`, `tunnelsd` | `~/.local/bin` |
| The service | `~/.config/systemd/user/tunnels.service`, enabled and started |
| Omarchy bar plugin | `~/.config/omarchy/plugins/k4but0s4n.tunnels`, enabled on the right of the bar |
| Omarchy key | **Super + Ctrl + U** opens the panel (a marked block in `~/.config/hypr/bindings.lua`) |
| Omarchy window | `tunnels ui` opens as a floating window (a marked block in `~/.config/hypr/hyprland.lua`) |

`./install.sh --no-omarchy` skips the Omarchy parts. Running it again
updates everything in place and restarts the service.

### On Arch and Omarchy, from the AUR

```bash
yay -S tunnels-bin
systemctl --user enable --now tunnels
/usr/share/tunnels/install.sh --omarchy-only
```

The package puts the binaries in `/usr/bin`, the unit in
`/usr/lib/systemd/user` and the plugin in `/usr/share/tunnels`. Omarchy only
loads plugins from your home folder, so the last line copies the plugin
there and adds the key and the window rule (and nothing else). Run it again
after an upgrade to update the plugin.

### From source

With Swift 6 installed:

```bash
git clone https://github.com/k4but0s4n/tunnels.git
cd tunnels
linux/install.sh
```

## Use it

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
- **Middle click:** pause or resume everything.

The panel works with the keyboard: `j`/`k` or the arrows move, `Enter`
pauses or resumes, `r` reconnects, `o` opens, `l` shows the log and history,
`n` adds a tunnel, `,` opens Settings, `Esc` goes back or closes.

### In a terminal

`tunnels ui` (or plain `tunnels` in a terminal) is the full-screen
interface. **n** opens the new-tunnel form (the panel's **+** opens it too):
pick the kind, fill in the server, key and ports, or paste the ssh command
you'd type and the fields fill in. Checks run as you type, and saving a
tunnel to a server this computer doesn't know yet shows its fingerprint
first. **e** edits a tunnel in the same form. It draws with your terminal's 16 colours, so it follows the
Omarchy theme too. Press `?` there for every key.

```
tunnels list                  Each tunnel and its state (--json for scripts)
tunnels add NAME -- ssh …     Add a tunnel from the ssh command you'd type
tunnels import [HOST…]        Bring in Host entries from ~/.ssh/config (paused)
tunnels pause NAME            Pause one (resume, reconnect work the same way)
tunnels pause-all             Pause every tunnel (resume-all)
tunnels test NAME             One test login, within the login limit
tunnels trust NAME            Check and trust a server's identity, once
tunnels edit NAME             Edit a tunnel as JSON in $EDITOR
tunnels log NAME [-f]         Its history and ssh's own output
tunnels remove NAME           Delete it
tunnels watch                 One JSON line per change (what the bar uses)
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

## Keys and the ssh agent

Each tunnel uses exactly one key file. If that key has a passphrase, it must
be unlocked in your ssh agent first: Tunnels never asks for a passphrase and
never starts a login that would fail. On Omarchy, turn on the agent in
**Setup → Security → SSH Agent**, then once per login:

```bash
ssh-add ~/.ssh/id_ed25519
```

A tunnel whose key is locked stops with "…has a passphrase and is not unlocked
in your ssh agent" without contacting the server.

## Staying unbanned

The Linux service uses the same core as the Mac app, so every rule in
[Staying unbanned](staying-unbanned.md) holds unchanged: one key per tunnel
and no ssh config file read, at most 3 logins per server in 10 minutes, a
tunnel stops after 2 refused logins, a locked key is caught before ssh runs,
and a server's identity is never accepted automatically (`tunnels trust`
shows its fingerprint and asks you).

## Files

| What | Where |
| --- | --- |
| Your tunnels | `~/.config/tunnels/tunnels.json` |
| Control socket | `$XDG_RUNTIME_DIR/tunnels.sock` |
| Service log | `journalctl --user -u tunnels` |

## Uninstall

```bash
./install.sh --uninstall
```

stops and removes the service, the binaries, the plugin and the marked
blocks in your Hyprland config. Your `tunnels.json` stays.

## Troubleshooting

- **The bar icon is struck through.** The service isn't running:
  `systemctl --user enable --now tunnels`, or press **Start the service** in
  the panel. `journalctl --user -u tunnels` says why it stopped.
- **"…not unlocked in your ssh agent".** Run `ssh-add` with that key (see
  above). If you use the Omarchy agent and the service started before you
  turned it on, restart it: `systemctl --user restart tunnels`.
- **"This computer doesn't know the server yet".** Run `tunnels trust NAME`
  (or press `i` in `tunnels ui`) and compare the fingerprint with the one
  your server's admin gives you.
- **The panel doesn't show up in the bar.** `omarchy plugin list` should list
  `k4but0s4n.tunnels` as enabled; if not, `omarchy plugin enable
  k4but0s4n.tunnels`.
