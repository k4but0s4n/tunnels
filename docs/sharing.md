# Sharing a port

Tunnels can give a port on your computer a public address, such as
`https://share.example.net`, through **your own server**: a reverse forward
from the server back to your computer, and a web server on the server that
answers on the address. Nothing goes through anyone else's relay, there is
no account, and nothing is capped.

Use it to show a dev server to someone, receive webhooks, or try a site on a
phone.

## What you need

- A tunnel to your server that already works (its key, user and jump host
  are reused).
- For HTTPS (recommended): a domain or subdomain pointing at the server, and
  [Caddy](https://caddyserver.com) on the server (nginx works too). Caddy
  gets the HTTPS certificate by itself.
- On the server, `AllowTcpForwarding` must allow reverse forwards (it does
  unless someone turned it off).

## On the Mac

**Shared links › Share a port** (also in the menu, and **File › Share a
Port…**) opens one window for every way to share:

- **Port**: the port on this Mac. Tunnels fills in a dev server it finds
  running ("3000 (node), found running").
- **Through**: **Your server** (one of your shares through a web server) or
  **Free relay** (no server needed, see below).
- **Options**: **Inspect requests** (the webhook inspector below; turn it off
  and nothing is recorded, without restarting the share), **Password** (at
  least 8 characters), **Keep this Mac awake**, and **Stop sharing after**.
- Once it's up: a QR code for your phone, the address with **Copy link**,
  **Open inspector**, and **Stop sharing**.

To set up a new share through your own server:

1. In a tunnel's **⋯** menu, choose **Share a port from this Mac…**
2. Enter the port on this Mac (say 3000), the address people will open, and
   how long to share it.
3. **Check the server** logs in once and tells you whether the server allows
   it, which web server it has, and a free port there.
4. Copy the Caddy settings shown, add them to `/etc/caddy/Caddyfile` on the
   server, and reload Caddy (`sudo systemctl reload caddy`).
5. **Share**. The share appears as its own tunnel, with the address, a Copy
   button and a QR code. Pause it to stop sharing; it pauses by itself at the
   end time you chose.

With an AI connected in **Settings › AI**, **Describe it** beside the form fills it
in from a sentence, on the Mac and on Linux. See
[Describe a shared link](ai.md#describe-a-shared-link).

## In the Linux window

**Shared links → Share a port** has the same choices as on the Mac:

- **Port**: a dev server found running is filled in.
- **Through your server**: pick an address you shared before, or set up a new
  one. For a new one, the window shows the lines for Caddy or nginx to copy, and
  **Check the server** says what the server allows and picks a port that is free
  there. **Through the free relay** needs no server.
- **Ask for a password**, **Inspect requests**, **Keep this computer awake**
  (off until you turn it on), and **Stop sharing after**.

Then it shows the QR code and copies the link. **Shared links** lists your
shares, each with a switch. Turned on again after its time ran out, a share
lasts 1 hour, unless you change **Stops** beside it. Below them are the
requests that reached the picked one, with **Replay**, **Edit and resend** and
**Copy as curl**.

**Quick share** (Ctrl Shift S in the window) lists the dev servers running on
this computer. One click shares one for 1 hour.

**Keep this computer awake** asks systemd not to treat the computer as idle,
which hypridle and KDE go by. Closing the lid and **Suspend** still work.

## From the command line

```
tunnels share-check Cloud                       # one login: what the server allows
tunnels share Cloud 3000 --url share.example.net --for 8h
tunnels share Cloud 5173 --direct --for 1h      # plain HTTP, see below
tunnels pause "Share :3000"                     # stop sharing
tunnels remove "Share :3000"
```

`tunnels share` prints the Caddy settings to add, and a QR code when
`qrencode` is installed.

## The Caddy settings

```
share.example.net {
    reverse_proxy 127.0.0.1:8000
}
```

`8000` is the port on the server that the share listens on. It listens on
the server's loopback only, so the only way in from the internet is through
Caddy, over HTTPS.

## Directly, without a web server

**Directly (HTTP)** makes the share listen on all the server's addresses:
`http://server:8000`. It needs `GatewayPorts clientspecified` in the
server's `/etc/ssh/sshd_config` (then reload sshd), the port open in the
server's firewall, and it is plain HTTP that anyone who finds the address
can open. Use it for a quick test only.

## Safety

- Anyone with the address can open the shared port while the share is up.
  Share a dev server, not your computer's admin pages.
- Pick an end time; a share pauses itself when it's reached.
- To require a password, turn on **Ask for a password** (or add
  `--password` to `tunnels share`). See below.
- The share counts toward the same login limit as every tunnel: one login
  when it starts.

## No server? Share through a free relay

Without a server of your own, Tunnels can share through
[localhost.run](https://localhost.run), a free public relay that needs no
account. It gives an HTTPS address such as `https://4f2a9c.lhr.life`, and
the address shows under **Shared links** (and in `tunnels list`) as soon as the
relay gives it.

- On the Mac: **Shared links › Share a port**, then **Through: Free relay**.
- From the command line: `tunnels share --relay 3000 [--for 2h] [--as NAME]`.
  It waits for the address and prints it, with a QR code if `qrencode` is
  installed. Stop with `tunnels remove NAME`.

What to know:

- **Some networks block the relay.** When a DNS filter such as Pi-hole answers
  0.0.0.0 for `localhost.run`, Tunnels says so. Allow the name there, or share
  through your own server.
- **Traffic passes through localhost.run's servers**, which Tunnels doesn't
  run. Share a dev server or a demo, nothing private.
- The address changes often, about every 20 minutes, and each time you share
  again. Tunnels tells you once when the share starts; after that its one
  notification is updated without a sound.
- Tunnels makes a key just for relays (`relay_ed25519` in its folder), so the
  relay never sees a key that opens your own servers.
- The rules are the same as for any server: one key, no password tries, the
  relay's identity is checked (the first time, you trust it as for a new
  server, with `tunnels trust NAME` on the command line), and starting the
  share is one login within the limit of 3 in 10 minutes.

## A password on a share

Any share, through your own server or a free relay, can ask for a password.
Turn on **Ask for a password** when you share (Tunnels suggests one, such as
`k3fp-x2mq-7hpa`, and you can type your own), or add `--password` to
`tunnels share` and it prints one. The share's card shows the password with
a Copy button.

- Visitors' browsers show their own password box first. Any user name works;
  only the password counts.
- Tunnels checks it on this computer, on every request, before anything
  reaches your port, and takes it out of the request, so your app never sees
  it.
- After 20 wrong passwords in a minute, new visitors wait a minute. Someone
  who already gave the right password through your web server or a relay can
  go on, unless they get it wrong.
- A webhook sender can put it in the address:
  `https://any:PASSWORD@4f2a9c.lhr.life/hook`.
- Changing the password applies to the next visitor at once. The share stays
  up, and a relay share keeps its address.
- The password is saved with the share in Tunnels' settings file, in plain
  text: it's made to be handed out, so don't reuse a real password. The file
  can be read only by you. **Export** leaves the password out, and importing
  the list gives the share a new one.

### Limits on visitors

A share takes at most 200 connections at once; the next visitor is asked to try again in a moment (503).
A visitor has to send the start of a request within a time limit, and a
request that gives its length in two different ways is refused (400).

## Requests to a share (webhook inspector)

Every share keeps a list of the requests that reached it and what your app
answered: click **Requests** in the share's details, or **Open inspector** in
the Share a port window (`tunnels requests NAME` on the command line).
**Inspect requests** in the Share a port window turns the list on or off for
that share without restarting it.

- Pick a request to see its headers and body, and the answer from your port.
  JSON is shown indented.
- **Replay** sends it again to your port; **Edit & resend** lets you change
  the method, path, headers or body first. Both go straight to the port on
  this computer, not through the public address, and show in the list with a
  ↻ mark.
- **Copy curl** copies the same request as a `curl` command.
- **Pause** stops recording (requests still go through); **Clear** empties
  the list. Filter by path, method, or status (`500`, `4xx`).
- Requests turned away for a missing or wrong password are listed too, as
  401, and never reached your port.
- The last 200 requests are kept, in memory only, and only the first 256 KB of
  each body. Authorization, cookies, and signature or token headers are
  shown masked.
- Anyone who has the address can send a request, so treat what's in the list
  as text from a stranger. `tunnels requests` writes out control characters
  instead of passing them on to your terminal.

With an AI connected, a request that failed has **Explain this**. What people sent
you is replaced by its kind, such as `text` or `number`, before anything goes to the AI. See
[Explain a request](ai.md#explain-a-request-to-a-shared-link).

## Quick share (⌃⌥S)

Press **⌃⌥S** from any app (or **Shared links › Quick share**). Tunnels
lists the dev servers running on this Mac, such as `:3000 next dev` or
`:8000 python -m http.server`, with the program, the project folder and when
it started; helper apps on high ports are left out unless they look like a
dev server. Every row has its own **Share** button:

- **Through** (at the bottom) picks one of your own shares through a web
  server (the first one, when you have one; Tunnels points that share at the new
  port, keeping its address and server settings), or the free relay.
- The link is copied as soon as it's up, and a QR code shows for your phone.
- It stops after 1 hour.

On the command line, `tunnels servers` lists the same dev servers.

**Keep the Mac awake while sharing** (Settings › Advanced, on by default)
stops the Mac from going to sleep by itself while a share is up. The screen
can still turn off.
