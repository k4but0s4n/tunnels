# Privacy and security

Tunnels is a client only. It has no server, no account and no telemetry.
Nothing leaves your Mac except the SSH connections you set up, the OpenVPN networks you
add and turn on, with what you send through them, the check for
updates, which you can turn off, questions to an AI, if you connect one
and ask, a search for machines on your own network, when you press
**Search**, a Proxmox server or ESXi host you added, a Check Point SASE tenant you added,
and your setup, if you keep the same one on another computer of
yours.

## What Tunnels stores

Everything is in `~/Library/Application Support/Tunnels/`, a folder only you
can open (mode 700), and each file in it can be read only by you (mode 600):

- the tunnel list: for each tunnel the name, server, port, user, the **path**
  of the key, the forwards, any jump hosts, and whether it is paused;
- the terminal hosts, identities and snippets you saved;
- the last 24 hours of each tunnel, which app opens what, and the projects
  and AI agents you allowed;
- which AI you connected, if any, and what it may be told, also whether it may see your servers'
  readings and Terminal sessions without asking, but not its key;
- what **Keys** found about your servers (`server-checks.json`): their software and encryption, the
  public keys that can log in where you read them, the names you gave those, and the web consoles you
  added. And which servers need post-quantum encryption (`encryption.json`). Nothing secret is in them;
- your SASE tenants and what each said last: names and addresses of regions, gateways,
  tunnels and applications, and the names of user groups. The MCP package you chose is
  unpacked there too;
- what you changed in a SASE tenant from this Mac in the last 30 days (`sase-changes.json`),
  so that it can be put back: the names you typed or chose, and for a list of rules, a
  group's members or an object what was there before. Never a key or a tunnel's shared key;
- what the desktop widgets show, on the Mac, in the folder that Tunnels shares with them: the
  names and states of your tunnels, networks and servers, and their last hour of traffic. Also
  what each tunnel connects, the public address of a share that is on, the names of your open
  Terminal sessions, and the last things that happened. A server without a name of its own is
  there by its address;
- the password of a share, if you set one. It is made to be handed out, so
  it is in plain text.

[Files](files.md) lists every file. **Export** writes the list without share
passwords, also to a file only you can read.

## What Tunnels never stores or asks for

- Your SSH private keys. Only their paths. (The key inside an OpenVPN profile is part of
  that profile, which is in your Keychain, or on Linux in a file that only you can read.)
- Passphrases. Keys with a passphrase are unlocked by macOS
  (`ssh-add --apple-use-keychain`); you type the passphrase in Terminal, never
  in Tunnels.
- An AI's sign-in or API key in a file. It goes to your Mac's Keychain (item
  "Tunnels: AI"), on Linux to the desktop's keyring.
- The API key of a SASE tenant in a file. It goes to your Mac's Keychain (item "Tunnels
  SASE"). The tokens and user names in Check Point's answers are dropped as they are read.
- What an AI was asked and answered. What goes to one, and what never does, is in
  [AI in Tunnels](ai.md#what-is-sent). Passwords and other secrets are
  [taken out](ai.md#in-a-terminal-session) before a question leaves.
- What you ran in a terminal session, and what it printed. While an AI is connected, the
  Mac app keeps it in memory for **Ask** until the session closes, never in a file.
- Passwords for tunnels. A tunnel only ever logs in with a key.
- A terminal host's password in a file. If you choose **Password** for a
  saved terminal host, it goes to your Mac's Keychain (item "Tunnels terminal
  password") and nowhere else. ssh gets it from Tunnels itself acting as its
  askpass helper, which answers only a password prompt, only for an ssh that
  Tunnels started, and only with that host's item. Each such login gets one
  try (`NumberOfPasswordPrompts=1`) and counts toward the login limit.
- Anything about the traffic that goes through a tunnel.
- **Where you are.** Only a way in [for a Wi-Fi](user-guide.md#more-than-one-way-in)
  needs Location Services, because macOS counts the Wi-Fi's name as your location.
  Tunnels reads that name on your Mac, asks for no position and sends it nowhere.

## What Tunnels runs

- `/usr/bin/ssh`, Apple's own, for each tunnel and for **Test connection**. The
  arguments are listed in [How Tunnels keeps you from being
  banned](staying-unbanned.md#the-ssh-command).
- `/usr/bin/ssh-keygen -l` to read a key's fingerprint, and `/usr/bin/ssh-add
  -l` and `--apple-load-keychain` to see which keys are unlocked.
- `/usr/bin/ssh-keyscan`, only when you open **Check its identity…** for a
  new server, to show its fingerprint. It counts against the login limit.
- `/usr/bin/ssh -vv` without any login, only when you press **Check** under **Keys**, to see how a
  server encrypts. It tries no key and no password, and counts against the login limit.
- One connection to a web app that you added under **Keys**, when you check it. It ends before
  anything is asked.
- `/usr/sbin/lsof`, to name the program that holds a port that you typed in
  the editor. This is local only.
- `/usr/bin/ssh-keygen` to make a key (**Keys › Generate key**), and with
  `-R` to forget a server under **Known servers**.
- `/usr/bin/sftp` over a session's own connection, for **Files**.
- Its own receiver, only while **Connect** lets others connect here. It is off until you
  turn it on, and then listens on `127.0.0.1` unless you choose a network. It
  runs in macOS's sandbox, and on Linux it locks itself in with the kernel's
  seccomp and Landlock: it can't read your files or start programs. Only computers you paired and approved can log in, and each
  can open only the ports you allowed, for this Mac alone. It gives them no
  shell, files or commands. Its key is in your login
  Keychain, and on Linux in a file that only you can read.
- `tunnels-network` and `tunnels-openvpn`, which come with Tunnels, only while a
  network under **Connect › Networks** is on. They connect to the server in that
  network's profile and to nothing else, and run as you, not as an administrator.
  The profile, with its private key, is in your login Keychain, and on Linux in a
  file that only you can read (`~/.config/tunnels/networks`). The password is
  saved in the same place only if you ask for it, and deleted when the server
  refuses it. When you add a server without its CA certificate, Tunnels asks it for
  its certificate first and sends no login until you have confirmed it. A `.p12` file
  is opened with your computer's own `openssl`. With a DNS there, `tunnels-network` asks
  that server through the tunnel whether it answers, before your Mac uses it, and again
  while it doesn't. How much goes through is counted in bytes, never what it is or where
  it goes.
- `tunnels-device`, on the Mac, only if you turn on **Whole network** and an administrator
  allows it. It is the one part of Tunnels that runs as root, and only while a whole network
  is on: it makes a network device with the routes you chose, sets the DNS if you chose one,
  blocks what would leave outside the tunnel, and takes all of it back at the end. The block
  is rules for the firewall that is part of macOS, in a place of their own: your other rules
  stay and still count. It is a copy in `/Library/PrivilegedHelperTools` that
  only root can change, and answers only the user who installed it. Any program that runs as
  you could ask it for the same, a full tunnel, another DNS and a block included, for as long
  as that program runs. If you don't want that, don't allow it: the services you add need none of it. While a whole network is on, every app on the
  Mac can reach it, and nothing there can open a connection to the Mac.
- One fixed script on a server, over a session's own connection, only when you
  click the arrows for jumping between commands. It first asks which shell you
  have there and changes nothing. After you click **Add it**, it copies your
  `~/.bashrc` or `~/.zshrc`, adds one line to it, and writes the small file
  that Tunnels showed you. **Remove the command marks** in the host's menu
  takes both out again.
- On the Mac, one fixed script on a server that only reads how full its disk
  and memory are, how busy it is and which containers it has: of each its name, image,
  state, ports and Compose project. For a server whose containers you have open on the page,
  a second one reads their processor and memory use, start time, restarts, memory limit and
  last health checks' times. They run every 10 to 30 seconds while the Servers page is on
  screen. When it isn't, the first runs every minute and the second not at all. Both name the fields they ask for, and never ask for a container's
  environment, command, mounts, other labels or log. They don't use `sudo`. It goes
  over a connection that is open anyway and puts nothing there. Only for a server
  you chose with **Monitor in Servers…** does Tunnels log in for it and keep a
  connection, which forwards nothing and opens no shell. Agents, the command line
  and scripts can't turn that on. It logs in with a key. A **saved password** it uses by
  itself only after you said yes for that server, with **Use the saved password**, **Add and monitor**,
  **Monitor** or its tick, each next to a text that says so, and only on
  your own network: a private address, also of each jump host, with an identity you
  accepted. `ssh` gets the password from Tunnels, which reads it from your Keychain for
  each login. It is in no argument, setting, file or log. It goes to that server only
  after its identity was checked. Your yes is for that address, port, user and way
  there: when one of them changes, also through an import or another computer, it is
  gone. One refusal stops it until you say so, also after a restart.
- On the Mac, one fixed script on a server when you close a session that has no
  command marks. It reads the list of processes to see whether a command still
  runs in your session, and changes nothing. Only the name of that program comes
  back, and it isn't kept.
- A search of your own network, on the Mac, only when you press **Search** under
  **Find on Your Network…**. It tries ports 22, 8006 and 902 of each private address of
  the networks you ticked once, through your Wi-Fi or cable, at most 254 a network and
  eight networks, and closes each connection
  without sending anything. It then reads which addresses your Mac knows
  (`/usr/sbin/arp -an`) and asks your network for their names. It never logs in,
  never uses a VPN, and doesn't try port 22 of servers you have already. Agents,
  the command line and scripts can't start it. What it finds is forgotten when you quit,
  except what you add.
- Your own command on several servers, when you use **Run on several
  servers**. You see the command, the servers and the number of logins first. One
  that could change something runs on the first server, and on the rest only
  when you say so.
- Two fixed scripts on a server, only in **Replace a key everywhere** and only
  for the servers you ticked. The first adds the new key's line to
  `authorized_keys`, with the restrictions of the old one, and keeps a copy of
  the file. The second takes the old line out, after the new key has logged in by
  itself. They carry public keys only.
- `curl` on Linux, to reach the AI you connected. The key is never on
  its command line.
- `grok`, only if you connected Grok and only when you ask, with all its tools
  taken away.
- `claude mcp`, `codex mcp` or `grok mcp`, only when you press **Connect…** or
  **Remove** beside that agent, to change its own list of servers.
- Check Point's MCP server for SASE, on the Mac, only for a tenant you added with a package or
  a command. It is Check Point's program, runs with Node.js as you, and gets the API key in
  its environment, not on its command line. Tunnels starts it for each reading, calls only the three
  tools that list networks and applications, turns its usage reports off, and throws away
  its log. For a tenant with a web address, Tunnels runs nothing and sends the key only
  there, over HTTPS, without following it to another address. Tunnels also signs in to Check
  Point's API with that key. It only reads from it, unless you chose **Read and change** for
  that tenant: then it sends the changes you ask for, and only kinds of change that are on a
  fixed list. All of it goes to Check Point's own addresses, or, for a tenant under **Other
  addresses**, to the one you typed. If you edit a tenant so that its key would go to another
  place, you type the key again; and if it is then another tenant, changes are off until you
  allow them. A tunnel's shared key that you type or make goes to Check Point
  once and is not kept. The keys and tokens in Check Point's answers are dropped as they are
  read. The members, groups and policies it gets are kept in memory, never in a file, except
  what the list of your changes needs.
- VS Code or Cursor, when you choose **Open in…** and agree.

Tunnels' own connections can't ask for a password: ssh runs in batch mode,
and the key checks run with `SSH_ASKPASS` removed. The only exception is a
terminal host you saved with **Password**, as described above.

## What Tunnels doesn't trust

- **An AI's answer.** It is shown as plain text. Its buttons come from a fixed
  list, a command it writes is never run, and the log line it points at is
  looked up in your log. See [AI in Tunnels](ai.md).
- **A server's files.** **Open in editor** always opens a text editor, so a
  file from a server can't run. A name that would put the copy in another
  folder is refused, and macOS marks the copy as coming from another computer.
- **What a server prints.** Text in a session can hold requests to your Mac.
  A server can put text on your clipboard (vim and tmux do), only from the
  session you are typing in and without control characters; it can never read
  the clipboard. A link you click opens only if it is a web page.
- **What a server says about its commands.** The marks for jumping between
  commands, and the signals behind **Done** and **Needs you**, come from the
  server, so a program there can fake them. They only say where or when: they
  never run, type or copy anything. A copied command is always one line, so
  pasting it doesn't run it. A notification shows the host's name and the time
  only, and each session can send at most one of each kind a minute.
- **A server open in VS Code or Cursor.** These editors let a server run
  commands on your Mac while a window on it is open. Tunnels says so before it
  opens one, and asks again when the host's address changes. They log in by
  themselves with your `~/.ssh/config`, so Tunnels opens them only for a host
  that uses one key there, and so do its jump hosts. An entry with another
  address counts only when `known_hosts` has the same host key for both. It shows you the lines to add and never changes
  that file. A server, a link, the command line tool or an AI agent can't
  open an editor.
- **A shared connection.** A session goes over an open connection only when it
  would log in the same way itself: same user, server, port, key, jump hosts
  and proxy.
- **What a server says about its health.** It is read as numbers and names. A
  number that makes no sense is left out, a name loses its hidden characters,
  and nothing in it is run.
- **A Proxmox server.** Tunnels takes only a token that can't change anything:
  it asks Proxmox what the token may do, each time, and refuses one with more
  than reading rights. It has no code to start, stop or change a machine. From a
  VM's guest agent it asks only for the disks, the system and the IP addresses. The
  token's secret is in your Keychain. It is sent only after the server showed the
  certificate you confirmed, or one your Mac trusts, and never to another address.
  A refused token isn't tried again by itself. Names from Proxmox are plain text, and
  agents are told to treat them as data. Agents see nothing of it until you
  turn on **Agents may read it**.
- **An ESXi host.** Tunnels takes only a user that can't change anything: it asks the
  host for the user's roles on everything it reads, each time, and refuses one with more
  than reading rights. It has no code to start, stop or change a machine. The password is
  in your Keychain. It is sent only after the host showed the certificate you confirmed,
  or one your Mac trusts, and only to a version Tunnels reads. The login that ESXi gives
  back is kept in memory only. A refused password isn't tried again by itself. Names and
  agents are as with Proxmox.
- **Restart…** for a VM or container doesn't use those logins. It opens your own terminal
  on the host and puts one command at the prompt, made from the machine's number alone.
  Tunnels never presses Return.
- **What a command answers on several servers.** It is shown as plain text and
  never kept in a file or run.
- **Another way to a server.** Each way must show the host key that you
  trusted for that server, before the login. All ways share one login limit,
  the strictest of them, and a refused key never makes Tunnels try the next way.
- **A session's folder and command, for a workspace.** The server's shell says
  them, so it could make them up. A folder is quoted before it reaches a
  shell. A command is one plain line that you see before it is saved. It waits at
  the prompt: Tunnels never presses Return.
- **The setup from another computer.** It comes only from one you paired, and
  only after a yes on both. It can't hold a key, a password, a proxy command, a
  snippet that types itself, variables or a share: a setup with one of them is
  dropped as a whole. New tunnels arrive paused. A change that would lead a
  running tunnel, or a saved password, to another address waits until you have
  seen both versions. So does one that turns off **Never shown to AI** or
  makes a snippet run without asking. If much is removed at once, you are
  asked first, and each change can be undone for 30 days.
- **Names and addresses.** A host or user name that ssh could read as an
  option is refused, also in an imported list.
- **AI agents.** An agent can't answer Tunnels' question for you: on the Mac
  only the window can say yes, and on Linux you type it in a terminal. This
  covers Tunnels' own tools. An agent that can run commands on your computer
  can use `ssh` by itself: see
  [AI agents](agents.md#an-agent-that-can-run-commands).
- **What a server asks while you type in several sessions.** Each key goes only
  to the sessions you ticked, all in view and outlined, and nothing a terminal
  answers by itself is passed on. A session that asks for a password is left
  out, and what you type there goes nowhere else. A server doesn't say that it
  asks for one, so this goes by the words on the screen: look before you type
  a password.
- **A folder you enter.** With `tunnels hook`, your shell tells Tunnels when
  you are in a project's folder. A file that you didn't approve for this, or
  that isn't exactly as it was then, starts nothing.
- **A project's `.tunnels.toml`.** You see each server, port and variable
  before you approve it, and a changed file asks again. It can't set variables
  that decide which programs run (`PATH`, `BASH_ENV`, `LD_…`, `DYLD_…`).
- **Visitors to a share.** Wrong passwords, connections and slow requests are
  limited: see [Sharing](sharing.md#limits-on-visitors).

## Downloads

- **The Mac app** is signed and notarized, and an update must match the key
  built into the app (below).
- **The Linux downloads** are signed since 3.5.0. `get.sh` and
  `tunnels update` install nothing without a good signature. The SHA-256 file
  only shows that a download is complete, because it comes from the same
  place (see [Releasing](releasing.md#signing-the-linux-downloads)).
- **The APT repository** is signed with a key of its own. `apt` refuses an
  index or a package that differs from what was signed. The setup in
  [Tunnels on Linux](linux.md#ubuntu-and-debian) trusts the key for this
  repository only, and lets it install nothing but `tunnels`.
- **Neither key is on GitHub.** Both stay on the maintainer's computer, each
  with a passphrase. Before anything is signed, a script checks GitHub's
  public record that our release workflow built the file from that release's
  tag. You can check it too: `gh attestation verify FILE --repo k4but0s4n/tunnels`.

## How the app is built

- **Hardened runtime**, signed with a Developer ID certificate and notarized
  by Apple.
- **Not sandboxed.** The App Sandbox cannot run `/usr/bin/ssh` with your keys
  and `known_hosts`, so Tunnels runs without it, like Terminal.
- **Two third-party libraries.** [Sparkle 2](https://sparkle-project.org)
  (MIT) is the standard for updating Mac apps outside the App Store. It
  downloads only the update feed from GitHub, and installs an update only if
  its EdDSA signature matches the key built into the app and Apple's
  notarization checks pass (see
  [Releasing](releasing.md#automatic-updates-sparkle)).
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) draws the
  terminal and connects to nothing. The core and the `tunnels` command use
  only Apple's frameworks.
- **Open source** under the [MIT License](../LICENSE), so anyone can read
  exactly what it does.
- **Agent keys stay in the agent.** For a key in 1Password, Secretive or
  on a YubiKey, Tunnels stores the agent's socket path and the public key,
  and asks the agent only which keys it holds. Signing happens in the agent.
- **Diagnostics are yours to share.** **Copy diagnostics** puts a text
  report on the clipboard and sends nothing anywhere. By default it hides
  names, IP addresses, key paths and key fingerprints.
- **Host-key checking is always on**, and a changed key is never accepted for
  you. A new server's key is added to `known_hosts` only after you compare
  its fingerprint and confirm it.
- **Local-only control.** The `tunnels` command reaches the app over a Unix
  socket (mode 600) in your own folder, so other users on the Mac cannot use
  it.

## How 5.0 was checked

Before 5.0.0, its code went through a security check of its own:

- **By reading** all of the new code, with one question: can a server, a Proxmox, another
  computer or an AI's answer make Tunnels run something, show a secret, or skip a check of
  who it talks to? No way was found.
- **With hostile answers.** Thousands of cut, changed and made-up answers go to everything
  that reads what others send. This found one fault: a broken name in an answer from a
  Proxmox, a paired computer or another program could stop the app. It is fixed, and the
  same answers are now part of the tests that run for every change (`HostileInputTests`).
- **For secrets** in the code and all of its history (gitleaks): none, only made-up ones in
  tests.
- **For known faults** in what Tunnels builds on: Sparkle, SwiftTerm, Go and its SSH
  library were compared with the published advisories. The receiver for Connect is now
  built with Go 1.27.5, which has the newest security fixes.
- **With code checkers** for the receiver (go vet, staticcheck, gosec): nothing that needed
  a change.

The project did this check itself; no outside company has audited Tunnels.

## Reporting a security problem

See [SECURITY.md](../SECURITY.md).
