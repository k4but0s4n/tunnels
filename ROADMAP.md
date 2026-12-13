# Tunnels roadmap

Tunnels is an **open-source Mac and Linux app for people**, not for
companies: one person, their own computer, their own servers and keys. It stays a client only. There is no
server component, account, cloud service or telemetry, and it has no admin
features.

Three goals for 1.0:

1. **It feels great.** A menu bar app that looks and moves like it belongs on
   today's macOS: Liquid Glass, fluid motion, clear state at a glance.
2. **It never gets you banned and never surprises you.** The anti-ban rules
   that already exist stay untouchable.
3. **Anyone can install it, trust it and contribute.** Signed and notarized
   releases, Homebrew, a clear licence, public CI.

Where it stands (December 2026): the core works and is tested (60 tests,
fake-ssh integration tests, anti-ban rules). The app builds as a universal
binary, launches and quits cleanly. The UI is functional, but it's a plain
SwiftUI menu with stock controls.

Out of scope, on purpose: MDM and managed settings, team sharing of tunnel
lists, SSH certificate authorities, audit logs, any server or sync service
run by the project, and telemetry.

---

## Phase 1: Design (the heart of 1.0)

### Design direction
- **Language:** Apple's current design language, **Liquid Glass** (macOS 26
  and later). Use translucent glass surfaces, content that shows through,
  rounded and concentric shapes, and controls that float above the content.
  Follow Apple's guidance closely rather than imitating any other app.
- **Platforms:** the minimum becomes **macOS 15** (to be decided: dropping 14
  simplifies the code). Liquid Glass shows on macOS 26 and later through
  `#available` checks, and earlier versions get a clean material fallback
  (`.regularMaterial`), so nothing looks broken.
- **Tone:** calm, minimal and friendly. Status is told by shape, motion and
  words, not only by colour. Everything works in dark mode, light mode and
  the tinted and clear glass styles, and with "Reduce transparency",
  "Increase contrast" and "Reduce motion" turned on.

### 1.1 The menu bar icon
- A custom template icon (two linked rings or a tunnel arch). Its state shows
  as a small badge: a dot for some reconnecting, a slash for paused, an
  exclamation mark for failed. A gentle pulse plays while connecting, and none
  when Reduce motion is on.
- **Done when:** the four states can be told apart at 16 pt with colour turned
  off.

### 1.2 The panel (replaces the plain menu)
- The plain menu becomes a `MenuBarExtra` with `.window` style: a glass panel
  about 360 pt wide.
- **Header:** an overall state line ("3 tunnels up"), and a Pause all /
  Resume all switch.
- **Tunnel cards:** each tunnel shows its name, a readable route
  ("localhost:9443 → server:9443"), a live status pill ("Up · 2 h",
  "Reconnecting in 12 s" with a countdown ring, "Paused", "Failed") and a
  toggle to pause or resume.
- **On hover:** quick actions appear (Reconnect, Copy command, Log, Edit).
- **Click a card:** it expands in place with smooth animation to show the
  forwards, the last events, and Open in browser for HTTP ports.
- **Footer:** New tunnel (+), Settings and Quit as glass buttons.
- **Interaction:** drag to reorder cards, ⌘1…9 to toggle a tunnel, and full
  keyboard navigation.
- **Done when:** every action in today's menu is reachable in at most 2 clicks
  and works by keyboard and VoiceOver.

### 1.3 Empty state and onboarding
- **First launch:** a short welcome on a glass sheet with three steps:
  1. "Import from ~/.ssh/config" (the hosts it finds, as cards to tick).
  2. "Or create a tunnel".
  3. "How keys with a passphrase work".
- **Empty panel:** a friendly illustration and one button: "Add your first
  tunnel".

### 1.4 New and edit window, redesigned
- **Kind:** a single window with a segmented picker for the kind of tunnel
  (Forward, Reverse, SOCKS), each with a small animated diagram:
  Mac → server → service for a forward, and the arrow reversed for a reverse
  forward.
- **Checks:** run live as you type (port free, key readable, host resolves),
  shown inline with plain-word messages, not as alerts after Save.
- **Templates:** "Web app on my server", "Database", "SOCKS proxy for
  browsing", "Expose my local dev server" (reverse).
- **Test connection:** an animated step list (resolve → connect → host key →
  login → forward) that stops on the failing step with what to do next.

### 1.5 Trust a new server, with no Terminal
- **Unknown host key:** the app shows the fingerprint in a clear card,
  explains how to check it, and offers a "Trust this server" button. It then
  writes the key to `~/.ssh/known_hosts`.
- **Changed host key:** the tunnel still stops, with a red warning card. The
  app never accepts a changed key.

### 1.6 Log and history view
- **Timeline:** a readable timeline of events (started, dropped, reconnected,
  refused) with relative times.
- **Raw output:** the ssh output behind a disclosure, with search and copy.
- **Uptime:** a small bar for the last 24 h per tunnel. It's stored locally
  only.

### 1.7 Notifications
- **Buttons:** notifications get Reconnect and Show log buttons.
- **Grouping:** the same rules as today, grouped per tunnel. They respect
  Focus.

### 1.8 App icon and brand
- **App icon:** built in **Icon Composer** (layered, Liquid Glass-ready), in
  the dark, light and tinted variants.
- **Brand:** a matching DMG background, README hero image and website
  screenshot.

---

## Phase 2: Solid for everyday users

- **Keys people really use:**
  - (done in 0.11.0) Let a tunnel use 1Password, Secretive (Secure Enclave) or YubiKey agents
    by choosing the agent socket. With `-F none`, an `IdentityAgent` line in
    `~/.ssh/config` is ignored today.
  - Detect security keys that need a touch and say so plainly.
- **Health check:** (done in 0.10.0) an optional check through the tunnel (TCP or HTTP) that
  shows "Up, but the service does not answer".
- **Busy port:** (done in 1.3.0) name the app holding a busy local port, and say what to do.
- **Safe storage:** (backup done in 1.3.0) a backup of `tunnels.json` before each format upgrade, and
  a friendly recovery when the file is damaged. Removed tunnels are kept 30 days.
- **Sleep and network:** a real-hardware checklist run before each release
  (lid closed, Wi-Fi off/on, network switch, a wrong key against a fail2ban
  VPS, a reverse tunnel, a crash and restart).
- **Swift 6 strict concurrency:** fix the 2 Sendable warnings.
- **Diagnostics:** (Copy diagnostics done in 0.11.0) add `os.Logger`, and a "Copy diagnostics" button that
  removes personal details, for bug reports.
- **Command line:** (done in 1.3.0) add `tunnels status --json`, shell completion, and
  "Install command line tool" in Settings.
- **Shortcuts:** (`tunnels://` links done in 1.3.0) App Intents ("Resume Cloud web"), so tunnels work from
  Spotlight, Shortcuts and the Action button on supported Macs. App Intents
  need their metadata built by Xcode, which `swift build` does not do yet.
- **Global hotkey:** (done in 1.3.0, ⌃⌥T) a hotkey that opens the panel.

---

## Phase 3: Open source and distribution

- **Licence:** ~~MIT or GPL-3.0~~ Done: **MIT**, in `LICENSE`.
- **Community files:** `CONTRIBUTING.md` (build, test, code style, how to
  propose UI changes with screenshots), `CODE_OF_CONDUCT.md`, issue templates
  (bug, feature, "a tunnel won't connect" with the diagnostics paste), and a
  PR template.
- **CI with GitHub Actions:**
  - On every PR: build, test, the universal app build, a Linux job for the
    core, and the real-sshd tests in a throwaway HOME.
  - **Screenshot tests:** SwiftUI previews rendered in light and dark, so UI
    changes are reviewed visually.
- **Releases:**
  - Every version tag builds, signs, notarizes and staples the DMG in CI,
    using the existing `release.sh` with secrets stored in GitHub. Then it
    publishes a GitHub Release with notes.
  - A one-time check on a clean Mac that there is no Gatekeeper warning.
- **Updates:** Sparkle 2 (an open-source library, EdDSA-signed appcast on
  GitHub Releases). It's the one dependency worth adding.
- **Homebrew:** `brew install --cask tunnels` (to begin with in our own tap,
  then in homebrew/cask once it qualifies).
- **Docs:** a README with the hero screenshot and a GIF of the panel, a FAQ
  ("Why can't I get banned?", "GatewayPorts", "agent keys"), and a CHANGELOG.
- **Privacy:** a short `PRIVACY.md`: no network calls except your ssh
  connections and the update check, and no telemetry.

---

## Linux

Both systems are maintained together from one core (`TunnelsCore`), so the
anti-ban rules are the same code on each. Done: `tunnelsd`, `tunnels ui`,
the Omarchy bar panel (new tunnel, log and history, settings), and the
`.deb`, `.rpm` and one-line installer for x86_64 and arm64, and
`tunnels update` with a daily "new version available" check.

Next:

- Publish `tunnels-bin` on the AUR.
- **Package repositories**, so updates come with the system's own: an APT
  repository (or a PPA) and a Fedora COPR.
- **A tray icon outside Omarchy** (GNOME through the AppIndicator
  extension, KDE), with the same menu as the Omarchy panel.

---

## Later, if people ask

- **Groups:** (done in 1.3.0) Work and Personal, with a pause/resume toggle per group.
- **Network rules:** (done in 1.4.0) run a tunnel only on, or never on, some Wi-Fi networks.
- **On-demand tunnels:** (done in 1.4.0) connect when something uses the port, stop when unused.
- **Widget:** a desktop or Notification Centre widget with tunnel state.
- **Unix socket forwards and jump-host chains.**
- **Translations** by the community, through a String Catalog.

---

## Order

| Milestone | Contents | Status |
|---|---|---|
| 0.8.0 | Versioning, documentation, Developer ID signing | Done |
| 0.9.0 "Glass and Trust" | 1.1–1.7: glass panel, onboarding, editor, test steps, trusting a server, log and history, notifications, app icon | Done |
| 0.10 "Open" | Licence (done: MIT), CI, Swift 6, diagnostics | Next |
| **1.0** | Sparkle updates, Homebrew, hotkey, release checklist | Later |
| 1.1 | Phase 2 | 2 weeks |
