# Architecture

Tunnels is one Swift package. The core and the command use only the system's
own frameworks; the Mac app also uses Sparkle (updates) and SwiftTerm (the
terminal). It has four products:

```
Sources/TunnelsCore/   all the logic. Foundation only, so it also builds on Linux.
Sources/TunnelsApp/    the SwiftUI app: a window and a menu (macOS only)
Sources/tunnels-cli/   the `tunnels` command, and `tunnels ui` (the terminal interface)
Sources/tunnelsd/      the Linux background service (Linux only)
Sources/TunnelsWindow/ the Linux window, tunnels-app (built with TUNNELS_APP=1)
Sources/CTunnelsGTK/   the GTK, VTE and libsecret calls it makes, for Swift
linux/                 the Omarchy bar plugin (QML), the systemd unit and install.sh
Tests/TunnelsCoreTests/
```

The app and the command are thin layers. Every rule lives in TunnelsCore,
where the tests can reach it.

## TunnelsCore

| File | What it does |
| --- | --- |
| `Models.swift` | `Tunnel`, `Forward` (local, remote, dynamic), `JumpHost`, and `ServerKey` (host plus port, the unit of the login limit). |
| `SSHCommand.swift` | Builds the `ssh` arguments for a tunnel, a test or a jump host's `ProxyCommand`. The anti-ban options live here. |
| `Limits.swift` | `Backoff` (5 s → 3 min), `LoginLimiter` (3 per server per 10 min) and `LoginFailureCounter` (2 refusals stop a tunnel). |
| `FailureClassifier.swift` | Reads ssh's stderr and decides why it ended: refused, host key changed or unknown, port in use, unreachable, closed before login, or dropped. |
| `Supervisor.swift` | Owns every `ssh` child. Starts it, reads its output, sees it exit, and applies the rules. All its state is on one serial queue. |
| `Terminal.swift`, `SavedHost.swift`, `HostFilter.swift` | The terminal's hosts and where they come from, what a typed host or ssh command means, snippets, session titles, and when a lost session opens again. |
| `AppWindow.swift` | The settings pages, what ⌘K and Search settings find, and where the app shows up. |
| `Launcher.swift` | Starts a child process, splits its stderr into lines, and reports its exit once. |
| `State.swift` | `TunnelState` (connecting, up, waiting, offline, paused, failed) and the per-tunnel log. |
| `TunnelManager.swift` | The saved list plus the supervisor. Every change is saved at once. It also answers control-socket requests. |
| `Store.swift` | Reads and writes `tunnels.json` (versions 1 and 2), and handles import and export. |
| `SSHConfig.swift` | Reads `~/.ssh/config`, including `Include`, wildcards, `ProxyJump` and forwards. It never writes. |
| `Validation.swift` | The checks run on save, and the preflight key check: does the key have a passphrase, and is it unlocked? |
| `ControlSocket.swift` | The Unix socket server, used by the app, and the client, used by the command. |
| `PaneLayout.swift` | Where up to four terminal sessions are in one view: dropping one on an edge, moving a divider, taking one out. |
| `TerminalThemes.swift` | The ready-made terminal themes. |
| `Wording.swift` | Every sentence a person reads. |
| `HostKeys.swift` | Reads `known_hosts`, asks a server for its key with `ssh-keyscan`, and adds a key for a server that has none. It never replaces a key. |
| `ServerCheck.swift`, `KeyServers.swift`, `KeyAccess.swift`, `WebApps.swift`, `EncryptionRules.swift` | The **Keys** page: how a server encrypts and lets people in, from passwords to a key, who can get in, web consoles, and requiring post-quantum encryption. |
| `SSHKeys.swift`, `Agent.swift` | Keys in `~/.ssh`, new keys, installing one on a server, and keys that live in an ssh agent. |
| `RemoteFiles.swift` | A server's folders over a session's own connection: listing, uploading under a temporary name, renaming, deleting. Also the copy that **Open in editor** opens: only plain names, always a regular file that can't run. |
| `FilePlan.swift`, `FileSession.swift` | What an upload or a download would do before it starts (what is new, what is taken, what to ask), and one session's Files: the folder, the questions, and the transfers. Both windows draw it. |
| `SafeText.swift` | Writes out control characters in text that came from someone else. |
| `ServerPorts.swift`, `OpenWith.swift`, `LocalNames.swift` | What listens on the server, which app opens it, and `.localhost` names. |
| `Share.swift`, `ShareRelay.swift`, `ShareGate.swift`, `ShareInspector.swift` | Sharing a port: through your server or a free relay, its password, and the requests that came in. |
| `ProjectFile.swift`, `AgentGate.swift` | `.tunnels.toml`, and what an AI agent may do before you answer, and who may answer. |
| `AI/` | AI in Tunnels: the connected accounts, signing in with ChatGPT, asking each kind of AI, what a question holds and which names it hides, and what an answer may do. `SessionMemory` keeps a session's commands and what they printed, for Ask. `SecretFilter` takes passwords and other secrets out of all that is sent. Also one-click setup of the agents that use Tunnels. |
| `DemandRelay.swift`, `WiFiName.swift` | On-demand tunnels, and the Wi-Fi rules. |
| `WidgetSnapshot.swift` | What the widgets show. |
| `Incoming.swift`, `IncomingPage.swift`, `Receiver.swift`, `ReceiverMessages.swift` | The side of Tunnels Connect that others connect to: the paired computers, what the Connect page shows, and the receiver program. |
| `IncomingControl.swift`, `IdentityFile.swift`, `Firewall.swift` | The same on Linux: its commands over the control socket, the receiver's key in a file, and the firewall that is on. |
| `Connector.swift`, `Pairing.swift`, `Invitation.swift`, `ConnectFile.swift`, `ConnectActivity.swift` | The other side, which connects out, how the two pair, and their settings. The design is in [connect/decision.md](connect/decision.md). |
| `VPNProfile.swift`, `VPNServer.swift`, `VPNClient.swift`, `VPNNetworks.swift` | Networks behind a firewall's OpenVPN server: what is taken over from a profile (a list of what is allowed, never the file itself), one connection, and the list with its services. |
| `VPNRouting.swift`, `VPNDevice.swift`, `VPNFlow.swift` | What goes through a network and who is asked for names, what an administrator runs to install the part that makes the device, and how much went through over time. |
| `SASE.swift`, `SASEAPI.swift`, `MCPClient.swift`, `MCPPackage.swift` | Check Point SASE: a tenant and what it said last, its API, its MCP server, and the package that one comes in. |
| `SASEForms.swift`, `SASEChange.swift` | Changing a tenant: what each form asks for, the only calls that may be sent, the lists of rules that go back whole, and the list of recent changes. |
| `WidgetHelper.swift` | Which widget helper process an update left behind, and when to end it. |
| `Version.swift` | `TunnelsVersion.string`. See [Versioning](versioning.md). |

## The life of a tunnel

```
         ┌──────────── paused ◀──── Pause ─────┐
         │                                       │
 Resume ─▼──▶ preflight ──▶ login limit ok? ──▶ connecting ──▶ up
              (key locked?)    │ no                 │            │
                 │ yes         ▼                    │ exit       │ exit
                 ▼          waiting (login limit)   ▼            ▼
               failed                         classify the exit
                                                    │
         ┌──────────────────────┬───────────────────┼──────────────────┐
     refused key          host key changed    unreachable,        dropped,
     (2nd time)           or unknown          port busy           closed before login
         │                      │                   │                  │
         ▼                      ▼                   ▼                  ▼
       failed                failed        waiting (retry), with  waiting (retry)
                                           the attempt given back
```

- **Preflight:** before any start, the key must exist and, if it has a
  passphrase, be unlocked in the agent or the Keychain. Failing that costs
  no login attempt.
- **Login limit:** `LoginLimiter.nextAllowed` gives the earliest start that
  keeps every server involved (the server and any jump host) within 3
  logins per 10 minutes. The attempt is recorded before `ssh` starts.
- **Up:** a child counts as up when ssh prints "Authenticated to", or once
  it has run for 20 s with no error.
- **Backoff:** the waits start over from 5 s once a tunnel has stayed up for
  60 s.
- **Network and sleep:** the app tells the supervisor when the Mac sleeps,
  wakes, or loses or gets back the network (`NWPathMonitor`). While offline
  every tunnel is `offline` and nothing is started. One that was up keeps its
  ssh meanwhile: when the network is back it is asked, over that connection,
  whether it still works, and only a dead one logs in again. Waiting tunnels
  start at once, still within the login limit.
- **Stopping:** a child gets SIGTERM, then SIGKILL after 2 s. On quit the app
  waits until every child is gone. Child pids are written to
  `children.pids`. A small `/bin/sh` watcher (`OrphanGuard`) waits on a
  pipe only the app holds; if the app is killed or crashes, the pipe closes
  and the watcher stops each pid in that file that is still `ssh`. Anything
  it missed is cleaned up at the next start. SIGTERM, SIGINT and SIGHUP quit
  the Mac app like Quit does.

All the numbers are in `Policy` (`Supervisor.swift`). The tests shrink them
to run quickly, while the app always uses `Policy.standard`.

## The app

| File | What it does |
| --- | --- |
| `TunnelsApp.swift`, `AppCommands.swift` | The scenes (the main window, the `MenuBarExtra` menu, and the small windows: editor, log, test, server identity, welcome…), the app delegate, the Dock menu, and the menus at the top of the screen. |
| `MainWindow.swift` | The window: the sidebar, which page shows (`MainNav`), and the toast. |
| `SplitView.swift` | Up to four sessions in one view: the panes, the edges between them, and dragging a session (`PaneDrag`). |
| `TunnelsPage.swift` | The tunnel list, a tunnel's details, and its right-click menu. |
| `TerminalModel.swift`, `TerminalPages.swift`, `HostLabels.swift`, `HostEditor.swift` | The sessions (they belong to the app, not to a view; one login per server at a time), the start page and a session's page, and a host's settings. |
| `IncomingPage.swift`, `IncomingSheets.swift`, `IncomingModel.swift`, `ConnectIdentity.swift`, `Outgoing.swift` | Connect in both directions, its questions, and the receiver's key in the Keychain. |
| `FilesView.swift` | Files beside a session's terminal, and its questions. |
| `LibraryPages.swift`, `KeychainView.swift`, `KeyServersPage.swift`, `WebAppsPage.swift` | Shared links, Snippets, Keys with its servers and web apps, and Known servers. |
| `FindOverlay.swift` | ⌘K. |
| `Design.swift`, `Glyphs.swift` | The colours (light and dark), buttons, switches, badges and icons that every page uses. |
| `NetworksPage.swift` | Networks under Connect with their settings and the graph, and the profiles in the Keychain. |
| `SASEPage.swift`, `SASEPolicies.swift`, `SASESheets.swift`, `SASEModel.swift` | SASE: its pages, its forms and questions, when a tenant is read, and the API keys in the Keychain. |
| `AppModel.swift` | Connects the manager to SwiftUI: sleep and wake, network, the 24-hour history, notifications with actions, and Open at login (`SMAppService`). |
| `Theme.swift` | Bringing windows to the front, the menu bar and Dock icons (`Presence`, `DockPresence`), and the look of the small windows. |
| `PanelView.swift` | The menu under the menu bar icon. |
| `EditorView.swift` | The editor: the diagram, live checks, templates and the command preview. |
| `TestConnectionView.swift` | Test connection as steps. |
| `TrustView.swift` | Meeting a new server, or a changed identity. |
| `OnboardingView.swift` | The first run: picking servers from `~/.ssh/config`. |
| `LogView.swift` | Log and history. |
| `ServerPortsView.swift`, `ForwardEditorView.swift`, `OpenWithMac.swift` | What's on this server, editing one forward, and opening one in its app. |
| `SharePortView.swift`, `QuickShareView.swift`, `ShareView.swift`, `InspectorView.swift` | Sharing a port, and the requests to it. |
| `AIModel.swift`, `AISettingsView.swift`, `ExplainView.swift`, `DescribeView.swift`, `SessionAIView.swift`, `PairingAIView.swift` | AI in Tunnels: the Keychain and Apple's model, connecting an AI, what is sent, the answer, the panel beside a session, and the box that turns a sentence into a filled-in form. |
| `AgentApprovalView.swift` | An AI agent's question, and its half of Settings › AI. |
| `Intents.swift`, `Hotkey.swift`, `WidgetBridge.swift` | Shortcuts actions, the hotkeys and `tunnels://` links, and the file the widgets (`Widgets/`) read. |
| `WidgetRestart.swift` | Ends the widget helper on quit and after an update, so macOS starts the new version's. The rules are `WidgetHelper` in TunnelsCore. |
| `Updates.swift` | Sparkle. |
| `ThemePicker.swift` | The terminal themes as samples, for Settings and for one host. |
| `SettingsPages.swift`, `KeysSettings.swift` | Settings, inside the window, and installing the command into `~/.local/bin`. The list of pages and what search finds is `SettingsPage` in TunnelsCore. |

The bundle is put together by `scripts/build-app.sh`. It holds
`Contents/MacOS/Tunnels`, the command as `Contents/Helpers/tunnels`, and
`Info.plist` with `LSUIElement`, so no Dock icon flashes by when Tunnels
starts at login; `DockPresence` adds the icon by the setting.

## Linux

On Linux, **tunnelsd** plays the app's part. It is a systemd user service
that owns the same `TunnelManager` and `Supervisor`, so every rule in
TunnelsCore applies unchanged.

| File | What it does |
| --- | --- |
| `tunnelsd/main.swift` | Starts the manager and the control socket, sends desktop notifications, records the 24-hour history every second, and stops every ssh child on SIGTERM. SIGHUP reloads `tunnels.json`. |
| `tunnelsd/Watchers.swift` | Network changes from netlink (a default route appears or goes), wake from sleep (`CLOCK_BOOTTIME` running ahead of `CLOCK_MONOTONIC`), and notifications through `omarchy-notification-send` or `notify-send`. |
| `tunnelsd/HealthChecker.swift` | The optional service checks ("Service answers"). |
| `TunnelsCore/Spawn.swift` | Short helper commands (`ssh-add`, `ssh-keygen`, `curl`) through `posix_spawn`: Foundation's `Process` can hang on Linux while ssh children run. |
| `TunnelsCore/UptimeLog.swift` | The 24-hour history (`history.json`) and the Linux settings (`settings.json`, `Preferences`). |
| `tunnels-cli/TUI.swift`, `Form.swift` | `tunnels ui` and its new-tunnel form, drawn with the terminal's 16 colours so they follow the theme. |
| `tunnels-cli/FormCommand.swift` | `tunnels form …`: one JSON object in or out per call, for the panel's form, log, settings and keys pages, with the same checks as `tunnels ui`. |
| `linux/omarchy-plugin/` | The Omarchy bar plugin: `Service.qml` runs `tunnels watch` and keeps the latest state, `Panel.qml` is the icon and panel (built from Omarchy's own `qs.Ui` parts), `TunnelForm.qml`, `TunnelDetails.qml` and `TunnelSettings.qml` its pages, `Model.js` the wording. |
| `linux/install.sh`, `linux/get.sh` | Installs for one user without sudo; `get.sh` downloads and checks a release first. |
| `TunnelsCore/LinuxWindow.swift` | Opens the window for the command, the tray, the notifications and the panel: over D-Bus, so the desktop starts it and it doesn't stop with whoever asked. |
| `TunnelsWindow/`, `CTunnelsGTK/` | The window, `tunnels-app` (see below). |
| `packaging/linux/`, `scripts/package-linux.sh` | The `.deb`, made with nfpm from the release download. |
| `scripts/build-app-linux.sh`, `test-app-linux.sh` | The window's own `.deb` and `.tar.gz`, and the check that installs them on clean systems, opens the window on a virtual screen and closes it. |
| `scripts/apt-index.py`, `apt-site.sh`, `sign-apt.sh`, `packaging/apt/` | The APT repository: its index, the checks on the finished site, signing on the maintainer's computer, and the public key. `scripts/test-apt.sh` tries it all with throwaway keys. |

The control socket gains a `watch` request on both systems: the connection
stays open and gets one JSON line per change (each watcher is sent a line
only when its contents changed). That is what the bar plugin and
`tunnels ui` read, so neither polls.

### The window

`tunnels-app` is GTK 4 and libadwaita from Swift, through a thin C module
(`Sources/CTunnelsGTK/shim.h`) and no binding library. `Package.swift` adds it
only with `TUNNELS_APP=1`, so a server build needs no GTK. It is a client: it
owns no tunnel, and everything that logs in asks tunnelsd first.

- **Sessions share the login limit.** Before each ssh it sends a `session`
  request. tunnelsd answers with the arguments: over a tunnel's connection when
  one is up (no login), or a login it has counted, or a wait. With no service
  there is no session.
- **The terminal** is VTE for drawing only. `Term.swift` runs ssh on a
  pseudo-terminal of its own, so `TerminalStream` (in TunnelsCore, tested) can
  read command marks before the text reaches VTE.
- **Passwords**, for terminal hosts only, are in the desktop's keyring through
  libsecret. ssh runs `tunnels-app` as its askpass helper; it answers a password
  question only, and only when its parent is `/usr/bin/ssh` started by itself.
- Pages are `Pane`s that are built again when what they show changed, keeping
  the focus.

## Tests

| File | What it covers |
| --- | --- |
| `SSHCommandTests.swift` | The ssh arguments for each kind of tunnel: `IdentitiesOnly` always, exactly one key, no config file, and quoting. |
| `OrphanGuardTests.swift` | Killing the app stops its ssh children and leaves a reused pid alone. |
| `LimitsTests.swift` | Backoff, and the login limiter simulated over an hour (never more than 3 in 10 minutes, 10 for servers on your own network, which are told apart by address), plus the 2-refusal stop. |
| `ParsingTests.swift` | `~/.ssh/config`, JSON versions 1 and 2, validation and wording. |
| `HostListTests.swift` | The Terminal page's list: each host once, all editable, groups, tags, the filter and hidden hosts. |
| `HostThemeTests.swift` | A host's own theme, and saving a server from `~/.ssh/config` or a tunnel without losing its settings. |
| `TerminalTests.swift`, `TerminalExtrasTests.swift`, `SavedHostTests.swift`, `AppWindowTests.swift` | The terminal's rules, themes (complete, and readable against their background), saved hosts, and the settings pages. |
| `SupervisorIntegrationTests.swift` | Real child processes using a fake `ssh` script: drops, refusals, host keys, the shared limit, pause, sleep, network loss, quit, and the control socket. |
| `RealSSHDTests.swift` | The real `ssh` against a real `sshd`. They run only with `TUNNELS_REAL_SSHD=1`, inside Docker. |
| `PaneLayoutTests.swift` | Split view: every edge, never more than four, dividers that move on their own and leave every pane its least size, and a reopened session keeping its place. |
| `VersionTests.swift` | The `VERSION` file and the code agree, and the version is semantic. |
| `HostKeyBudgetTests.swift` | Reading a host key counts against the same login limit, and a known key is never replaced. |
| `UptimeLogTests.swift` | The 24-hour history (short drops stay visible, a start isn't counted as down) and the Linux settings file. |
| `TerminalStreamTests.swift` | Command marks read out of a session's bytes, however they are cut up. |
| `VPNTests.swift`, `network/*_test.go` | Networks behind a firewall: what is refused in a profile, routing and DNS in words, and the helper against a stand-in server: services, reconnecting, a silent name server, and what may come in from there. |
| `SASETests.swift` | Check Point SASE against made-up answers: what is taken over and what is dropped, the only calls that may be sent, rules that somebody else changed meanwhile, and that no key is kept. |
| `ServiceTests.swift` | Sessions and tunnels sharing one login limit, and what the Linux service and the bar read: the live status fields, `watch` sending each change once, an imported tunnel staying paused, and trusting only the fingerprint that was shown. |

`linux/tests/model.test.js` (run with Node) covers the bar plugin's wording.

## Networks behind a firewall

`network/` is a Go program, `tunnels-network`. For each network that is on, Tunnels
starts one, and that starts `openvpn` with `--dev-node unix:`: instead of making a
network device, openvpn hands over its packets through a socket. `tunnels-network`
speaks TCP over them with gVisor's network stack, which is compiled in, and listens
on `127.0.0.1` for each service. So it needs no administrator, no route changes,
and no other program can use that network.

With **Whole network** on, a Mac also gets a network device (`utun`). Making one takes
root, so `tunnels-device` (`network/device/`) does that and nothing else: launchd starts it
for each connection to a socket that only the user who installed it may open. It makes the
device with its routes and passes it to `tunnels-network`. It leaves out a network that the
Mac is on. For a full tunnel it leads both halves of the internet to the device, keeps the
server's own address on the way that it had, and refuses IPv6. For DNS it gives macOS a
temporary entry through `scutil`, which is gone when that ends. Then it waits for the socket
to close, however `tunnels-network` ended, and takes back what doesn't go with the device.
The block beside it is a program of its own, `tunnels-network guard` (`network/guard.go`, run by
`VPNGuard.swift`), so that it stays while openvpn starts again. It watches the networks and routes
here, and says all that is to be blocked to a second connection to `tunnels-device`, which loads it
as rules of pf in an anchor of its own (`network/device/block.go`). What may leave gets a tag and
what has none is dropped; nothing keeps state. While the tunnel is away, only the guard can ask for
names, from one port that it holds, and it gives openvpn the server's addresses. Each
`tunnels-device` starts `tunnels-device keep`, which takes its changes back if it is killed.

`VPNRouting` is what the person chose. `network/whole.go` carries the packets and lets in
only answers. The services keep their own network stack, on ports 20000 to 29999 of the same
address. `VPNDevice.swift` writes what an administrator runs to install it.

The profile and the password go in over the input, never in an argument, the
environment or a file. When Tunnels ends, in whatever way, the input closes and
both programs end.

Before a name server there is used, `tunnels-network` asks it through the tunnel. One that stays
silent is left out and asked again, and the connection joins again once it answers. Pushed name
servers come in two ways: `dhcp-option DNS` in openvpn's environment, and the newer `dns server`,
which openvpn only logs, so that is read from its log (`handover.go`).

`openvpn` is OpenVPN's own source, unchanged, built by `scripts/build-openvpn.sh`
with a current OpenSSL. It is GPL-2.0, and Tunnels only starts it as a program.
