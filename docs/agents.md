# AI agents (MCP)

`tunnels mcp` is a [Model Context Protocol](https://modelcontextprotocol.io)
server, so an AI coding agent such as Claude Code or Cursor can see your
tunnels and ask to start one when it needs the staging database.

```sh
claude mcp add tunnels -- tunnels mcp
```

For Cursor or VS Code, add a server with the command `tunnels` and the argument
`mcp` in their MCP settings.

On the Mac, **Settings › AI agents** has the command with a **Copy** button,
and **Show an example** shows what you'll see when an agent asks, such as
Claude Code asking to start "Staging DB".

## What an agent can do

| Tool | Asks you? |
|---|---|
| `list_tunnels`: names, states, routes and addresses | No |
| `stop_tunnel`: pause one | No |
| `start_tunnel`: resume one | **Yes**, unless you chose *Always allow in this project* |
| `share_port`: a public HTTPS address for a local port, for 1 hour, through the free relay | **Yes, every time** |
| `list_requests`: the webhook inspector's list for a share | No |

On the Mac, a window asks: **Allow once**, **Always allow in this project**
(start only), or **Deny**. On Linux, `tunnels agents` lists the questions and
`tunnels agents allow|always|deny ID` answers. A question nobody answers in 2
minutes is dropped, and nothing starts.

`tunnels agents forget` takes back every *always allow*.

## What an agent can't do

- See or choose a key, a password, or a server's address beyond the tunnel's
  name and route.
- Add, edit or remove tunnels.
- Get around the login limit or host-key checks: an allowed start is the same
  as you pressing Resume.
