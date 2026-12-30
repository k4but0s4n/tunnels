# How Tunnels keeps you from being banned

Many servers run fail2ban or a similar tool: after a few failed logins from
one address, often 5, every connection from that address is blocked for a
while. A tunnel app that reconnects in a loop, or offers every key in your
agent, can trip that in seconds. Tunnels is built so that it cannot.

These rules are fixed. There is no setting to loosen them.

## The ssh command

Every tunnel runs Apple's `/usr/bin/ssh` as a child process. A local forward
looks like this (**Copy the command** in a tunnel's **⋯** menu gives the real
one):

```
/usr/bin/ssh -N -F none \
  -o IdentitiesOnly=yes -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ConnectTimeout=15 \
  -o StrictHostKeyChecking=yes -o PreferredAuthentications=publickey \
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
  -o ConnectionAttempts=1 -o LogLevel=VERBOSE \
  -o UseKeychain=yes -o AddKeysToAgent=yes \
  -i ~/.ssh/the_one_key -p 22 -l user -L 9443:localhost:9443 -- server
```

| Option | Why |
| --- | --- |
| `-F none` | No ssh config file is read, so no `IdentityFile` line elsewhere can add a second key. |
| `IdentitiesOnly=yes` and one `-i` | Only the chosen key is offered, even when the agent holds other keys. |
| `PreferredAuthentications=publickey`, `PasswordAuthentication=no`, `KbdInteractiveAuthentication=no` | No password or keyboard-interactive tries, which would count as failures. |
| `BatchMode=yes` | ssh never stops to ask a question. |
| `StrictHostKeyChecking=yes` | An unknown or changed server identity stops the connection. |
| `ConnectionAttempts=1` | One try per start. Tunnels decides when to try again, not ssh. |
| `ExitOnForwardFailure=yes` | If a forward cannot listen, ssh exits, so the tunnel is never half up. |
| `ServerAliveInterval=30`, `ServerAliveCountMax=3` | A dead connection is noticed within about 90 seconds. |
| `--` before the host | A host name can never be read as an option. |

A jump host is passed as a `ProxyCommand` that runs a second `/usr/bin/ssh`
with the same rules and its own single key.

### One login, reused

A running tunnel also adds `-o ControlMaster=yes -o ControlPath=… -o
ControlPersist=no`: its connection can carry other sessions to the same
server. **What's on this server?** and **Check the server** (for sharing) go
over it while the tunnel is connected, so they cost no login and are not
counted. They run with `-o ControlMaster=no -o ProxyCommand=false -n`: if the
tunnel's connection has just closed, ssh stops before reaching the server
instead of logging in on its own, and Tunnels then makes an ordinary,
counted login. The socket is in a folder only you can open (`$XDG_RUNTIME_DIR`
on Linux, your private temporary folder on a Mac) and goes away with the
tunnel. **Test connection** always logs in fresh, since testing the login is
its job. Relay shares don't share their connection.

### Terminal sessions

A terminal session (on the Mac) follows the same rules. It goes over a running
tunnel's connection when there is one that logs in the same way: the same user,
server and port, the same key, agent or password, and the same jump hosts and
proxy. A host that differs in any of these makes its own login, which counts
toward the limit. Without a connection to use, the first session on a
server logs in, once, and the others go over its connection. That holds when
several open or reconnect together, after sleep for example: one logs in and
the others wait for it. If that login fails, they don't try too. Closing the
session that logged in doesn't cut off the others: its connection ends with
the last of them.

A server that you **monitor** (on the Mac) follows them too, with a connection that
only reads. None is made while a tunnel or session has one, and a session you open goes
over it. After a start or a sleep they log in two seconds apart, and they leave one login
of the limit for you. It logs in with a key, or, on your own network and only after you
allowed it for that server, with its saved password. That gets **one** try: when the
server refuses it, or hangs up after it was sent, Tunnels stops until you press **Try
again** or save another password, also after a restart. A server that doesn't answer isn't a refusal.

A terminal host you saved with **Password** is the other exception to "keys
only". It gets one try per login, which counts toward the limit. Tunnels
themselves never use a password.

## At most 3 logins per server in any 10 minutes

- The limit counts across **all** tunnels to the same server. A server is
  its host name plus its port. A jump host counts as its own server.
- Every start of `ssh` counts **before** it runs, and so does **Test
  connection**. A port list or server check over a running tunnel's
  connection is not a login and is not counted. Asking a new server for its
  key, so that you can check its identity, counts too.
- An attempt is given back only when ssh never reached the server's login:
  the name was not found, the connection timed out, or it was refused or had
  no route. The server never saw a login, so its fail2ban has nothing to
  count.
- When the limit is reached, the tunnel shows "Waiting 6 min (login limit)",
  and its log says which server and why.

3 in 10 minutes keeps well under the usual fail2ban `maxretry` of 5.

### 10 for servers on your own network

A server on your own network gets **10 logins in 10 minutes** instead. Tunnels
decides this from the address you typed alone, without looking it up:

- private and loopback IPv4 addresses (`10.x`, `172.16.x` to `172.31.x`,
  `192.168.x`, `127.x`), link-local `169.254.x`, and `100.64.x` to
  `100.127.x` (Tailscale and carrier-grade NAT)
- IPv6 `::1`, `fc00::/7` and `fe80::/10`
- a name with no dot (`nas`), and names ending in `.local`, `.lan`,
  `.internal`, `.intranet`, `.corp`, `.home`, `.lab`, `.localdomain` or
  `.home.arpa`

A route through a jump host waits for the stricter of the two limits. Two
refused logins still stop a tunnel, whatever the address.

## 2 refused logins stop the tunnel

If the server refuses the key twice within 10 minutes, the tunnel stops for
good:

> The server refused the key. Check the key and user, then press Reconnect.

After the first refusal, the status line says one more try will follow, and
then the tunnel will stop. Pressing **Reconnect now** is still subject to the
3-in-10-minutes limit.

Refused logins are counted apart from network drops. A Wi-Fi that drops
twenty times never stops a tunnel.

## Locked keys cost nothing

A key with a passphrase that is not unlocked in the agent or the Keychain is
caught **before** ssh starts. It costs no login attempt. See
[Keys](user-guide.md#keys).

## Host keys

Host-key checking is never turned off.

- **Unknown server:** the tunnel stops. **Check its identity…** shows the
  server's fingerprint so that you can compare it, and adds the key to
  `~/.ssh/known_hosts` only when you confirm it matches. Tunnels only ever
  adds a key for a server that has none. **Test connection** sends no login
  at all to a server whose identity is not known yet.
- **Changed key:** the tunnel stops with a warning. A changed key can mean
  the server was reinstalled, or that someone is intercepting the
  connection. Tunnels never accepts a changed key for you. The message gives
  the `ssh-keygen -R` command to use once you have checked with whoever runs
  the server.

## Reconnecting

A dropped tunnel waits before each new try. The waits are 5 s, 15 s, 30 s,
1 min, 2 min, then every 3 minutes. Each try still has to fit the login
limit.

While the Mac sleeps or has no network, nothing is tried at all. When the
network comes back, or the Mac wakes, Tunnels reconnects at once (it uses
`NWPathMonitor` and the wake notification). A connection that survived a short
break is kept, so it takes no new login.

If the server closes the connection before the login, it may be limiting
connections from your address. Tunnels then retries slowly.
