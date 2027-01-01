# Networks behind a firewall

Reach the servers and services on a private network, such as the one at your office or at home,
through the **OpenVPN server** of its firewall. OpenVPN is built into Tunnels, so you need no
other VPN app, and nothing has to be installed on the servers that you want to reach.

![Networks: one that is connected, with three services and its whole network as a split tunnel, and one that is off](images/networks.png)

There are two ways to use such a network, and you can switch between them at any time:

| | What you reach | What changes on your computer |
| --- | --- | --- |
| **Services** | Only what you add, each on a port of `127.0.0.1` | Nothing. No administrator, no routes, no DNS |
| **Whole network** (Mac) | Every address there that the server allows, from every app | A network device, its routes, and the DNS if you choose one. An administrator allows it once |

- [What you need](#what-you-need)
- [Set up the server: OPNsense as an example](#set-up-the-server-opnsense-as-an-example)
- [Add the network](#add-the-network)
- [Add services](#add-services)
- [Connect](#connect)
- [The whole network](#the-whole-network)
  - [Split tunnel or full tunnel](#split-tunnel-or-full-tunnel)
  - [DNS](#dns)
- [Change a network](#change-a-network)
- [Your traffic](#your-traffic)
- [In the menu bar and in widgets](#in-the-menu-bar-and-in-widgets)
- [In a terminal, and on Linux](#in-a-terminal-and-on-linux)
- [What keeps it safe](#what-keeps-it-safe)
- [What doesn't work](#what-doesnt-work)

If something goes wrong, see [Troubleshooting](troubleshooting.md#networks).

## What you need

- An OpenVPN server that can be reached from outside. Many firewalls have one, such as OPNsense
  and pfSense, and so do many routers. It can also be a server of its own.
- From whoever runs it: a **profile** (an `.ovpn` file), or the server's address and how you
  sign in.
- Tunnels 5.3 or later. The Mac app has all of this page. On Linux, `tunnels vpn` opens
  services.

If you use Check Point SASE, its OpenVPN tunnels work the same way. Tunnels can also show the
tenant itself: see [Check Point SASE](sase.md).

## Set up the server: OPNsense as an example

Skip this if you have a profile already. These are the parts that matter for Tunnels.
[OPNsense's own guide](https://docs.opnsense.org/manual/how-tos/sslvpn_instance_roadwarrior.html)
has each step with pictures, and other firewalls have the same parts under other names.

1. **Certificates**, under **System › Trust**: a certificate authority (CA), a certificate for
   the server, and one for each person. The common name of a person's certificate is their user
   name.
2. **A static key**, under **VPN › OpenVPN › Instances › Static Keys**. With it, the server
   doesn't even answer somebody who hasn't got the key.
3. **The server**, under **VPN › OpenVPN › Instances**:

   | Field | For example |
   | --- | --- |
   | Role | Server |
   | Protocol, port | UDP, 1194 |
   | Server (IPv4) | `10.88.0.0/24`: a network that is used nowhere else, for the VPN itself |
   | Certificate, TLS static key | Those from steps 1 and 2 |
   | Authentication | The local database. Choose one with one-time codes if you use them |
   | Strict User/CN Matching | On |
   | Local Network | `10.40.20.0/24`: the networks that people may reach. Tunnels takes them over |
   | DNS Servers | Your DNS server there, such as `10.40.1.2`, if names should work too |

4. **Two firewall rules**, under **Firewall › Rules**:
   - On **WAN**: let UDP port 1194 in to the firewall.
   - On **OpenVPN**: let the VPN's own network (`10.88.0.0/24`) reach `10.40.20.0/24`, and the
     DNS server. Choose **TCP/UDP** as the protocol, not TCP alone: DNS uses UDP. This rule
     decides what people can reach, so make it as narrow as you like.
5. **The profile**, under **VPN › OpenVPN › Client Export**: type the address that people reach
   from outside, choose **File Only**, and download the one for your certificate. Keep the file
   to yourself, because your private key is in it.

If your address at home changes, give it a dynamic DNS name and use that.

## Add the network

Open **Connect › Networks** and choose **Add a network…**. There are two ways:

- **Use a profile file** (`.ovpn`), which says everything. You can still change it afterwards.
- **Type the server**: its address and port, UDP or TCP, and whether you sign in with a
  password, a certificate (a `.p12` file, or the certificate and its key) or both.
  - Add the server's **CA certificate** if you have it. Without it, Tunnels shows the
    fingerprint of the server's certificate, and you compare it with the one on your server
    before anything is sent.
  - If the server uses a **TLS key** (also called a static key), choose that file too. Without
    it the server stays silent.

The network is then a card on the page, and is off until you turn it on.

## Add services

Choose **Add a service…** in the network's card, and type a name and the service's address there.

| You type | You get |
| --- | --- |
| `http://192.168.1.20:3000` or `https://…` | A web page, with an **Open** button |
| `http://192.168.1.20:8080/admin/` | The same, for a page that isn't the first one |
| `192.168.1.20:5432` | A port for any other program, such as a database |
| `192.168.1.20:3000` | Without `http://`, Tunnels goes by the port: 3000 is a web page, 22 isn't |

The service is then on `127.0.0.1`, on the port that its row shows: a browser opens
`http://127.0.0.1:3001`, and SSH is `ssh -p 2222 you@127.0.0.1`. **Copy** copies that address.

- **Only the services you added are open**, and only to programs on your computer. Your other
  traffic and your DNS stay as they are.
- **A service with a certificate** (https) has it for its own name, not for `127.0.0.1`. A
  browser warns about that, and a program has to be told the name:
  `curl --resolve elastic.home:9200:127.0.0.1 https://elastic.home:9200`.

## Connect

Turn on the network's switch, and sign in if it asks for it.

- **The password** is kept in your Keychain if you leave that ticked when you sign in. Tunnels
  then connects without asking. **Forget the password**, under the network's three dots, deletes it.
- **After a sign-in that the server refuses**, Tunnels forgets the password, waits for you and
  doesn't try again, so that you are not locked out.
- **One-time codes.** Some servers want the code and the password typed together: don't keep the
  password then. When the connection is lost for longer, you sign in again with a new code.
- **When the connection drops**, Tunnels brings it back by itself, also after sleep or a change
  of network.
- **The key exchange** is shown beside the server's address. It is post-quantum
  (`X25519MLKEM768`) when the server can do it too, and says so when it isn't.
- **Connect again**, under the three dots, makes a new connection. Use it after a change on the
  server, such as another DNS: a server sends its networks and its DNS only when you connect.

## The whole network

On the Mac, **Whole network**, in the network's card, lets every app reach every address there
that the server allows, as a VPN app does: `ssh you@10.40.1.20`, or a browser on
`http://10.40.20.42:3000`. Connect the network, then turn it on.

It turns off when you disconnect. To have it on each time, tick **Turn on Whole network when …
connects** under **Routing**. When only the connection drops, it comes back with it.

**An administrator allows it once.** Only an administrator may change a Mac's network, so macOS
asks for one the first time, and again when a new version of Tunnels needs it. Tunnels then
installs a small program that does only that. **Stop allowing whole networks…**, at the bottom of
the page, removes it. Do that before you delete Tunnels.

**When you are on that network yourself**, such as at home, it is left out and your Mac reaches it
directly. Tunnels notices within a few seconds, and asks once whether you are there, because a café
can have the same addresses. Until you say yes, those addresses are blocked. It remembers the answer
by the network's router. Away from your own network, such as in that café, a service you added still
works.

### Split tunnel or full tunnel

**Edit…** under the network's three dots, or the **Split tunnel** or **Full tunnel** button in the
card, opens the settings.

![Routing: a split tunnel with the two networks that the server sends](images/networks-routing.png)

- **Split tunnel**: only some networks go through the tunnel. All other traffic goes straight to
  the internet. The list shows the networks that the server sends and those that you add, such as
  `10.40.20.0/24`. Take out what you don't want. After you take out one of the server's, what it
  sends later isn't followed, until you choose **Use the server's networks again**.
- **Full tunnel**: all traffic of your Mac goes through the network, including the internet. The
  server has to pass it on, which many don't without a [rule for that](troubleshooting.md#networks).
  IPv6 pauses meanwhile, so that nothing goes around the tunnel. Printers and other devices near you
  stay within reach unless you untick that. Only one network at a time can have all traffic.

From the server, only private networks are taken: `10.x`, `172.16` to `172.31`, `192.168` and
`100.64` to `100.127`. Those you add yourself may be public too.

### Nothing leaves outside the tunnel

A Wi-Fi can tell your Mac to send some addresses another way, and the tunnel can drop. So Tunnels also
blocks what belongs in the tunnel and tries to leave outside it. This is on unless you untick **Block
what tries to leave outside the tunnel** under **Routing**.

- **With a full tunnel, your internet waits** when the connection drops, until it is back. Devices
  near you stay within reach. To sign in to a hotel or café Wi-Fi first, choose **Pause for 5
  minutes…** in the card. Everything can go around the tunnel meanwhile, and protection comes back by
  itself, or as soon as the network connects.
- **With a split tunnel**, only the networks in its list are blocked outside it. Your other traffic
  isn't touched.
- **"This Wi-Fi tried to take traffic out of the tunnel"** means that it sent your Mac its own
  directions, and that they were blocked. **What happened…** shows for which addresses. Some company
  networks do this for good reasons. In a café there is rarely one.

It begins once Whole network is on, not before the first connection. It ends when you turn off the
network or Whole network, or quit Tunnels. If Tunnels crashes, the block goes away too, so that your
Mac is never left without internet.

A few things change with it. A website on the same public address as your VPN server can't be opened
during a full tunnel. Neither can a private network that is only reached through the router of the
Wi-Fi you are on, unless it is behind the tunnel too.

### DNS

Under **Edit… › DNS** you choose who is asked for names while **Whole network** is on.

![DNS: a server of your own, only for names ending in office.example](images/networks-dns.png)

| Choice | What it does |
| --- | --- |
| **This Mac's DNS** | Nothing changes. With a full tunnel, a DNS server on the network you are on, such as the Wi-Fi's router, is still asked outside the tunnel |
| **Remote server** | The DNS that the OpenVPN server sends, asked through the tunnel |
| **Your own** | One to four DNS servers that you type, asked through the tunnel |

Type something in **Only for names ending in**, such as `office.example`, to ask that DNS only for those
names. All others stay with your Mac's own. Your Mac's DNS comes back when Whole network is off.

A DNS server that doesn't answer through the tunnel isn't used, because your Mac could then look up
nothing at all. The card names it, and Tunnels keeps asking it and uses it once it answers.

![The card names a DNS server that doesn't answer and is left out](images/networks-dns-waiting.png)

The usual reasons are on the other side:

- **The firewall lets only TCP through.** On OPNsense, look at **Protocol** under
  **Firewall › Rules › OpenVPN**: DNS needs UDP port 53.
- **The DNS server answers only its own network.** A Pi-hole does that until you choose
  **Permit all origins** in its DNS settings. Only do that if the internet can't reach it.
- **The server sends no DNS.** Set one in its OpenVPN settings and choose **Connect again**. On
  OPNsense that is **DNS Servers**, in the instance.

A DNS server on the network that your Mac is on right now, such as at the office itself, isn't used
through the tunnel: your Mac keeps its own DNS there, and the card says so.

To see which DNS your Mac uses, run `scutil --dns | grep 'nameserver\['` in Terminal. `dig @SERVER`
asks one server directly, whatever your Mac uses.

## Change a network

**Edit…**, under the three dots of a network or a service, changes its name and address. For a
network you can also change how you sign in, its certificate, the server's CA and the TLS key, take
a new profile file, and compare a renewed server certificate. Its services stay.

- What you change under **Routing** and **DNS** applies when you save.
- What you change under **Server** needs a new connection. The button then says **Save and
  reconnect**.
- What you change on the server itself arrives with **Connect again**.

## Your traffic

On the Mac, the network's card says how much your Mac received and sent through it since it
connected, and how fast it goes now. **Graph** shows the last 5 minutes, the last hour, or all of it.

![The graph of a connected network, with what came and went over the last minutes](images/networks-graph.png)

It counts only your own connection. With **Whole network** off, that is what you open with **Open**
or at `127.0.0.1`: a service that you open by its own address, which can work when you are at home,
doesn't go through the tunnel. It is forgotten when Tunnels quits, except that the widgets' file
keeps the last hour while the network is connected.

## In the menu bar and in widgets

The menu under the menu bar icon shows your networks with a switch for each. Click one for its
**Whole network** switch. The icon counts them: green when a network or a tunnel is up, red when one
needs you. The [**Connect** widget](user-guide.md#shortcuts-and-widgets) shows them on your desktop,
with the last hour of traffic.

## In a terminal, and on Linux

`tunnels vpn` does the same from a terminal. On Linux it needs no root, and the whole network is for
the Mac only.

```bash
tunnels vpn add Office office.ovpn
tunnels vpn service Office Grafana=http://10.40.20.42:3000
tunnels vpn connect Office
tunnels vpn                         # your networks and their services
```

On a Mac, for the whole network:

```bash
tunnels vpn route Office --split --dns server --dns-for office.example
tunnels vpn whole Office on
tunnels vpn pause Office            # your internet waits, and you have to sign in to a Wi-Fi
tunnels vpn here Office no          # this Wi-Fi only has the same addresses
```

`--dns usual` is **This Mac's DNS**, `--dns server` is **Remote server**, and an address is **Your
own**. `tunnels vpn help` lists everything, and [Command line](command-line.md#networks) explains it.

## What keeps it safe

- **The server decides what you can reach.** Its firewall rules for OpenVPN users count, also with a
  full tunnel.
- **Nothing there can open a connection to your computer.** Only answers come in.
- **The profile, with its private key, is in your Keychain**, and on Linux in a file that only you can
  read. You can delete the `.ovpn` file afterwards.
- **A profile that asks to run a program, or that needs other files, is refused.**
- **The server can send the DNS**, if you choose **Remote server**, and that can also be a public one.
  The card names the servers that are asked. Choose **Your own** to decide it yourself.
- **What belongs in the tunnel doesn't leave outside it**, also when a Wi-Fi tries to lead it
  elsewhere or the connection drops. [How that works](#nothing-leaves-outside-the-tunnel).
- **The network you are on still sees a little**: that you use a VPN, its address and how much you
  send. With **This Mac's DNS** it can also see the names you look up, so choose **Remote server** or
  **Your own** with a full tunnel. Devices near you are reached outside the tunnel.
- **Everything runs as you**, except the small program for **Whole network**, which makes the network
  device, its routes and the block, and does nothing else.

[Privacy and security](privacy-and-security.md#what-tunnels-runs) has the details.

## What doesn't work

- IPv6 services and networks.
- Compression. For an older server with the `comp-lzo` setting, which connects while nothing answers,
  tick **Older server that uses comp-lzo** under **Edit… › Server**.
- A private key with a passphrase inside a profile: export the profile without one.
- `tap` connections (a bridge). `tun`, which is the usual kind, works.
