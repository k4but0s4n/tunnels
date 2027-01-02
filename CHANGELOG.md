# Changelog

Every change that a user of Tunnels would notice is written down here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Tunnels uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
[docs/versioning.md](docs/versioning.md) explains what each number means for
Tunnels and how a release is made.

## [Unreleased]

### Added

- **Connect** says when a computer that connects to yours uses only standard encryption, and what to
  update there. **Require post-quantum encryption**, in the computer's **…** menu, keeps it out until
  it can do better.
- **SASE:** with two or more tenants, choose one at the top of the page, or look at all of them at once.
  When you add a second tenant, Tunnels asks if it belongs to the same organization, and if you want to
  manage them together or each on its own. Change it later under **Settings**.
- **SASE:** **Templates**, under **Policies**, write the same Firewall and Internet Access rules into several
  tenants that you manage together. Tunnels shows what changes in each tenant before it sends anything, and
  later where a rule is missing or different.
- **SASE:** **Networks** finds a name, a city or an IP address, says which network and tenant it
  belongs to, and can show only the networks with a problem. It points out two networks with the same
  addresses in tenants that you manage together.
- **SASE:** **Address plan** shows which ranges are used, which are free, and which are used twice. Press a
  free one to make a network there.
- **SASE:** search and filters for members, objects, rules and applications, over all tenants that show.
- **SASE:** every section folds, and stays the way you left it. One button folds or opens them all.
- **SASE:** **Copy for the router** copies how a tunnel is set up, without its key.

### Changed

- **SASE:** **Networks** has a list on the left and the chosen network on the right, by region, with each
  tunnel on a line. It opens on a network with a problem.
- **SASE:** **Users** shows members under their groups. **All members** shows them in one list.
- **About and updates** shows the license and the copyright, with a link to the license.
- On the Mac, Tunnels looks for a new version each time it opens, and not only every 6 hours.

## [5.5.1] - 2027-01-02

For the Mac. Fixes the order of **SASE** rules, which older versions showed upside down and could turn
round when they saved them. Rules are also easier to read, and can be dragged.

### Changed

- **SASE:** before **Put back** returns a list of rules to what it was, it shows what was changed since.
- **SASE:** a tenant that starts with a command can stay with one version of Check Point's package.
- **SASE:** who and what a rule is about stand one on a line, and a long list opens on a click.
- **SASE:** drag a rule to change the order. Nothing is saved until you review it.
- Sparkle, which installs new versions of Tunnels on the Mac, is now 2.11.2.

### Fixed

- **SASE:** "Check Point is working on…" goes away sooner after the work is done.
- **SASE:** a slow or very large answer no longer holds up the page.
- **SASE:** a new or changed file access rule can be saved. Check Point refused each of them.
- **SASE:** Internet Access, HTTPS inspection and file access rules show in the same order as in the
  portal. They were upside down, and saving a change in Tunnels turned them round at Check Point. If
  you saved such rules with an older version, look at their order.
- **SASE:** a rule without set times no longer says **at set times**.
- **SASE:** after rules are saved, Tunnels checks that Check Point has them in the order you gave them.
- **Connect** listens again as soon as your Mac has a network, and not up to a minute later.
- **Connect** in the sidebar says how many networks and computers are connected. It said **On** when
  your Mac only waited for others.
- The terminal no longer shows through **About this connection**.

## [5.5.0] - 2027-01-02

For the Mac. **Whole network** keeps your traffic inside the tunnel on a Wi-Fi you can't trust, and
**Keys** shows how your servers encrypt and log you in, and helps you move to post-quantum
encryption and away from passwords. Linux has almost nothing new in this version and skips it.

### Added

- **Whole network** now blocks what belongs in the tunnel and tries to leave outside it, on the
  Mac. With a full tunnel, your internet waits when the connection drops, and you can pause that for
  5 minutes to sign in to a Wi-Fi. The card says when a Wi-Fi tries to lead your traffic elsewhere,
  and asks when one has the same addresses as your network. It is on for every network; a tick under
  **Routing** turns it off. macOS asks for an administrator once more.
  [How it works](docs/networks.md#nothing-leaves-outside-the-tunnel).
- **Keys** shows your **Servers** on the Mac: how you log in to each, whether its encryption is
  post-quantum, and whether it still takes passwords. **Check servers…** finds out without logging
  in. [How it works](docs/user-guide.md#your-servers-and-their-encryption).
- Move several servers from passwords to one key at once. Each password is forgotten only after the
  key has logged in by itself.
- Help for a server with old encryption: what to update, or going through a newer server of yours.
- **Require post-quantum encryption**, for one server or all of them.
- **Found on your servers** lists the keys of other computers that can log in, and removes one from
  every server.
- A service under **Connect** says how your traffic to it is protected on the way.
- Keys with ML-DSA, where this computer's ssh has them (OpenSSH 10.6).
- `tunnels vpn pause`, `protect` and `here`, and `tunnels vpn route NAME --block on|off`.

### Changed

- A server that has no encryption method in common with your computer stops the tunnel with a
  reason, instead of trying again and again.
- The small program for **Whole network** is only installed when it has the same signature as
  Tunnels, and its changes are also taken back when it is stopped by force.

## [5.4.0] - 2027-01-01

For the Mac. See your **Check Point SASE** tenants under **SASE** in the sidebar, and change them from there
once you allow it. Linux has nothing new in this version and skips it.

### Added

- **SASE**, in the sidebar, on the Mac: see one or more Check Point SASE tenants through Check
  Point's own MCP and API. **Networks** shows each network's regions, gateways and tunnels, and
  which of them are down; **ZTNA** shows the applications with their network, users and policy, and
  opens them in the browser; **Policies** has the firewall and Internet Access rules, and
  **Users** the members and groups, and **Objects** what rules name.
  [How to add a tenant](docs/sase.md#add-a-tenant).
- SASE can also change a tenant, once you choose **Read and change** for it under
  **Settings**: networks, regions, gateways and tunnels; firewall, Internet Access, HTTPS
  inspection and file access rules; members, groups and roles; addresses, services and web
  addresses; ZTNA applications. Rules are saved only after you looked at the changes, deleting
  asks first, and **Recent changes** puts many of them back.
  [What can be changed](docs/sase.md#change-a-tenant).
- SASE shows your own network, with its switch, at the tunnel it connects to, when its server
  is that tunnel's gateway.
- A connected network shows **Your traffic** on the Mac: how much this computer received and
  sent through it since it connected, and how fast it goes now. **Graph** shows the last
  5 minutes, the last hour, or all of it.
- **The remote server's DNS** also works with an OpenVPN server that names it in the newer way
  (`dns server`), and the DNS tab says what to do when the server names none.
- A network's DNS that doesn't answer is **asked again** and used once it does.
  The card names it, and says why it isn't used, such as a firewall there that lets only TCP
  through.
- **Connect again**, in the menu of a connected network and beside a DNS problem, gets what you
  changed on the server. When you edit a connected network, the button says **Save and
  reconnect** if the change needs that.
- **Widgets for Connect and Servers**, small and medium: your networks with your traffic of the
  last hour, and how your servers are. The large widgets now show tunnels, networks and servers
  together.

### Changed

- A network's DNS choices have clearer names: **This Mac's DNS**, **Remote server** and
  **Your own**.
- The menu under the **menu bar icon** keeps networks and tunnels clearly apart: each has its own
  heading and icon, and your groups of tunnels are in one list. **Pause all** is now beside
  **Tunnels**, which is what it pauses.

### Fixed

- A DNS server on the network that your Mac is on is no longer asked as if it were behind the
  tunnel: the card says that your Mac keeps its own DNS there.
- Turning on a changed setting of **Whole network** no longer leaves the network for some seconds
  while its DNS servers are asked.

### Security

- **Whole network** is stricter about what an OpenVPN server may send to your Mac. If you use it in
  5.3.0 with a server that you don't run yourself, update.

## [5.3.0] - 2026-12-31

Reach what is behind your firewall through its own **OpenVPN server**, without a VPN app:
chosen services on the Mac and on Linux, and on the Mac the whole network too.

### Added

- **Networks**, first under Connect: reach services behind a firewall, such as
  Elasticsearch, without a VPN app and without Tunnels on those servers. Tunnels
  connects straight to your OpenVPN server and opens only the services you add, on
  `127.0.0.1` here. Type your server or use its profile file, change all of it later, and
  keep the password in the Keychain if you like. On Linux: `tunnels vpn`.
  [How it works](docs/user-guide.md#networks-behind-a-firewall).
- **Whole network**, on the Mac: let every app reach every address on such a network, not
  only the services you added. Choose a **split tunnel**, with the networks to route, or a
  **full tunnel**, and a DNS server there if you like. It turns off when you disconnect, and
  an administrator allows it once. [What it does](docs/user-guide.md#the-whole-network).
- The menu under the **menu bar icon** shows your networks with their state and a switch, and
  the icon counts them too.

### Changed

- Under Connect, **Connections** is now called **Computers**: it lists the computers you
  paired.

## [5.2.0] - 2026-12-31

For the Mac only: nothing changes on Linux, which stays at 5.1. Servers shows your
**VMware ESXi** hosts beside Proxmox, with the IP addresses and network traffic of each
machine, and a restart that waits for you at the prompt.

### Added

- **VMware ESXi**, on the Mac, beside Proxmox: each host with its machines and storage,
  their state, CPU, memory and disk, with a user that can only read. It needs ESXi 8.0 U3j
  (build 25429389) or newer. [How to add one](docs/user-guide.md#proxmox-and-esxi).
- **Find on Your Network** finds ESXi hosts too. For that it also tries port 902.
- **IP addresses and network traffic** in the details of Proxmox's and ESXi's hosts, VMs
  and containers: each address with a copy button, and a graph of the last hour.
- **Restart…** for a VM or container opens a terminal on its host with the command at the
  prompt. You press Return.

### Changed

- **Proxmox and ESXi share one place** under Servers, **Virtualization**: a box for each
  host, with one box for all their storage, and one form to add either.

### Fixed

- **Add it over SSH…** on a Proxmox machine left the address empty. It is filled in now.

## [5.1.0] - 2026-12-30

For the Mac and Linux. The Mac app has a **new Tunnels page**, Ask remembers the whole
terminal session, and ⌥← and ⌥→ work on many more servers. On both, adding or removing a
port no longer cuts a tunnel's connection, and a share tells you once, not again and again.

### Changed

- **One Linux download, with the window.** The one-line installer now adds the
  window too, wherever it can run, and says so where it can't. The server
  download, which had no window, is gone. A copy of 4.0 to 4.2 without the
  window can't update itself any more, unless it came from a package: run the
  [one-line installer](docs/linux.md#omarchy-and-arch-in-one-line) once.
- **Adding or removing a port keeps the tunnel connected.** A tunnel that is up takes
  the change over its open connection: no new login, and its other ports aren't cut.
- **The Tunnels page**, on the Mac, looks and works like Servers: a table for each
  group, a search field with **Filter**, and a row that opens to show a tunnel's ports,
  each with its name, both of its ends and its connections. Click a port to copy, open or **Stop** it, with **Undo**.
  **Edit**, **Log** and **Pause** are in the **⋯** menu, and so is **Pause group**.
- **Workspaces** says how many new connections opening one makes, in one plain line, and
  nothing when it makes none. The green and yellow login boxes are gone.
- **Ask in a session** says in plainer words what the AI gets, and that it reads the
  session only if you allow it.

### Added

- **What's on this server** has a **Stop** button for each port that is forwarded, and
  says which tunnel a new port became part of.
- **Stop a forward** from the tunnel's right-click menu.
- **Ask remembers the whole session**, on the Mac. It knows every command you ran since
  the session opened and whether it worked, and looks up what an earlier one printed when it
  needs that. The answer says what it read. It all stays in the app's memory until
  the session closes, and passwords are taken out as before. Because an AI can now see more
  than the last lines, Tunnels asks once more whether it may read your sessions.
  [What it gets](docs/ai.md#in-a-terminal-session).

### Fixed

- **⌥← and ⌥→** in Terminal go from word to word on many more servers, not only where
  the shell was set up for them. Routers, switches and access points whose command line
  has no such keys get plain arrow keys instead.
- **A share through the free relay** sent a notification at every new address and every
  reconnect. Now it tells you once when it starts, and updates that notification
  without a sound when the address changes.
- **New host** in Terminal starts with the cursor in the host name or IP field.
- **⌘W in a terminal session** closes that session, not the whole window. In a split it
  closes the side with the keyboard. **File › Close Window** closes the window.
- Port numbers in What's on this server have no thousands separator any more.

## [5.0.1] - 2026-12-30

For the Mac. A small fix for Ask in a terminal session.

### Fixed

- **Ask in a session** empties its field once a follow-up is sent. The sent words came
  back, and went along with the next question.

## [5.0.0] - 2026-12-30

For the Mac. Tunnels now shows **how your servers are**, opens a whole job in one
click, and changes many servers at once without locking you out. Linux stays at 4.2
for now.

### Added

- **An introduction for new users**, before the main window opens the first time: what each
  part is for, then your own servers. Later it is under Help › Introduction to Tunnels.
- **Servers**, a new page: disk, memory, load and containers of each server, and
  whether one waits for a restart. Tunnels only reads, over a connection that is open
  anyway, and installs nothing. You are told once when a disk is nearly full. Search,
  filters and groups that fold keep a long list easy.
- **Containers under a server**: Docker and Podman, in a box for each Compose project,
  with state, processor and memory. A container that keeps restarting or fails its
  health check says why it needs a look. From there: a tunnel to its port, its log or a
  shell. Never with `sudo`, and Tunnels never reads a container's environment or secrets.
- **Proxmox under Servers**: a box for each node with its machines, their last week and
  the storage. Tunnels takes only a token that can't change anything. If you allow it, AI
  agents can read the same, with the new tool `proxmox_status` of `tunnels mcp`.
- **Add a server in one step**, over SSH, from your Terminal list, from Proxmox, or with
  **Find on Your Network…**, which looks for machines on your own network without logging
  in anywhere.
- **Monitor a server all the time**, once you turn it on for it. On your own network that
  also works with a saved password, after your OK for that server. Tunnels themselves still
  never use a password.
- **Ask about a server**, a container or a warning, with the AI you connected. It answers
  from what Tunnels read, and a command goes to a session's prompt only when you say so.
- **Workspaces**: a job's tunnels, sessions side by side and folders, opened together with
  one click or with ⌃⌥1 to ⌃⌥9 from any app, and closed together too.
- **Pick up where you left off**: after a restart, Tunnels offers to bring back the
  sessions that were open, in their folders and layout. It never keeps what one printed.
- **Run on several servers**: one command, one server after another, under **Snippets**.
  A command that could change something runs on the first server only, until you press **Go
  on with the rest**.
- **Replace a key everywhere**, under **Keys**: swaps an old key for a new one on each
  server that uses it. The old key goes only after the new one has logged in, and your
  tunnels stay connected. A key check-up names keys that are short, have no passphrase or
  are used nowhere.
- **More than one way in**: a tunnel can reach the same server at home, over a VPN or
  through another server, and takes the way that fits. Every way has to show the identity
  you trusted, and one login limit holds for all.
- **The same setup on all your computers**: tunnels, hosts and snippets stay the same on
  the Macs you paired under **Connect**, straight from one to the other. It needs a yes on
  both, never sends keys or passwords, and each change can be undone for 30 days. It passed
  its automatic tests but wasn't tried on two real Macs yet: if something looks wrong, please
  open an [issue](https://github.com/k4but0s4n/tunnels/issues).
- **Delete any host in the Terminal list**, also a tunnel's server or one from
  `~/.ssh/config`, and several at once. Your tunnels, keys and `~/.ssh/config` stay.

### Changed

- **One question before an AI sees your sessions**, not one for each session: your yes
  holds for that AI, for Servers and Terminal, until you turn it off in **Settings › AI**.
  **Never let AI read this host** still wins.
- **Closing a session asks first** when a command still runs in it.

### Fixed

- **No network is no longer "Up".** A tunnel says "Waiting for the network" as soon as your
  Mac has none; it could take two minutes. After a short break or a sleep, a connection that
  survived goes on without a new login, and a dead one is replaced within seconds.
- **A key you made outside Tunnels** is in the key menus as soon as you come back to the app.
- **Put at the prompt** types a command once, however often you press it.
- **Coming back to a session with Ask open** puts the keyboard where you left it, and Ask
  goes on while you are elsewhere.
- **A follow-up that fails stays in the chat**, with the reason and **Try again**.
- **Ask** tells the AI today's date, so an old log isn't taken for a new one.
- **A command typed in ⌘K** runs when you press Return. A word that is no server's name could
  start a login to a server called that.
- **A broken answer can't stop the app.** A damaged or hostile answer from a Proxmox, a
  paired computer or another program could close Tunnels. Now it is ignored. This came out
  of the [security check of 5.0](docs/privacy-and-security.md#how-50-was-checked).
- **A slow model of your own** gets 10 minutes for an answer, not 3, and is called too slow
  when it takes longer.

## [4.2.0] - 2026-12-28

For the Mac and Linux. **Ask** now knows what is in your terminal session, and
your passwords stay out of what an AI gets.

### Added

- **Passwords stay out of what an AI gets.** One much stricter filter for all
  that is sent: passwords, tokens, keys and hashes in any common form, what
  follows a question for a password, and your saved hosts' passwords. The output
  of commands that show secrets, such as `cat .env`, is left out. When something
  may be a password, Tunnels asks before it sends anything, and each answer says
  how many secrets were hidden and shows the exact text.
- **Never let AI read this host**, a switch for each saved host.

### Changed

- **Ask is a panel beside the terminal.** It opens with questions to press, and
  shows one answer and one command at a time. In a narrow or split session it is
  under the terminal.
- **Ask knows what is in the session.** Once you allow it, your question goes
  with the session's last lines, so the AI can explain what you see and suggest
  the command that fits. Addresses are replaced; names, such as those of
  containers, go as they are. It asks once for each session and AI, and
  you can stop it.
- **Ask reads the result by itself.** Put its command at the prompt and press
  Return: when it has ended, the AI reads what it printed and goes on. You can
  also ask a follow-up, after **Explain these lines…** too.
- **AI never suggests a command that shows passwords**, such as `cat .env`.

### Fixed

- **A list of ports is not a new port.** `docker ps`, `ss` and similar made a
  session offer to forward every port in the list, as if each had just opened.
  At most two offers are shown at a time now, and on the Mac none for a port that
  the tunnel already forwards.

### Removed

- **The Linux downloads under their old names** (`tunnels-…-linux-…` and
  `tunnels-app-…-linux-…`), also from the 4.0.0 and 4.1.0 releases. The desktop
  and server downloads hold the same. A copy of 3.x installed from a `.tar.gz`
  can't update itself any more: run the
  [install command](docs/linux.md#install) once.

## [4.1.0] - 2026-12-27

For the Mac and Linux. The AI you already use can now help in every part of
Tunnels. It is off until you connect one, and it only suggests: you press the
button.

### Added

- **AI in Tunnels.** Connect an AI you already use in **Settings › AI**, and
  **Explain this** says why a tunnel fails and what to try: with your ChatGPT
  plan, with your Grok plan through Grok Build, with a model on your own
  computer (Apple's on the Mac, or Ollama), or with an API key for Claude,
  Gemini, OpenAI or xAI. A server on your own network works too, by IP and port,
  and you choose which model answers. It is off until you connect one.
  Tunnels shows you what is sent first, with names replaced, and never sends a
  key, a passphrase or a password. The AI only suggests: you press the button,
  and a command for the server is put at a prompt and never run. See
  [AI in Tunnels](docs/ai.md).
- `tunnels explain NAME` does the same in a terminal; with `--show` it prints
  what would be sent and sends nothing.
- **Describe a tunnel in a sentence.** In **New tunnel**, write something like
  "the Postgres on db-staging, on port 5433 here", and your AI fills in the
  form. You see how it understood you and what you still choose, and nothing is
  saved until you do. A server is filled in only when it is in your ssh config,
  in a tunnel you have, or in your sentence, and AI never picks a key.
- **AI in a terminal session.** **Ask** turns a sentence into one command, and
  **Explain these lines…** in the right-click menu says what the lines you
  selected mean and what to try. A command is put at the prompt and runs only
  when you press Return. One that deletes something, or that Tunnels doesn't
  know, can only be copied.
- **Explain this under Connect**, for a computer that can't connect and for a
  pairing that failed. The invitation is never sent to an AI. After a pairing
  that reached nobody, the invitation stays in its field, because it still works.
- **Describe a shared link in a sentence.** **Share a port** has **Describe it**
  too: your AI fills in the port, the time and whether to ask for a password.
  The free relay is chosen only when you ask for it, and nothing is shared until
  you press **Share**.
- **Explain this for a request to a shared link** that failed. The AI gets that
  one request with every value replaced by its kind, no header but the content
  type, and your app's response.
- **Agents: one-click setup** for Claude Code, Codex and Grok Build in
  **Settings › AI**, with what they may do and what they did lately.
- **Agents can explain a tunnel and suggest a new one.** A suggestion opens as a
  filled-in form: you check the server and choose the key, or say no.

### Changed

- A tunnel that is up with nothing answering behind it now says **Up, but no
  answer** in amber, with what that means and a button for the log.
- **Settings › AI agents** is now a half of **Settings › AI**.

### Fixed

- **Files on the Mac showed an empty list** for a folder with a few files, when
  a longer folder had been scrolled to its end first. Each folder now starts at
  its top.
- **A narrow Mac window with sessions side by side** no longer cuts off
  **New session** and the sessions on the right.
- **Sharing a port through the free relay again** on the Mac asks to check the
  relay's identity if that wasn't done the first time. The Share window kept
  waiting for an address. If the login limit doesn't allow asking for the key
  again, the one read in the last 10 minutes is shown.
- **A server that your network's DNS blocks** is named as such when Tunnels asks
  for its key, for example the free relay behind a Pi-hole. It said only that
  the server didn't answer, and on the Mac it called the relay "localhost".

## [4.0.0] - 2026-12-26

For the Mac and Linux. The Linux window can now do nearly all that the Mac app
does, and Connect works between any two computers. The Linux downloads have new
names; the old ones are still attached to this release.

### Added

- **Linux: `tunnels://` links**, the same as on the Mac: pause, resume,
  reconnect or toggle a tunnel or a group, open a session, Quick share and the
  rest, from a bookmark, a launcher or a script.
- **Linux: shortcuts from any app.** `tunnels-app --find` opens Connect or
  find and `tunnels-app --quick-share` opens Quick share. On Omarchy the
  window's installer puts them on Super+Ctrl+Alt+K and Super+Ctrl+Alt+S
  (`--no-keys` to leave the key bindings alone); elsewhere, bind the commands
  in the desktop's keyboard settings. Settings › Shortcuts shows both.
- **Linux: Open in VS Code or Cursor**, from a host's menu, a session's menu
  and a folder in Files, with the same questions and checks as on the Mac. The
  menu lists the editors installed, found by their `code` or `cursor` command
  or their entry in the desktop's menu.
- **Linux: Known servers**, a page with every server in `~/.ssh/known_hosts`,
  its fingerprints, and what uses it. One whose identity changed says so, with
  both fingerprints to compare. **Forget this server** takes one out.
- **Linux: Keys**, a page with the keys in `~/.ssh` and whether each can be
  used now, the ssh agents on this computer, and logins shared by several
  hosts. Generate a key, add a passphrase, or put a key on a server: Tunnels
  adds it, and checks that it works.
- **Linux: AI agents ask in the window.** When Claude Code or Cursor wants to
  start a tunnel or share a port, the window asks: allow once, always allow in
  this project, or deny. A notification brings you there when it is closed.
  **Settings → AI agents** connects one, and takes back what you always allowed.
- **Linux: a project's tunnels in the window.** Choose **Tunnels from a
  project** in the menu, see all that its `.tunnels.toml` asks for, and approve
  it. When the file changes, the window shows what is different and asks again.
  A project's snippets show in the terminal, and always ask before they run.
- **Linux: share a port from the window.** **Shared links** gives a port of
  this computer a public address, through your own server or the free relay,
  with a password, a time to stop, and a QR code for your phone. **Quick share**
  (Ctrl Shift S) lists the dev servers running here, one click each.
- **Linux: the requests that reached a share**, with what your program answered.
  Send one again, change it first, or copy it as a `curl` command.
- **Connect (Mac): the invitation waits until the other computer can reach
  you.** It offers to choose who can, then brings you back to it.
- **Connect any two computers**: two Linux computers, two Macs, or one of each.
  **Connect** shows both directions on one page: the computers you use from here,
  and those that use this one. Until now only a Linux computer could be used,
  and only from a Mac.
  - **On Linux** another computer can now connect to this one: make an
    invitation, compare the key, and use its SSH, databases and web apps on
    `127.0.0.1`. It goes on with the window closed. On a server without a
    desktop: `tunnels connect invite`. It is off until you turn it on.
  - **On a Mac** you can now let another computer use services on this one. It
    connects out, so no port opens here. `tunnels connect pair` works there too.
  - A port that leads to one computer can't be offered to another.
- **Linux: Keep this computer awake** while a port is shared. It is off until you
  turn it on, in **Settings → General** or when you share.

### Changed

- A tunnel stopped for a locked key shows the command to unlock it with a
  Copy command button. The app and the notification, on the Mac and in
  Linux, also have Unlock key, which asks for the passphrase in a terminal
  and starts the tunnel again. A locked key on a jump host has them too. On
  the Mac, Test connection has Unlock key as well, and then tests again.
- When Test connection finds that the server refuses your key, type the
  server's password once and choose Add my key: Tunnels adds the public key,
  tests it, and doesn't keep the password. To do it by hand instead, the
  command to run on the server is there too, with your key already in it.
- On Omarchy the window's icon, in its title bar and the app list, is the same
  mark as in the bar, in the theme's colour.
- **Linux**: two downloads to choose from, named for what they are:
  `Tunnels-X.Y.Z-linux-desktop-…` (the window, the service and the command, in
  one install) and `Tunnels-X.Y.Z-linux-server-…` (without the window). The
  old names are still attached in 4.0, so that 3.x copies can update.
- **Mac: Open Terminal on a paired computer asks for the login in a small
  window** and opens the session, where it left you on the Terminal page.
- **Connect warns when an address is a virtual machine's private one**, which
  no other computer can reach.
- **Connect: a notification when a paired computer asks to share something
  new**, on Mac and Linux. Pressing it opens Connect.
- **Connect: the invitation window can be closed while it waits.** The
  invitation keeps working for its ten minutes, the Connect page says so, and
  you are asked to approve when the other computer uses it.
- **Files: the Transfers list closes by itself** about 15 seconds after
  everything has finished. A transfer that failed stays.
- **Incoming on the Mac, and Connect to a Mac on Linux, are now both called
  Connect.** What you paired before stays paired. `tunnels connect` takes
  `--computer NAME`; `--mac` keeps working.

### Fixed

- **Linux**: when `$SSH_AUTH_SOCK` names a socket that isn't there, Tunnels uses the
  agent that is running, in place of "Error connecting to agent".
- **Linux**: filling New tunnel from a pasted ssh command or an entry of
  `~/.ssh/config` no longer breaks the window or closes the app.
- **Linux: the window's text grows with the desktop's large text setting**,
  which it ignored.
- **Mac: the invitation says why it can't start**, for example a port that is
  in use, where it showed "Starting…" for good.
- **Known servers** shows a server's name, not the comment on its line in
  `known_hosts`, and finds the names of your servers when ssh scrambled them.
- Installing a key on a server works when its `authorized_keys` doesn't end in
  a new line, and when the account's shell is fish.

### Security

- **Connect: an approval names the key you compared.** Before, it named a number
  that starts over with the receiver, so an approval left open while the
  receiver restarted could have let in whoever used the next invitation.
- **Connect: Tunnels works out the fingerprint you compare by itself**, and the
  login that a pairing makes counts toward the login limit like any other.

## [3.6.0] - 2026-12-25

For the Mac and Linux. Linux gets a window of its own, and a computer that you
can't reach can now connect to your Mac.

### Added

- **Incoming: reach a computer that you can't connect to.** A virtual machine, a
  home server or a cloud server running Linux connects out to your Mac, and you
  use its SSH, databases and web apps on `127.0.0.1`. Pair it once with an
  invitation, compare the key and choose what you want to use. It is off until
  you turn it on, and needs no Remote Login. On the Linux computer:
  **Connect to a Mac** in the window, or `tunnels connect pair`.
- **Linux: a window**, like the Mac's, in a package of its own
  (`tunnels-app`, for Ubuntu 24.04, Debian 13, Arch and newer). It has your
  tunnels, their editor, Test connection, log and server's ports. Closing it
  keeps every tunnel running.
- **Linux: the terminal**, in the same window: hosts with groups and tags,
  sessions over a tunnel's own login, split view, find, 30 themes, snippets,
  command marks, and hosts with a password, kept in your desktop's keyring.
  Sessions and tunnels share one login limit.
- **Linux**: **Open Tunnels** in the tray and the Omarchy panel opens the
  window, a click on a notification opens it at that tunnel, and so does
  `tunnels app NAME`.
- **Files beside the terminal**, on the Mac and in the Linux window: open it
  from the session with **Files** (⌘4, or Ctrl Shift O on Linux). Upload and
  download files and whole folders, also by dropping them, with progress, Stop
  and Try again, and rename, delete or make folders.

### Changed

- **A release can be only for the Mac or only for Linux**, so you're asked to
  update only when something changes for you. On a Mac, `tunnels update --check`
  looks at the Mac's releases.
- **Linux**: `tunnels update` updates the window together with the service.
- **Mac**: Files is no longer a page of its own. It belongs to the session you
  open it from, starts in that terminal's folder, and closes with it.

### Fixed

- Uploading a file whose name is taken asks what to do: Replace, Keep both or
  Skip. It replaced the server's file without a word before. An upload that
  stops halfway no longer leaves half a file in its place.
- **Mac**: opening a terminal on a host that this Mac hasn't met yet offers to
  check its identity. It only showed ssh's "No ED25519 host key is known"
  before, every time.

## [3.5.0] - 2026-12-24

For Linux: Ubuntu and Debian get updates from an APT repository, every
download is signed, and the supported systems are fewer. Nothing changes in
the Mac app.

### Added

- **Linux: an APT repository** for Ubuntu and Debian, so Tunnels updates with
  the rest of your system. [Add it once](https://github.com/k4but0s4n/tunnels/blob/main/docs/linux.md#ubuntu-and-debian);
  `tunnels update` uses it too.
- **Linux downloads are signed**, with a key that is not on GitHub.
  The one-line installer and `tunnels update` refuse anything else.
- **Linux**: each download has a public record of the workflow and the commit
  that built it.

### Changed

- **Linux: Omarchy, Arch, Ubuntu 22.04, Debian 12 and newer** are what Tunnels
  is now built for and tested on. Debian 11 and Ubuntu 20.04 no longer get
  updates themselves.

### Removed

- **The `.rpm`** for Fedora, RHEL and openSUSE. If you use it, `tunnels update`
  can't update it: [switch to the one-line installer](https://github.com/k4but0s4n/tunnels/blob/main/docs/linux.md#from-the-rpm).
  Earlier releases keep their files.

## [3.4.1] - 2026-12-24

A fix for widgets that went blank after an update.

### Fixed

- **Widgets no longer go blank after an update.** macOS could keep running
  the old version's widgets and refuse what they drew. Tunnels now ends
  them when it quits, and once more the first time a new version opens.

## [3.4.0] - 2026-12-24

You can type in several sessions of a split at once, and a project's tunnels
can start when you enter its folder. It also fixes a crash in the Mac app's
settings.

### Added

- **Type in several sessions at once** (Mac). In a split, **Type in several**
  (⌥⌘I) lists its sessions; what you type then goes to all you ticked. Each
  one is outlined and says **Typing here too**, and a banner names them. It is
  off until you start it, and never on again after a restart. It stops when a
  session drops, or when you open, close or move one. A session that seems to
  ask for a password is left out, and pasting several lines asks first.
- **A project's tunnels can start in its folder.** After you approve a
  `.tunnels.toml` with `tunnels project`, a second yes and one line in your
  shell file (`tunnels hook zsh`, `bash` or `fish`) start its tunnels when you
  enter the folder, and pause them 30 seconds after you left it. Only for the
  file exactly as you approved it. The switches are in Settings › Advanced.
- `tunnels project` shows what is different in a file that changed since you
  approved it.

### Fixed

- The Mac app could crash when you opened **Settings › Advanced**.

### Security

- An imported tunnel never belongs to a project, whatever its file says, so
  entering a folder can't start it.
- A `.tunnels.toml` is read only if it is a regular file of at most 256 KB. A
  link to a device in a repository could make `tunnels` read without end.

## [3.3.0] - 2026-12-24

Tunnels tells you when a long command is done or a program needs you, jumps
between commands, and opens a server's folder in VS Code or Cursor. It also
closes a hole that let a server read your clipboard: please update. There was
no 3.2 release; what it would have brought is here.

### Security

- **Terminal**: a program on a server could read your Mac's clipboard through
  a request hidden in its output (OSC 52). Tunnels never answers that request
  now. This affects the Mac app from 2.0.0 to 3.1.0; please update.
- **Terminal**: a server can still copy text to your clipboard, but only from
  the session you are typing in, and without control or invisible characters.
- **Terminal**: a link clicked in a session opens only web pages, not files or
  other apps on your Mac.
- **Ports**: a program's name from the server is shown without control or
  invisible characters. On a server you share, another user could have used
  such a name to send control codes to your terminal through `tunnels ports`.
- **Updates**: **What's new** opens only this project's pages on GitHub.

### Added

- **Updates**: a card in the sidebar and a blue dot on the menu bar icon say
  that a new version is ready, also when macOS blocks notifications. The × on
  the card is **Not now**, until the next version.
- **Terminal**: a session you aren't looking at shows **Done** when a command
  ends and **Needs you** when a program there wants an answer. Tunnels also
  sends a notification: for commands longer than 30 seconds (or 10 seconds, 1
  or 5 minutes), and at most one a minute for each session. It shows the
  host's name and the time only, never the command or anything the server
  sent. Both have a switch in **Settings › General**.
- **Terminal**: ⌘↑ and ⌘↓ jump from one command to the next. Each shows a tick
  or a cross and how long it took, and ⇧⌘C copies what it printed.
- **Terminal**: the two need the server's shell to say where a command starts
  and ends. fish 4 does. For bash (4.4 or later) and zsh, Tunnels offers to add
  a small file there when you click the arrows: it shows you the file first,
  and the host's or the session's menu takes it out again.
- **VS Code and Cursor**: open a host's folder in them, from the host's menu
  or a folder in **Files**. Tunnels first says what that lets the server do,
  and doesn't open it when the editor could try every key you have.
- **Sidebar**: drag its edge to make it wider or narrower, so long host names
  fit. Double-click the edge for the usual width.
- **Settings › General** says when macOS blocks Tunnels' notifications, with a
  button that opens the right page of System Settings.

### Changed

- **Updates**: Tunnels looks for a new version every 6 hours instead of once a
  day, and no longer asks first. **Settings › About and updates** still turns
  the check off.

### Fixed

- **Terminal**: changing the theme or the text size no longer resets a program
  that is running, such as vim, to the wrong keys or paste mode.
- **Updates**: the notification for a new version counted as sent when macOS
  blocked it. It is now sent once you allow notifications.
- **Updates**: **Skip This Version** also removes the version from the menu
  and the sidebar at once.
- **Ports**: new ports are offered, and **What's on this server** lists them,
  when the server is itself a Mac. macOS names only your own user's programs.

## [3.1.0] - 2026-12-23

Your hosts are one list where every host can be edited and found by group or
tag. Long terminal output copies whole, and ⌘+ and ⌘− change the terminal's
text size.

### Added

- **Terminal**: ⌘+ and ⌘− make the text larger or smaller, also from the
  **View** menu. The size is kept: for a host with a size of its own it
  changes there, otherwise in **Settings › Appearance**.
- **Terminal**: hide the hosts you never open with **Hide from this list**.
  They wait under **Hidden** at the end, and typing their name finds them.
- **Terminal**: filter the hosts by group and tag with **Filter** in the
  search field, or by clicking a tag on a host's line. Typing a group's name
  finds its hosts too.
- **Terminal**: ⌘-click or ⇧-click to pick several hosts, and set their group
  or tags together, or connect to all of them.

### Changed

- **Terminal**: the boxes are gone. Your hosts are one list with a line for
  each, by group, with its address, how it logs in and when you last used it.
- **Terminal**: each host is listed once. When a host you saved has the name
  of another entry, the saved one is used and its details show the other.

### Fixed

- **Terminal**: every host can be edited, also one from `~/.ssh/config` or a
  tunnel, which only had **Save as a host**. Your changes are saved in
  Tunnels; `~/.ssh/config` and the tunnel stay as they are. An entry there
  without an `IdentityFile` says **No key**, and **Edit** fills in your first
  key.
- **Terminal**: a second host saved for the same server, as **Duplicate**
  makes, is listed too. It was saved but never shown.
- **Terminal**: selecting all of a long output and copying it no longer leaves
  out the older part. A session now keeps its last 25,000 lines; it kept 500,
  and dropped the rest as it scrolled away. **Find** reaches them too.

## [3.0.1] - 2026-12-22

A security release: it fixes what a full review of 3.0.0 found. Please update.
You don't have to do anything by hand afterwards.

### Security

- **Files, Edit**: a file from the server always opens in a text editor
  (TextEdit when no code editor is installed) and can never run. A server
  can't choose a name that puts the copy anywhere else.
- **Terminal and Files** go over an open connection only when it takes the
  same way to the server (jump hosts and proxy) and uses the same login. A
  host with another key or a password now logs in by itself, which counts
  toward the login limit.
- **AI agents**: on a Mac only Tunnels' window can allow a request; on Linux
  `tunnels agents allow` asks you to type yes. The guide now says what an
  agent that can run commands can do.
- **Requests**: `tunnels requests` and the agents' `list_requests` write out
  control characters instead of passing them on.
- **Shares**: at most 200 connections at once, a time limit for a whole
  request head, and someone's wrong guesses no longer lock out a visitor who
  is already in. Requests with two different lengths are refused.
- **Project files**: you see the values of `env` before you approve, and a
  file can't set `PATH`, `BASH_ENV`, `LD_…` or `DYLD_…`.
- **Export** leaves share passwords out; importing gives the share a new one.
- Every file Tunnels keeps is readable only by you.
- An address or user name that ssh could read as an option is refused.
- **Privacy and security** in the guide now says what Tunnels doesn't trust,
  and what the check of a Linux download does and doesn't show.

## [3.0.0] - 2026-12-22

Tunnels for the Mac is now a full app, not only a menu.

### Added

- **One window** with a sidebar: Tunnels, Terminal and its open sessions,
  Shared links, Files, Keys, Snippets, Known servers and Settings. It opens
  with the app (not at login), from the Dock and from the menu.
- **A tunnel's details beside the list**: open it in its app, its address,
  server, login and jump hosts, how many logins are left, each forward, its
  traffic, and the last 24 hours in words.
- **⌘K finds anything**: hosts, tunnels, snippets, commands and settings.
  ⌃⌥K opens it from any app.
- **Split view for up to four sessions**, on the same server or different
  ones: drag a session from the sidebar onto the left, right, top or bottom
  half of another. Every edge between them can be moved.
- **31 terminal themes**, dark and light, picked from a gallery that shows
  each one's colours in **Settings › Appearance**. A host's own theme can be
  picked from its details on the **Terminal** page.
- Each session shows its server's address under its name.
- **Settings inside the window**, on 8 pages, with a search field.
- **Terminal's start page**: type a host, `user@server` or an ssh command,
  or pick a recent one. The sidebar shows each session's folder and what is
  running, and a session can move to a window of its own.
- **Where Tunnels shows up**: turn the menu bar icon off, keep the Dock icon
  always, or let a click on the menu bar icon open the window.
- Menus at the top of the screen, with ⌘N, ⇧⌘N, ⌘T, ⌘1 to ⌘4 and ⌃⌘S.

### Changed

- A new look, in light and dark, that follows your Mac. If you had picked
  Dark, pick it again in Settings › Appearance.
- The menu under the menu bar icon is for a glance and quick switches; a
  tunnel that needs you is at the top, with what to do.
- **Split** opens a session of its own beside the current one, over the same
  connection, instead of a second terminal inside it.
- The terminal's theme is "Same as the app" unless you choose another, and
  it never changes the rest of Tunnels.
- An ssh command with options after the server (`ssh deploy@db -p 2222`) is
  read in full.

### Fixed

- A session no longer ends when its view closes: sessions keep running while
  you look at another page or close the window.
- Several sessions to one server that open or reconnect together log in once:
  the others wait for the first and go over its connection. When that login
  fails, they don't try too.
- Closing a session ends its ssh, and so does quitting Tunnels; it stayed
  connected in the background. When others go over its connection, it ends
  with the last of them instead of cutting them off.
- A session whose connection was lost opens again by itself, as it should
  have; a refused login is never tried again by itself.
- **Ports** and port offers also work on a saved host whose server has a
  tunnel, and saving one of several `~/.ssh/config` names for a server no
  longer hides the others.
- The menu's shortcut (⌃⌥T) opens the menu on macOS 27.

## [2.2.0] - 2026-12-21

### Changed

- Servers on your own network (private and loopback addresses, Tailscale's
  100.64.x, a bare name, or a `.local`, `.lan`, `.internal` or `.lab` name)
  get 10 logins in 10 minutes instead of 3. Two refused logins still stop a
  tunnel.
- Terminal: an icon rail, tabs in the title bar as clear chips, room around
  the text, and a strip on the right with Files, Snippets, Ports, Split,
  Find and Info. A host's settings close once it connects.
- Share a port, Quick share and Open with match their mockups; a QR code,
  the requests inspector switch, and Free relay work.
- Open shells in the menu says Connected, and Disconnect on hover.
- Each widget size has its own description.

### Added

- Settings, AI agents: the Claude Code command and an example request.
- Forward a Docker container… in the menu.

### Fixed

- The divider between split terminals is easy to see, and dragging it can
  no longer hide a side: each keeps a minimum width. Double-click it to
  even them out.
- **Split** shows when it's on (blue, **Unsplit**) and turns it off again;
  it no longer looked disabled. Closing the split ends the second terminal,
  and exiting the second shell closes the split instead of ending the tab.
- A `tunnels://` link (such as `tunnels://open`) no longer opens an empty
  New tunnel window as well.
- Killing the app (Force Quit, `kill -9`, a crash) no longer leaves its ssh
  tunnels running and holding their ports: a small watcher stops them at
  once. `kill`, logout and Ctrl-C now quit cleanly, like Quit.
- A request with an empty body (`Content-Length: 0`, such as an empty
  webhook POST) to a shared link was treated as "not HTTP": it skipped the
  requests inspector, or with a password the connection was closed.

## [2.1.0] - 2026-12-21

### Added

- **Saved terminal hosts with every option.** **+ Host** in the terminal
  opens an editor: address (or paste an ssh command), label, group, tags,
  and log in with a key, a password, an ssh agent or a security key. Jump
  hosts or a proxy, agent forwarding, a startup snippet, tmux or zellij
  sessions, environment variables, a theme and font per host, keep alive,
  Backspace and charset.

- **Passwords for terminal hosts, in the Keychain.** One try per login,
  counted toward the login limit, and never used by tunnels. **Set up a
  key** adds a key to the server with one password login, checks it, and
  then forgets the password.

- **Keychain, identities and known hosts.** The terminal window lists your
  keys (generate, import, copy the public key, install on a server, see what
  uses each), identities shared by several hosts, and `known_hosts` with
  fingerprints and changed identities.

- **New widgets.** A traffic ring, a Shared widget with a QR code, a One
  tunnel widget you pick in Edit Widget, a large widget with an hour of
  traffic and Quick share / Terminal / Pause all, and an extra large
  dashboard with shares, open shells and recent events.

- **More `tunnels://` links:** `open-forward/NAME`, `shell/NAME`,
  `terminal` and `quick-share`.

### Fixed

- **The panel lists only shells that are still connected.** A host whose
  tabs closed or dropped no longer stays under the tunnels; recent hosts
  are in Quick connect (⌘K) and the Dock menu instead.
- **A dropped terminal tab reopens once, even across sleep.** If the Mac
  slept while a tab was about to reopen, it tried right after waking, before
  Wi-Fi was back, and could spend a second login of the 3 in 10 minutes.
  It now waits for the network instead. Each automatic reopen is tied to
  its tab and attempt, so a closed or replaced tab is never reopened.
- **The terminal's pages are at the top of the sidebar** (⌘1 to ⌘4), and
  **Save and connect** is no longer cut off in the host settings.

## [2.0.0] - 2026-12-20

The first release since 1.2.0: it also brings everything listed under 1.3.0,
which was never released on its own.

### Added

- **Share without a server.** A port on this computer gets a public HTTPS
  address through [localhost.run](https://localhost.run), a free relay with
  no account. The address shows on the share's card once the relay gives it,
  with Copy and a QR code. Tunnels uses a key made for relays only, checks
  the relay's identity like any server's, and says plainly that traffic
  passes through the relay (**⋯ › Share a port through a free relay…**,
  `tunnels share --relay PORT`). See [Sharing](docs/sharing.md).

- **A password on a share.** Visitors type it in their browser before
  anything reaches your port. Tunnels checks it on this computer, never
  passes it to your app, slows down guessing, and lets you change it without
  stopping the share (**Ask for a password** when sharing,
  `tunnels share … --password`).

- **Webhook inspector.** Every share lists the requests that reached it,
  with headers, body and your app's answer. Replay one, edit and resend it,
  or copy it as `curl` (the list button on a share's card,
  `tunnels requests NAME`). In memory only; secrets are masked.

- **Quick share (⌃⌥S).** From any app: pick one of the dev servers running
  on this Mac (found by itself, with its name and project), share it through
  the free relay or your own server for an hour, and get the link copied and
  a QR code for your phone. `tunnels servers` lists them too.

- **Keep the Mac awake while sharing**, on by default in Settings.

- **Project tunnels.** A `.tunnels.toml` in a repository lists the tunnels
  the project needs. `tunnels run -- npm run dev` starts them, sets their
  variables (such as `DATABASE_URL`) and runs the command; the panel shows
  them under **This project**. Nothing connects until you approve the file,
  and keys always come from your own computer. See
  [Project tunnels](docs/projects.md).

- **AI agents (MCP).** `tunnels mcp` lets Claude Code, Cursor and other
  agents list tunnels, and ask to start one or share a port. Tunnels asks
  you first (Allow once, Always allow in this project, Deny); sharing to the
  internet asks every time, and agents never see keys. See
  [AI agents](docs/agents.md).

- **VS Code / Cursor extension** (`extensions/vscode`): this project's
  tunnels and every other one in the sidebar, **tunnels up**, **Share
  port…**, copy an address, and `Tunnels: 2 up · 1 shared` in the status bar.
- **Raycast extension** (`extensions/raycast`): search tunnels, start or stop
  (↵), share a port (⌘S), copy the local address (⌘C).
- `tunnels up` and `tunnels down` start or pause this project's tunnels.
  A `.tunnels.toml` may suggest a key file by path (used only if you have
  it), and `{port}` in `env` is the tunnel's local port.
- `tunnels list --json` also gives each tunnel's project, local port, and
  whether it's a share and when it stops.

- **One login, reused.** While a tunnel is connected, **What's on this
  server?** and **Check the server** go over its open connection, so they
  cost no login and don't count toward the 3 in 10 minutes. If that
  connection has just closed, they log in as before. See
  [One login, reused](docs/staying-unbanned.md#one-login-reused).

- **New ports show up by themselves.** Start a dev server on the server and
  the tunnel's card offers it within 30 seconds: "New on Cloud: 3000 · node",
  with **Forward** and **Ignore**. It is checked over the tunnel's own
  connection, so it never costs a login (Settings › Open with turns it off;
  `tunnels list` shows them, `tunnels ignore NAME PORT`).
- **Docker by name.** A forward made from a container keeps its name, and
  follows the container when it comes back on another port.
- **Open with.** A forward opens in the app that fits: Postgres and MySQL in
  TablePlus (or Postico, psql), Redis in redis-cli, MongoDB in mongosh, a web
  app in the browser at a saved path such as `/d/home`. Change it per
  service or add a rule in **Settings › Open with**; `tunnels open NAME`
  does the same from a terminal.

- **Forward editor** (the pencil on a forward): reach a port, a Docker
  container picked from a list (followed by name), or a Unix socket on the
  server such as `/var/run/docker.sock`; give the forward a label; open it
  at `grafana.localhost` instead of `localhost:8081`; and set its path.
- **Friendly local names.** `NAME.localhost` opens the forward in any
  browser. On a Mac, Tunnels also answers on port 80 of this computer, so
  the name needs no port; elsewhere it's `NAME.localhost:PORT`.
- **Chains of jump hosts.** This Mac → bastion → 10.0.2.14 → the server,
  each hop with its own single key and its own login limit (**+ Add hop**
  in the forward editor; `ssh -J a,b` commands keep every hop).
- **Built-in terminal** (Mac): your servers on the left, tabs and splits,
  ⌘K quick connect, snippets, and tmux reattach. A tab goes over a running
  tunnel's connection when there is one (no new login), and it offers to
  forward a dev server that starts in it. Tabs to the same server share one
  login.
- **Terminal extras.** zellij as well as tmux for reattaching; tabs that
  dropped when the Mac slept or changed Wi-Fi open again by themselves;
  `[[snippet]]` in `.tunnels.toml` (always asks first); and `tunnels ssh
  NAME [--tmux|--zellij]` on Linux and in the tray, over the tunnel's own
  login when it's up. Themes, any fixed-width font and size, and ⌘F
  search through the scrollback.
- **The terminal, one click away.** A Terminal button at the top of the
  panel, Shell and Files on each tunnel's card, a Shells list of open and
  recent hosts, Quick connect ⌘K next to New tunnel, ⌃⌥K from any app, and
  the shells in the Dock icon's menu.
- **Widgets show up in the gallery.** The widget extension is now linked
  like Xcode links one, so macOS can start it.
- **`tunnels ui`: S shares a port** through a free relay, and **c** opens a
  shell on the selected tunnel's server.
- **Remote files** (Mac): browse, upload (drag from Finder), download, and
  edit in your editor with saves going back, over the tab's own login.
- **Linux: a menu in the GNOME, KDE and Xfce top bar** (`tunnels tray`,
  started at login by the installer and the packages): what needs you, each
  tunnel with Pause, Resume and Reconnect, Share a port…, Pause all and Open
  Tunnels. GNOME needs the AppIndicator extension.
- **Shortcuts actions.** Start, pause or reconnect a tunnel, get its status
  or a share's link, share a port and get its address, pause or resume
  everything, all from the Shortcuts app.
- **Desktop widgets.** A small widget with how many tunnels are up, paused
  and shared; medium and large ones list them with Pause, Resume,
  Reconnect or Copy link.
- **Traffic on each card.** A connected tunnel shows how many connections
  are open through it and its speed each way (↓ down · ↑ up), with a
  sparkline of the last minute; each forward says "2 open" or "idle". Read
  every 2 s from the system's own counters for ssh's sockets (`nettop` on a
  Mac, `ss` on Linux); nothing passes through Tunnels to count it.

### Fixed

- **Jump hosts didn't connect.** The jump host's command started with a
  second `exec`, which the shell refused. Tested now against a real ssh
  server, through two hops.
- Saving a share or a project tunnel in the editor dropped its share
  settings (password, end time, address) and its project.
- Linux: while one tunnel was connected, another tunnel dropping, or a port
  list finishing, could go unnoticed until the first tunnel stopped.

## [1.3.0] - 2026-12-13

### Added

- **Share a port through your own server.** Give a port on this computer a
  public address such as `https://share.example.net`, through a tunnel's
  server: no account, no relay, no cap. **Check the server** (one login)
  says what it allows and which web server it has, and Tunnels gives the
  Caddy (or nginx) settings to add. A share is its own tunnel with Copy, a
  QR code and an end time, after which it pauses by itself (**⋯ › Share a
  port from this Mac…**, `tunnels share`, `tunnels share-check`). See
  [Sharing](docs/sharing.md).

- **What's on this server?** One login lists the ports listening on a
  tunnel's server, with the program and Docker container names, and
  **Forward** adds one to the tunnel (**⋯ › What's on this server…** on the
  Mac, `f` in `tunnels ui`, `tunnels ports NAME` and `tunnels forward NAME
  PORT`). It counts as one login within the limit.

- **A coloured badge on the menu bar icon.** Green with a check while a
  tunnel is up, yellow with a pause sign when everything is paused (or with
  circling arrows while reconnecting), red with "!" when a tunnel needs
  you. Each badge keeps its own symbol, so it reads without colour.

- **On-demand tunnels.** Turn on **Only while something uses it** in the
  editor (or `tunnels on-demand NAME 10`): Tunnels holds the tunnel's ports
  on this computer and logs in only when an app first connects, then stops
  after the minutes you chose with nothing connected. The tunnel shows
  **Ready · connects when used** meanwhile, and how many connections are
  open while it is up. It is still one login per start, so the limit of 3
  logins in 10 minutes holds.
- **Network rules.** Run a tunnel **only on** some Wi-Fi networks, such as
  at home, or **not on** some, such as a café (editor, or `tunnels networks
  NAME only Home, Studio`). Elsewhere it shows **Held on this network** and
  does not log in. `tunnels wifi` prints the network's name as Tunnels reads
  it. On the Mac, macOS asks once to allow Location Services, because it
  treats the Wi-Fi name as location; Tunnels asks only when a tunnel has a
  rule, and never reads where you are.

- **Groups.** Give tunnels a group, such as Work or Home lab, in the
  editor (or with `tunnels group NAME GROUP`). The Mac panel, the Omarchy
  panel, `tunnels ui` and `tunnels list` show tunnels under their group with
  how many are up, and the whole group pauses and resumes together: **Pause
  group** in the panel, `a` in `tunnels ui` and the Omarchy panel, and
  `tunnels pause @Work` / `tunnels resume @Work`. On the Mac a group folds
  shut with its chevron.
- **Undo Remove, and Recently removed.** Removing a tunnel no longer asks
  first: the panel shows **Undo** for a few seconds, which puts it back as it
  was, and the **⋯** menu keeps
  it under **Recently removed** for 30 days. `tunnels removed` lists them and
  `tunnels restore NAME` puts one back, paused. `u` in `tunnels ui` undoes
  the last delete.
- **Open the panel from any app** on the Mac with **⌃⌥T** (Settings →
  General → Keyboard, where you can turn it off or pick other keys).
- **`tunnels://` links**, for Shortcuts ("Open URLs"), Raycast, Alfred or a
  bookmark: `tunnels://pause/NAME`, `resume`, `toggle`, `reconnect`,
  `pause-all`, `resume-all` and `open`. `@GROUP` works in place of a name.
- **Shell completion:** `tunnels completion bash|zsh|fish` completes
  commands, tunnel names and `@groups`.

### Changed

- **"Local port in use" names the program and offers a free port**
  everywhere: in `tunnels ui`, the Omarchy form, `tunnels add`, and when a
  running tunnel stops on it ("Local port 8080 is already used by node
  (process 4312). Quit node, or pick another port, such as 8081."). The Mac
  editor already did this.
- Before an older `tunnels.json` (or one written by a newer Tunnels) is
  rewritten, a copy is kept as `tunnels.vN-backup.json`.

## [1.2.0] - 2026-12-12

### Added

- **"Update available" on the Mac, without a window popping up.** When a
  scheduled check finds a new version, the panel shows a quiet row at the top
  (**Install…** and **What's new**), the **⋯** menu offers **Install update
  X…**, and one notification tells you once per version. **Install…** opens
  the usual signed update. Settings → General → Updates → **Tell me when an
  update is available** (on by default); turned off, Sparkle shows its own
  window as before.
- **`tunnels update` on Linux, for every distribution.** It installs the
  latest release the way you installed Tunnels: in place in your home
  folder for `get.sh` and the `.tar.gz`, through apt for the `.deb`, and
  through dnf or zypper for the `.rpm` (each download checked against its
  SHA-256). On the AUR it points you to your AUR helper. `tunnels update
  --check` only looks. The panel has an **Update** button and `tunnels ui`
  has **U**.
- **"A new version is available" on Linux.** tunnelsd checks GitHub once a
  day and tells you once per new version, with a notification, a line in the
  panel, in `tunnels ui` and under `tunnels list`. Settings has a switch to
  turn it off and a **Check now** button.

## [1.1.0] - 2026-12-12

### Changed

- **A bigger, bolder menu bar icon.** The hill now fills the menu bar's
  height like the icons beside it, with lines as heavy as SF Symbols. The
  state marks (reconnecting, paused, needs you) stay clear of it.

### Added

- **Tunnels for Linux, made for Omarchy.** A background service
  (`tunnelsd`, a systemd user unit) runs your tunnels with exactly the same
  anti-ban rules as the Mac app. On Omarchy 4.6 and later, an icon in the top
  bar shows them at a glance and opens a panel in Omarchy's style and theme
  (**Super + Ctrl + U**): pause, resume, reconnect, open, and see why one
  stopped. On any desktop, `tunnels ui` is a full-screen terminal
  interface. See [Tunnels on Linux](docs/linux.md).
- **Linux packages for every distribution:** a `.deb` for Debian and Ubuntu,
  an `.rpm` for Fedora, RHEL and openSUSE, and a one-line installer for
  everything else (`curl -fsSL …/linux/get.sh | sh`), for x86_64 and arm64.
  They run on Debian 11, Ubuntu 20.04 and newer.
- The Omarchy panel has the new-tunnel form, each tunnel's log and 24-hour
  history, and Settings (notifications, start with your session,
  diagnostics, keys, about), all in the panel itself.
- **`tunnels ui`**, a full-screen terminal interface (Linux and macOS).
- New commands: `tunnels add`, `import`, `edit`, `remove`, `test`, `trust`,
  `log`, `diagnostics`, `watch`, `pause-all` and `resume-all`, and `--json`
  for `list`.

## [1.0.1] - 2026-12-12

### Fixed

- A pasted command with a key like `-i ~/.ssh/id_ed25519` showed the key as
  missing. The `~` is now expanded, as ssh does.
- The menu bar panel slid sideways when a card grew or shrank while it was
  open (for example when tunnels reconnected). It now stays under its icon.
- Port 5433, a common second Postgres port, no longer gets an **Open**
  button.

## [1.0.0] - 2026-12-11

The first public release. Everything up to 0.11.0 was built and tested in
private test builds; 1.0.0 makes the repository public, turns on signed
automatic updates and adds Homebrew.

### Added

- **Automatic updates.** Tunnels checks for new versions (it asks you first),
  shows what's new and installs them itself. Every update is signed, and
  Tunnels checks the signature before installing. Settings → General →
  Updates, and **Check for Updates…** in the panel's **⋯** menu.
- **Install with Homebrew:** `brew trust k4but0s4n/tap` once, then
  `brew install --cask k4but0s4n/tap/tunnels`.

## [0.11.0] - 2026-12-11

### Added

- **Keys in 1Password, Secretive or on a YubiKey.** In the editor, **Key →
  From an ssh agent** lists the agents on this Mac and the keys each offers.
  Tunnels still offers the server only that one key, and checks before each
  connection that the agent offers it, so a locked agent never costs a
  login. `IdentityAgent` in `~/.ssh/config` and in pasted commands is read
  too. Only the socket path and the public key are stored.
- **Copy diagnostics** (Settings → General → Troubleshooting, and the
  panel's **⋯** menu): a report for bug reports with versions, each tunnel's
  setup and state, recent events and ssh's last lines. Names, IP addresses,
  key paths and fingerprints are hidden unless you choose to include names.
  Never keys or passphrases.

## [0.10.2] - 2026-12-11

### Added

- **Automatic updates, built in but off for now.** Tunnels includes Sparkle 2
  for signed updates that it checks and installs itself. They switch on in
  the first release built with an update feed and key, once the repository
  is public; until then nothing is checked and nothing is shown.

### Fixed

- A tunnel to a new server said to connect once in Terminal, while its
  **Check its identity…** button does that inside Tunnels. The message now
  points to the button (Terminal only behind a jump host, where the button
  can't help).
- The service check's message for a service that isn't running now says so
  first, instead of leading with an https hint.
- The example in **Paste ssh command…** no longer shows the address as a
  link.

## [0.10.1] - 2026-12-11

### Changed

- **A new app icon** that matches the menu bar icon: the same hill with a
  tunnel at its foot, in white on the indigo-to-teal tile, with light at
  the end of the tunnel.
- **A nicer installer window.** The DMG opens on a light, branded window:
  Tunnels on the left, an arrow, the Applications folder on the right, and
  one line saying what to do. The disk has the app's icon.

## [0.10.0] - 2026-12-11

### Added

- **Paste an ssh command.** Paste the command you already use, such as
  `ssh -N -L 9443:localhost:9443 -i ~/.ssh/key me@server`, and Tunnels fills
  in the new tunnel: server, user, port, key, `-L`/`-R`/`-D` forwards and
  `-J` jump host. It says what it left out. Find it at the top of the
  editor, in the empty panel and in the panel's **⋯** menu.
- **Check that the service answers.** An optional check, through the tunnel,
  that a web page answers (https or http, any path) or that a port answers.
  It runs every minute while the tunnel is up and never logs in to the
  server again. The card shows "Service answers" or "Service not
  answering", and why.
- **Open on the card.** A web forward that is up has an **Open** button right
  on its card. Right-click to copy `https://localhost:9443` and the other
  addresses.

### Changed

- **Open** now uses https for ports ending in 443 (443, 8443, 9443…) and
  offers no Open for database and mail ports. You can set it per forward
  under **In the browser**.
- Renaming a tunnel, or changing its service check or **In the browser**,
  no longer restarts it.

## [0.9.4] - 2026-12-11

### Fixed

- After you added your first tunnel, the menu bar panel kept the height of
  the taller "Add your first tunnel" card. Its content floated in the middle
  of an oversized, see-through window. The panel now always fits its
  content, with its top edge under the menu bar.

## [0.9.3] - 2026-12-11

### Changed

- The tunnel editor no longer fills in this Mac's user name as the server
  user. That guess was often wrong, and the server refused the login. The
  field now starts empty and says what to type.
- You can type or paste `user@server` into Server, as in an ssh command.
  The part before `@` goes to User.

### Fixed

- An error such as "Enter the user name to log in with." stayed on screen
  after you had fixed it. It now goes away as soon as you change a field.

## [0.9.2] - 2026-12-11

### Fixed

- Cmd-Tab could not bring back Settings, a tunnel's window or the log once
  you switched to another app. While one of these windows is open, Tunnels
  now shows in Cmd-Tab and the Dock, and goes back to the menu bar only
  when you close the last one.

## [0.9.1] - 2026-12-11

### Added

- Tunnels is open source under the MIT License (`LICENSE`). Settings → About
  and the README say so.

### Changed

- **A new menu bar icon, "Through the hill":** a line drawing of a hill with
  a tunnel at its foot. It follows the light or dark menu bar. A small mark
  at its top right shows the state: circling arrows while reconnecting, a
  pause sign (and a dimmed hill) when all are paused, "!" when a tunnel
  needs you, and no mark when all are up.

### Fixed

- Settings, the editor, the log and the other windows opened behind the app
  you were using. They now open in front and take the keyboard.

## [0.9.0] - 2026-12-11

A new look based on the design mockup: Liquid Glass on macOS 26, with
standard materials on macOS 14 and 15.

### Added

- **A glass panel instead of a plain menu.**
  - It opens with a summary, such as "2 up · 1 reconnecting · 1 needs you".
  - Each tunnel is a card with its route, its kind, and a status label that
    uses shape, colour and words.
  - While a tunnel waits to reconnect, a ring counts down. It stays still
    when Reduce motion is on.
  - Clicking a card opens it: the forwards in words, with **Open ↗** for web
    ports; recent events; a bar of the last 24 hours; and quick actions.
  - A stopped tunnel shows what happened and what to do.
- **The menu bar icon** has a different shape for each state: all up,
  reconnecting, needs you, and all paused.
- **A first-run welcome screen** lists the servers in `~/.ssh/config`. Each
  server shows whether it is ready, has a key with a passphrase, uses a jump
  host or needs a key. An editor opens, filled in, for each server you pick.
- **A screen for when there are no tunnels yet**, with **New tunnel** and
  **Import from ~/.ssh/config**.
- **A new editor.** It has:
  - a choice of Forward, Reverse or SOCKS;
  - a diagram of where the traffic goes;
  - checks as you type: the server name is found, the key is readable, and
    the app holding a busy port is named, with a free port offered;
  - templates: web app, database, browsing proxy, local dev server;
  - a live preview of the exact ssh command;
  - how many logins a test would use;
  - **Save and start**.
- **Test connection as steps:** find the server, connect, check its identity,
  log in. It stops where something fails, says what to check and offers
  **Copy the public key**. It never sends a login to a server whose identity
  is not known yet.
- **Trusting a new server in the app.** You compare its fingerprint, and
  Tunnels adds the key to `~/.ssh/known_hosts`, only when you confirm it.
  Reading the key counts against the login limit.
- **A clear warning when a server's identity changed.** It shows the old and
  new fingerprints, and the exact command to remove the old key. A changed
  key is still never accepted for you.
- **Log and history** in one window, with a sidebar:
  - a bar of the last 24 hours (kept across restarts in `history.json`);
  - "96% up · 3 drops · longest 7 min";
  - a timeline in plain words;
  - ssh output you can search, copy and save.
- **Notifications with Reconnect and Show log buttons.** Several failures at
  once become one notification, and each kind can be turned off.
- **Settings in tabs:**
  - **General**: notifications, and installing the `tunnels` command into
    `~/.local/bin` without a password;
  - **Keys**: each key and whether it is unlocked;
  - **About**.
- **A new app icon.**

### Changed

- Building needs Xcode 26 or later (for the Liquid Glass APIs). The app
  still runs on macOS 14.

### Fixed

- A stopped tunnel's short status was cut off at the first dot, even when
  the dot was inside a path such as `~/.ssh`.

## [0.8.0] - 2026-12-11

The first versioned build, signed with a Developer ID certificate. It was
tagged but not published as a download.

### Added

- A menu bar app that keeps SSH tunnels up. It handles local forwards (`-L`),
  reverse forwards (`-R`) and SOCKS proxies (`-D`). Optionally, a tunnel can
  go through a jump host.
- Rules that keep a server from banning your address:
  - Each tunnel offers exactly one key (`IdentitiesOnly=yes` with `-F none`).
  - No server gets more than 3 logins in any 10 minutes, counted across all
    tunnels.
  - A tunnel stops after the server refuses its key twice.
- Reconnecting by itself after the network drops or the Mac wakes. The waits
  between tries are 5 s, 15 s, 30 s, 1 min, 2 min, then every 3 minutes.
- Host-key checking that stays on. An unknown or changed server identity
  stops the tunnel and the app explains why.
- A check, before connecting, that a key with a passphrase is unlocked in the
  agent or the macOS Keychain.
- A tunnel editor that checks what you type:
  - It can fill in the details from a `Host` in `~/.ssh/config`.
  - It checks that the port is free, the key file is readable and the host
    name resolves.
  - **Test connection** runs one login.
- A log for each tunnel, and notifications when a tunnel stops for good or
  comes back after more than 5 minutes.
- Open at login, plus import and export of the tunnel list. The list holds
  key paths only.
- The `tunnels` command: `list`, `pause`, `resume`, `reconnect` and
  `--version`.
- Versioning:
  - a `VERSION` file;
  - `scripts/bump-version.sh`;
  - this changelog;
  - the version shown in Settings and by `tunnels --version`.
- Documentation in [docs/](docs/README.md).

### Fixed

- Ad-hoc signing failed because the entitlements file had `--` inside an XML
  comment.
- The control socket test failed on macOS because the socket path was longer
  than macOS allows (104 bytes).

[Unreleased]: https://github.com/k4but0s4n/tunnels/compare/v5.5.1...HEAD
[5.5.1]: https://github.com/k4but0s4n/tunnels/compare/v5.5.0...v5.5.1
[5.5.0]: https://github.com/k4but0s4n/tunnels/compare/v5.4.0...v5.5.0
[5.4.0]: https://github.com/k4but0s4n/tunnels/compare/v5.3.0...v5.4.0
[5.3.0]: https://github.com/k4but0s4n/tunnels/compare/v5.2.0...v5.3.0
[5.2.0]: https://github.com/k4but0s4n/tunnels/compare/v5.1.0...v5.2.0
[5.1.0]: https://github.com/k4but0s4n/tunnels/compare/v5.0.1...v5.1.0
[5.0.1]: https://github.com/k4but0s4n/tunnels/compare/v5.0.0...v5.0.1
[5.0.0]: https://github.com/k4but0s4n/tunnels/compare/v4.2.0...v5.0.0
[4.2.0]: https://github.com/k4but0s4n/tunnels/compare/v4.1.0...v4.2.0
[4.1.0]: https://github.com/k4but0s4n/tunnels/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/k4but0s4n/tunnels/compare/v3.6.0...v4.0.0
[3.6.0]: https://github.com/k4but0s4n/tunnels/compare/v3.5.0...v3.6.0
[3.5.0]: https://github.com/k4but0s4n/tunnels/compare/v3.4.1...v3.5.0
[3.4.1]: https://github.com/k4but0s4n/tunnels/compare/v3.4.0...v3.4.1
[3.4.0]: https://github.com/k4but0s4n/tunnels/compare/v3.3.0...v3.4.0
[3.3.0]: https://github.com/k4but0s4n/tunnels/compare/v3.1.0...v3.3.0
[3.1.0]: https://github.com/k4but0s4n/tunnels/compare/v3.0.1...v3.1.0
[3.0.1]: https://github.com/k4but0s4n/tunnels/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/k4but0s4n/tunnels/compare/v2.2.0...v3.0.0
[2.2.0]: https://github.com/k4but0s4n/tunnels/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/k4but0s4n/tunnels/compare/v2.0.0...v2.1.0
[2.0.0]: https://github.com/k4but0s4n/tunnels/compare/v1.2.0...v2.0.0
[1.3.0]: https://github.com/k4but0s4n/tunnels/compare/v1.2.0...v2.0.0
[1.2.0]: https://github.com/k4but0s4n/tunnels/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/k4but0s4n/tunnels/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/k4but0s4n/tunnels/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/k4but0s4n/tunnels/compare/v0.11.0...v1.0.0
[0.11.0]: https://github.com/k4but0s4n/tunnels/compare/v0.10.2...v0.11.0
[0.10.2]: https://github.com/k4but0s4n/tunnels/compare/v0.10.1...v0.10.2
[0.10.1]: https://github.com/k4but0s4n/tunnels/compare/v0.10.0...v0.10.1
[0.10.0]: https://github.com/k4but0s4n/tunnels/compare/v0.9.4...v0.10.0
[0.9.4]: https://github.com/k4but0s4n/tunnels/compare/v0.9.3...v0.9.4
[0.9.3]: https://github.com/k4but0s4n/tunnels/compare/v0.9.2...v0.9.3
[0.9.2]: https://github.com/k4but0s4n/tunnels/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/k4but0s4n/tunnels/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/k4but0s4n/tunnels/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/k4but0s4n/tunnels/releases/tag/v0.8.0
