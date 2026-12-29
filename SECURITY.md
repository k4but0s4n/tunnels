# Security policy

## Supported versions

Only the latest release gets security fixes. Update from the
[Releases page](https://github.com/k4but0s4n/tunnels/releases).

## Reporting a problem

Please do not open a public issue for a security problem. Use GitHub's
private reporting instead: go to the repository's **Security** tab, then
choose **Report a vulnerability**.

Please include:

- the version, and your macOS version;
- what an attacker could do, and what they would need first;
- steps to reproduce it.

You will get an answer within 7 days. Once a fix is released, the advisory
is published and credits you, unless you would rather not be named.

## What counts

For example:

- Tunnels offering a key other than the chosen one, trying a password, or
  going over the login limit. A terminal host saved with a password uses it, and
  so does monitoring one, only after you allowed it for that server.
- A saved password going to a server that isn't the one it was saved for.
- A way to make Tunnels accept a changed or unknown host key.
- Another local user being able to control Tunnels, or read its list.
- Tunnels storing or logging a passphrase, password or private key.
- A file or a name from a server running a program on your computer, or being
  written outside its folder.
- An AI agent answering Tunnels' question for you through Tunnels' own tools.
- A way past a share's password.
- Command or option injection through a tunnel's fields, `~/.ssh/config`, or
  an imported list.

Problems in `/usr/bin/ssh` itself should be reported to Apple.

See [docs/privacy-and-security.md](docs/privacy-and-security.md) for how
Tunnels is designed.
