# Troubleshooting

Every message below is shown by Tunnels exactly as written. Find yours, then
do what the **What to do** column says. If none fits, open the tunnel's
[log](user-guide.md#log-and-history). It shows ssh's own output.

## The tunnel stopped

| Message | What it means | What to do |
| --- | --- | --- |
| The server refused the key. Check the key and user, then press Reconnect. | The server refused the key twice within 10 minutes. Tunnels stopped trying, to avoid a ban. | Check the user name, and that the key's public half is in `~/.ssh/authorized_keys` on the server: **Test connection…** can put it there with **Add my key**. Then press **Reconnect now**. |
| The server's identity (host key) has changed. … | The server shows a different key than the one in `~/.ssh/known_hosts`. This can mean the server was reinstalled, or that someone is intercepting the connection. | Check with whoever runs the server. Only if the change is expected, run the `ssh-keygen -R …` command from the message, connect once in Terminal to accept the new key, then press **Reconnect now**. |
| This Mac does not know the server's identity (host key) yet. … | The server is not in `~/.ssh/known_hosts`. | Press **Check its identity** in the tunnel's details, compare the fingerprint with the server's, then press **It matches**. Behind a jump host, run the `ssh -J … -p …` command from the message in Terminal instead. |
| The key id_ed25519 has a passphrase and is not unlocked. … | The key has a passphrase, and neither the agent nor the Keychain has it. | Press **Unlock key…** and type the passphrase in the Terminal window that opens; the tunnel then starts by itself. Or run `ssh-add --apple-use-keychain ~/.ssh/id_ed25519` once, then press **Reconnect now**. |
| No key file is chosen. Edit the tunnel and pick one. | The tunnel has no key. | **Edit…** the tunnel, then choose a key. |
| The key file … is missing or cannot be read. … | The key was moved, deleted, or its permissions changed. | **Edit…** the tunnel and choose the key again. Check it with `ls -l`; it should be mode 600. |
| Local port 9443 is already used by node (process 4312). … | Another program, or another copy of the tunnel, is listening on that port. The message names it when it can (a program of another user shows as "another program"). | Quit that program, or **Edit…** the tunnel and take the free port it offers. Or run `lsof -nP -iTCP:9443 -sTCP:LISTEN` (Mac) or `ss -ltnp 'sport = :9443'` (Linux) to find it. |

## The tunnel keeps retrying

These fix themselves. Tunnels waits, then tries again.

| Message | What it means |
| --- | --- |
| Reconnecting in 40 s | The connection dropped. The next try follows after the [wait](staying-unbanned.md#reconnecting). |
| Waiting 6 min: 3 logins to server in the last 10 minutes. … | The [login limit](staying-unbanned.md#at-most-3-logins-per-server-in-any-10-minutes) is reached (10 instead of 3 for a server on your own network). The wait ends when the oldest of those logins is 10 minutes old. |
| Waiting for the network | The Mac is offline or asleep. It goes on by itself when the network is back. |
| The server's port 8080 is already in use, often by an old connection that has not closed yet. … | A reverse forward cannot listen yet, usually because the server still holds the old connection. It is freed within a few minutes. If it never is, find what holds the port on the server. |
| The server closed the connection before login. … | The server may be busy, or it may be limiting connections from your address. Tunnels retries slowly. If it lasts, ask the server's admin whether your address is blocked. |

## Nothing answers

The tunnel says **Up, but no answer**, or an app says that the connection was
closed at once. The tunnel works; the service behind it doesn't reply.

1. Open **Server's ports** in the tunnel's details. If the port isn't in the
   list, the service isn't running, or it runs on another port.
2. On the server, look at the service, for example with `systemctl status
   postgresql` or `docker ps`, and start it.
3. If the port is listed with another address than `localhost`, put that
   address in the forward: **Edit…**, then the forward's pencil.
4. Open the [log](user-guide.md#log-and-history):

| ssh says | What it means |
| --- | --- |
| open failed: connect failed: Connection refused | Nothing listens on that port there. See 1 and 2. |
| open failed: administratively prohibited | The server doesn't allow forwards. Its `sshd_config` needs `AllowTcpForwarding yes`, and `PermitOpen` must not leave this port out. |
| open failed: connect failed: Name or service not known | The server can't find the forward's address. Check its spelling, as seen from the server. |

If you connected an [AI](ai.md), **Explain this** reads the log for you.

## Networks

For [networks behind a firewall](networks.md), under
**Connect › Networks**. **Log** under the network's three dots shows what OpenVPN said.

| Message | What to do |
| --- | --- |
| The server did not accept the sign-in. … | Check the user name and password, and type a new one-time code if you use them. Tunnels forgot the saved password and waits for you, so that you are not locked out. |
| … does not answer. … | The server has to be reachable from outside: its firewall needs a rule that lets its OpenVPN port in, often UDP 1194. Check the address, the port, and UDP or TCP under **Edit… › Server**. If your home address changes, use a dynamic DNS name. A server with a TLS key stays silent until you give that key. |
| The name in … could not be found. … | Check the spelling, and that the name has an address: `dig +short vpn.example.com`. |
| … could not prove that it is your server, … | Its certificate is not the one that you trusted. If you renewed it, choose **Edit…** and compare it again, or choose the new CA or profile. If you didn't, don't connect. |
| This profile needs another file … | Export the profile again with everything in one file, often called "inline" or "File only". |
| This profile asks to run a program … | Tunnels never does that. Ask for a profile without that line. |
| The private key in this profile has a passphrase, … | Export the profile again without one. |
| An administrator has to allow this once more, … | Press **Allow…** in the network's card and confirm in macOS's window. |
| It could not be turned on. Another VPN may have all traffic … | Turn the other VPN off: only one can have all traffic. |

**It is connected, but a service doesn't answer.**

| Its row says | What it means |
| --- | --- |
| Nothing listens there | The server was reached, but not a program on that port. Check the port, and that the service listens on more than its own `localhost`. |
| No answer | Most often a firewall rule is missing: the server has to let OpenVPN's clients reach that address and port. The server there may also be off. |
| Name not found | Use its IP address, or a name that the DNS there knows. |
| Port in use here | Another program on your computer has that port. **Edit…** the service and choose another **Port here**. |

**Open shows an error page, such as 403 or 404.** The service's own page isn't the first
one. **Edit…** it and add the page to its address: `http://192.168.1.20:8080/admin/`.

**Whole network is on, but only some addresses answer.** Two things decide that. Under
**Edit… › Routing**, the list has to hold the network. And the firewall there needs a rule
that lets OpenVPN's clients reach it, for every protocol you use and not only TCP.

**With a full tunnel, the internet doesn't work.** The server gets that traffic and has to
pass it on. On its firewall, that takes two things: a rule that lets OpenVPN's clients
reach any address, and source NAT (also called outbound NAT or masquerading) for their
network on the internet side. Until then, choose **Split tunnel**.

**My internet stopped when the VPN dropped.** That is the protection of a full tunnel: the card
says **Your internet waits for the tunnel**. To sign in to a hotel or café Wi-Fi first, choose
**Pause for 5 minutes…** there. To do without it, untick **Block what tries to leave outside the
tunnel** under **Edit… › Routing**, or turn the network off.

**Something near me can't be reached any more.** If the card asks **Are you at … now?**, say yes when
you are. If a full tunnel is on, look at **Keep printers and other local devices reachable** under
**Edit… › Routing**. It covers private addresses on the network you are on, not those behind its router.

**Where does my traffic go?** In Terminal, `route -n get 10.40.20.42` shows `utun…` beside
"interface" for what goes through the tunnel, and for example `en0` for what doesn't.

**Names don't work there.** Under **Edit… › DNS**, choose **Remote server** or **Your own**.
"… answers only over TCP" means that the firewall there lets only TCP through: allow UDP port
53 too, on OPNsense under **Firewall › Rules › OpenVPN**. "… doesn't answer through the tunnel"
can also be the DNS server itself: a Pi-hole answers only its own network until you choose
**Permit all origins**. Your Mac keeps its own DNS meanwhile, and Tunnels asks again every
15 seconds, or once a minute while another one answers.

**I changed the server's DNS or networks, and nothing happens here.** A server sends them only when you
connect. Choose **Connect again** under the network's three dots.

**Your traffic stays at 0.** With **Whole network** off, only what you open with **Open** or at
`127.0.0.1` goes through the tunnel. A service opened by its own address doesn't, and at home that
works without the tunnel.

## Check Point SASE

For a [tenant](sase.md) under **SASE**.

| Message | What to do |
| --- | --- |
| The API key was refused. It may have expired. | Make a new one in the SASE portal under **Settings › API Support**, and choose **New API key…** under the tenant's three dots. |
| Your API key isn't allowed to read this. … | Give the key that read access in the portal. The other parts still show. |
| Your API key isn't allowed to do this. … | To change a tenant, the key needs access that changes that part, besides **Read and change** here. |
| Check Point answered with an error (…). Check where it is hosted, and the workspace. | Choose **Edit…** and compare the place and the workspace's name with the address of your portal: `example.perimeter81.com` is United States, workspace `example`. |
| The package needs Node.js 20 or later, … | Install it from [nodejs.org](https://nodejs.org) or with Homebrew, then try again. |
| That command isn't on this Mac. | Type the command's full path, or install Node.js for `npx`. |
| The MCP server ended before it answered. | Run the command in Terminal to see what it says, or choose the package file again. |
| The MCP server didn't answer in time. | The first start with `npx` has to fetch it. Try again. |
| This MCP server isn't the one for Check Point SASE, … | Use `@chkp/harmony-sase-mcp`, or Check Point's package for SASE. |
| Check Point asks to wait … | Too many questions in a short time. Tunnels asks again later by itself. |
| Check Point can't be reached from here. | Check your internet connection. With a full tunnel on, the network has to pass internet traffic on. |
| Check Point didn't answer, so the change may have been made or not. … | Look at the tenant with **Check now** before you send it again. |

**A gateway says "Not reported".** Check Point's answer doesn't say how it is. That isn't a failure.

**Somebody else changed the rules.** Tunnels shows what they did. **Put mine on top of the new rules**
makes your changes again on the newer list, and **Discard mine** drops them.

## AI

| Message | What to do |
| --- | --- |
| Usage limit reached | Your plan has no usage left for now. Wait, see **Manage usage**, or use the model on your own computer. |
| Sign in again | Open **Settings › AI** and connect it again. |
| Grok Build is here, but nobody is signed in to it. … | Run `grok login` in a terminal, then **Set up…** again. |
| … no keyring answers on this desktop. … | Install GNOME Keyring or KWallet and log in again. Ollama needs no keyring. |

## When saving a tunnel

| Message | What to do |
| --- | --- |
| Give the tunnel a name. / Enter the server's address. / Enter the user name to log in with. | Fill in that field. |
| The SSH port must be between 1 and 65535 (usually 22). | Fix the port. |
| Add at least one forward. | Add a forward under **Forwards**. |
| Local port 9443 is used twice in this tunnel. / … is already used by another tunnel. | Pick another port. |
| The server … could not be found. Check the name and your network. | Check the spelling. If you are on a VPN, connect it first. |
| … is the public half of the key. Pick the private key file (the same name without .pub). | Choose the file without `.pub`. |
| The key file … cannot be read. Check its permissions (chmod 600). | Run `chmod 600 ~/.ssh/your_key`. |

## Other problems

**Test connection stops at "Check the server's identity" and sends nothing.**
This Mac doesn't know the server yet, and ssh would refuse it. Press **Check
its identity…**.

**The menu bar icon is missing.** If the menu bar is full, macOS hides some
icons. Open Tunnels from Applications, or press ⌃⌥K, to get its window. Quit a
few other menu bar apps, or hold ⌘ and drag icons to make room. **Settings ›
Appearance** can also keep Tunnels in the Dock all the time.

**"The tunnel list could not be read, so it was set aside …"** The file
`tunnels.json` was damaged. The old file is kept beside the new one as
`tunnels.unreadable-<time>.json`. See [Files](files.md#tunnelsjson). If you
have an export, use **Import…**.

**A reverse forward listens only on the server's localhost.** The server
needs `GatewayPorts` in its SSH settings. See
[the user guide](user-guide.md#the-three-kinds-of-forward).

**The `tunnels` command says the app is not running, but it is.** The
command and the app must use the same folder. If you set `TUNNELS_HOME` for
one, set it for the other too.

**A terminal session says "Not connected".** The line below says why: the
login limit is reached, the server's identity isn't known yet, or another
session's login to the same server just failed (then this one doesn't try
too, so one mistake costs one login). Press **Try again** once it's fixed.

**Split is greyed out.** Four sessions fit in one view. Take one out with the
window button in its bar, or open the new one on its own.

**Dragging a session does nothing.** Drop it on a session that is open on the
right, on one of its halves. Without dragging: right-click a session and pick
the one to show it beside.

**A way for a Wi-Fi is never used.** Tunnels can't see which Wi-Fi your Mac is on
until you allow it: **System Settings › Privacy & Security › Location Services ›
Tunnels**. Then switch the tunnel off and on. See
[More than one way in](user-guide.md#more-than-one-way-in).

**A server under Servers says "Nothing open to it".** No tunnel or session is open to
it, so nothing reads it. Open one, or turn on
[monitoring](user-guide.md#monitor-a-server-all-the-time).

**"Docker answers only root and its group there."** The login may not use Docker, and
Tunnels never uses `sudo`. See [Containers](user-guide.md#containers).

**Proxmox refuses the token, or Tunnels does.** The token and its user both need the
role `PVEAuditor` on `/`, and nothing more. See [Proxmox and ESXi](user-guide.md#proxmox-and-esxi).

**ESXi refuses the user, or Tunnels does.** The user needs the role **Read-only** on the
host, and nothing more, also on no single machine. After too many wrong passwords ESXi
locks a user for some minutes. A host older than 8.0 U3j (build 25429389) has to be
updated first.

**A VM's IP address says "Not known".** Proxmox and ESXi only know it from a program inside
the VM: the QEMU guest agent, read on Proxmox 9, or VMware Tools on ESXi. Install and start
it there, then wait up to five minutes.

**After a sleep, "Up" shows a longer time than you expected.** The time counts from the
login. A connection often survives a sleep, and the details then say "Slept 16 min, same
connection".

**Notifications do not appear.** Allow them in System Settings →
Notifications → Tunnels. Tunnels only notifies about
[a few kinds of events](user-guide.md#notifications).

## Keys from an ssh agent

| Message | What it means | What to do |
| --- | --- | --- |
| 1Password's ssh agent isn't on this Mac (no socket at …). | The agent's socket doesn't exist. | In 1Password: Settings → Developer → turn on **Use the SSH agent**. For other agents, check the socket path. |
| 1Password's ssh agent doesn't answer. | The socket is there, but the app isn't running. | Open the app, then press **Reconnect**. |
| … doesn't offer the key … right now. | The agent is locked, or the key was removed from it. | Unlock the app or add the key back, then press **Reconnect**. No login was spent. |
| … has no keys to offer. | The agent holds no keys. | Add a key to the agent, then choose it in the editor. |

## Reporting a bug

Open an issue at <https://github.com/k4but0s4n/tunnels/issues>. Include:

- the version (**Settings › About and updates**, or `tunnels --version`);
- your macOS version;
- the report from **Settings › Advanced › Diagnostics** (or **Help › Copy
  Diagnostics** in the menus). Names, IP addresses, key paths and
  fingerprints are hidden unless you turn on **Include tunnel, server and
  user names**;
- if it's about one tunnel, what its log says (**Log** › **Copy**), with
  server and user names replaced if you prefer.

Never paste a private key. Tunnels never needs one to diagnose a problem.
For a security problem, see [SECURITY.md](../SECURITY.md) instead.
