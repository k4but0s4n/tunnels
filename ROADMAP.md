# Tunnels roadmap

Tunnels is an **open-source Mac and Linux app for people**, not for
companies: one person, their own computer, their own servers and keys. It
has no server run by the project, no account, no cloud service and no
telemetry, and it has no admin features. The one part that accepts connections
is [Tunnels Connect](docs/connect/decision.md), a receiver on the user's own
computer that is off until they turn it on.

Three goals, for every version:

1. **It feels great.** An app that looks and moves like it belongs on the
   system it runs on, with a clear state at a glance.
2. **It never gets you banned and never surprises you.** The rules in
   [Staying unbanned](docs/staying-unbanned.md) are untouchable. What a
   server sends is never trusted: each new feature says what it could do with
   it, and has tests for that, before it ships.
3. **Anyone can install it, trust it and contribute.** Signed and notarized
   releases, Homebrew, a clear licence, public checks.

## Done

| Version | What it brought |
|---|---|
| 0.8 – 0.11 | The first Mac app: onboarding, the editor, Test connection, trusting a server, log and history, keys from an ssh agent; Linux and the Omarchy panel; the MIT licence |
| 1.0 | Automatic updates and Homebrew |
| 1.1 – 1.2 | Linux packages, `tunnels update`, new versions announced in the app |
| 1.3 | Groups, Wi-Fi rules, on-demand tunnels, the hotkey, `tunnels://` links, backups and recovery |
| 2.0 | The terminal, sharing a port, project tunnels, AI agents, new ports and Open with, Shortcuts actions, widgets, Unix sockets, chains of jump hosts, a menu for GNOME, KDE and Xfce |
| 2.1 | Saved terminal hosts, identities, snippets, new widgets |
| 2.2 | A higher login limit on your own network |
| 3.0 | A full Mac app with one window: split view, 30 terminal themes, a theme for each host |
| 3.1 | One list of hosts, each of them editable, with a filter for groups and tags, text size with ⌘+ and ⌘−, and long terminal output copied whole |
| 3.3 | Done and Needs you for sessions, jumping between commands, VS Code and Cursor, a wider sidebar, a clear notice of new versions, and stricter limits on what a server's output can do |
| 3.4 | Typing in several sessions at once, project tunnels that start in their folder, and fixes for a crash in the settings and for widgets that went blank after an update |
| 3.5 | For Linux: signed downloads and an APT repository for Ubuntu and Debian; no more .rpm |
| 3.6 | Linux gets a window and a terminal like the Mac's, files beside the terminal, and a computer you can't reach can connect to your Mac |
| 4.0 | Linux level with the Mac: Files, Keys, Known servers, sharing, AI agents and projects in the window; Connect between any two computers; Unlock key and Add my key |
| 4.1 | The AI you already use helps with tunnels, the terminal, Connect and shared links: it explains a failure and fills in a form, and you press the button |
| 4.2 | Ask knows what a terminal session shows, reads what its command printed, and keeps passwords out of what an AI gets |
| 5.0 | For the Mac: how your servers are, with containers and Proxmox; workspaces, and picking up where you left off; one command on several servers; a key replaced everywhere; more than one way in; the same setup on all your Macs |
| 5.1 | For both: a port added or removed without cutting the tunnel; a new Tunnels page on the Mac; one Linux download, with the window |
| 5.2 | For the Mac: VMware ESXi beside Proxmox, with IP addresses, network traffic and Restart |
| 5.3 | Networks behind a firewall through their own OpenVPN server: chosen services, and on the Mac the whole network as a split or a full tunnel |
| 5.4 | For the Mac: Check Point SASE, to see your tenants and change them; your traffic through a network as a graph; widgets for networks and servers |
| 5.5 | For the Mac: a whole network keeps your traffic inside the tunnel on a Wi-Fi you can't trust; Keys shows your servers, their encryption and how you log in, and helps you move to post-quantum encryption and away from passwords |

The [changelog](CHANGELOG.md) has the details.

## Next

**The Mac's new parts for Linux.** Servers, workspaces and most other new parts since 5.0 are on the Mac only. Which of
them come to Linux, and in which order, isn't decided: say in an
[issue](https://github.com/k4but0s4n/tunnels/issues) what you miss most.

## AI, on the plan you already have

Optional help that suggests; you press the button. The rules for all of it:

- **Off until you connect an AI.** Until then Tunnels sends nothing. After
  that, questions go straight from your computer to the AI you chose. The
  project runs no AI service and collects nothing.
- **You see what is sent.** Problems and questions show their whole text
  first, with names and addresses replaced. Never a key, a passphrase or a
  password.
- **AI never acts.** It can't start, save, share, run or delete. A command
  goes to the prompt, not run; one that deletes can only be copied. A login
  it suggested counts toward the login limit like any other.
- **What a server prints is not trusted here either.** An answer can only
  offer buttons from a fixed list, whatever a log line says, and tests try to
  break this.

**Built, in 4.1 and 4.2:** connecting an AI (ChatGPT, Grok, a model of your own, an
API key), an explanation of a tunnel, a computer under Connect or a request
that failed, a tunnel or a shared link from a sentence, help in the terminal
that knows the session, and one-click setup for your own agents. See
[AI in Tunnels](docs/ai.md).

Claude and Google AI plans can't be used inside another app like this. Their
owners can use an API key, or use Tunnels from Claude Code or Antigravity.

## Low priority

Nothing here is planned for a version, and it can be picked up again if people ask
for it.

- **Ask about your tunnels**, planned for 4.3 until now: answers from their
  state and history, and steps with a button each, through the same code and
  limits as the normal button.
- **Linux: Unlock key in Test connection.** The window there shows only the
  unlock command. The button, and a message that names it, are written on the
  branch `claude/copy-unlock` and not merged.
- **Still to try by hand:** the same setup on two real Macs, KDE, a screen reader in the Linux window, Connect
  from Linux to a Mac, and Unlock key on Omarchy, in the Mac's Test connection
  and from the Mac's notification.
- **A check on real hardware before each release:** lid closed, Wi-Fi off and
  on, a change of network, a wrong key against a server with fail2ban, a
  crash and restart.
- **`tunnels-bin` on the AUR.** The package is ready; the AUR isn't accepting
  new accounts at the moment.
- **Homebrew's own list** (homebrew/cask), once Tunnels qualifies. Until then
  it installs from our tap.
- **Kubernetes:** forwards that come back when a pod restarts.
- **Translations** by the community.
- **Security keys:** say plainly when a key is waiting for a touch.
- **Pictures of the app compared in the checks**, so a change to how it looks
  is seen in the pull request.

## Out of scope, on purpose

Windows, MDM and managed settings, team sharing of tunnel lists, SSH
certificate authorities, audit logs (Tunnels Connect keeps a short local list of
its own events, sent nowhere), any server or sync service run by the
project, and telemetry.
