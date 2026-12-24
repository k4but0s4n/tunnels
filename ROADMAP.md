# Tunnels roadmap

Tunnels is an **open-source Mac and Linux app for people**, not for
companies: one person, their own computer, their own servers and keys. It
stays a client only. There is no server component, account, cloud service or
telemetry, and it has no admin features.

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
| 3.0 | A full Mac app with one window: split view, 31 terminal themes, a theme for each host |
| 3.1 | One list of hosts, each of them editable, with a filter for groups and tags, text size with ⌘+ and ⌘−, and long terminal output copied whole |

The [changelog](CHANGELOG.md) has the details.

## Next

**3.3, for the work itself**

- **A sidebar you can make wider** (Mac): drag its edge, so long host names
  fit.
- **Tell me when it's done, or needs me** (Mac): a notification when a long
  command ends, or an agent on the server waits for an answer, in a session
  you aren't looking at.
- **Open a server's folder in VS Code or Cursor** (Mac).
- **Jump between commands** in a session, and copy one command's output (Mac).
- **New ports on a server that is a Mac.**

**3.4**

- **Type in several sessions at once**, with a clear warning while it's on
  (Mac).
- **Project tunnels that start in their folder**, once you have approved the
  project's file.

**Also next**

- **`tunnels-bin` on the AUR.** The package is ready; the AUR isn't accepting
  new accounts at the moment.
- **Package repositories for Linux**, so updates come with the system's own:
  an APT repository (or a PPA) and a Fedora COPR.
- **Homebrew's own list** (homebrew/cask), once Tunnels qualifies. Until then
  it installs from our tap.
- **A check on real hardware before each release:** lid closed, Wi-Fi off and
  on, a change of network, a wrong key against a server with fail2ban, a
  crash and restart.

## Later, if people ask

- **The terminal on Linux**, in a window like the Mac's.
- **Kubernetes:** forwards that come back when a pod restarts.
- **Translations** by the community.
- **Security keys:** say plainly when a key is waiting for a touch.
- **Pictures of the app compared in the checks**, so a change to how it looks
  is seen in the pull request.

## Out of scope, on purpose

Windows, MDM and managed settings, team sharing of tunnel lists, SSH
certificate authorities, audit logs, any server or sync service run by the
project, and telemetry.
