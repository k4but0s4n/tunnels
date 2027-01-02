# Check Point SASE

On the Mac, **SASE** in the sidebar shows one or more Check Point SASE tenants (Harmony SASE, formerly
Perimeter 81): which gateways and tunnels are up, which applications there are, and who may use what.
It only reads, until you [allow changes](#change-a-tenant) for a tenant.

![SASE, Networks: a network with its regions, gateways and tunnels, and the details of one tunnel](images/sase-networks.png)

- [What you need](#what-you-need)
- [Add a tenant](#add-a-tenant)
- [What each part shows](#what-each-part-shows)
- [Your own connection to a tenant](#your-own-connection-to-a-tenant)
- [Change a tenant](#change-a-tenant)
- [What is kept, and where](#what-is-kept-and-where)
- [If something goes wrong](#if-something-goes-wrong)

**How it differs from Connect › Networks.** SASE is for looking after a tenant. To *use* one of its
networks from your Mac, add it under [Connect › Networks](networks.md) with the profile of an OpenVPN
tunnel. The two work on their own, and Tunnels shows when they belong together.

## What you need

- A tenant, and an account there that may make API keys.
- An **API key**. In the SASE portal, open **Settings › API Support** (**API Keys** in newer portals)
  and make one. Give it read access to **Applications, Networks, Firewall, Members, Groups, Roles,
  Internet Access and Objects**. Leave out what you don't want to see here. It needs no more, unless you
  want to [change the tenant](#change-a-tenant) from Tunnels.
- **Check Point's MCP server**, a small program that Check Point publishes. It runs on your Mac and
  needs [Node.js](https://nodejs.org) 20 or later, or it runs somewhere else.

Tunnels reads networks and applications through that MCP server, and the rest, such as the state of
tunnels, policies, members and groups, from Check Point's API with the same key.

## Add a tenant

1. Open **SASE** and choose **Add a tenant…**.
2. Say how the MCP server runs:

   | Choice | When |
   | --- | --- |
   | **Package file** | You have Check Point's package for Claude Desktop, a file that ends in `.mcpb`. Get it from Check Point itself: Tunnels shows the maker that the package names, and can't verify it |
   | **Command** | You have Node.js: `npx -y @chkp/harmony-sase-mcp@1.3.15` fetches and starts that version, the one Tunnels was tried with. Without `@` and a version it gets the newest one each time |
   | **Web address** | It runs elsewhere. It gets your API key, so use only one you trust |

3. Paste the API key. It is kept in your Keychain, and only Check Point and the MCP server you chose get it.
   If you later change where the tenant is or which server reads it, you type the key again.
4. Choose where Check Point keeps the tenant: **United States**, **Europe**, **Australia**, **India**, or
   **Other addresses** to type them. Type the workspace's name: for
   `example.perimeter81.com` it is `example`.
5. **Check** signs in and says what the key may read. **Add** keeps the tenant.

You can add several tenants. Each has its own key and its own settings.

### Several tenants

When you add a second tenant, Tunnels asks two questions once its key works:

1. **Does it belong to the same organization as your other tenants?** A customer or a partner doesn't.
2. **How do you want to manage them?** **Together** compares their networks, says when two use the same
   addresses, and lets a [template](#templates) write rules into several of them. **Each on its own** only shares the list. Each tenant keeps its own rules, members and key
   either way, and nothing changes at Check Point.

With two or more tenants, the top of the page has a list to choose one, or **All tenants**. Each has two
letters in a colour: square when it is managed together with others, round when it is on its own. To change
how a tenant is managed, choose **Change…** beside **Managed** under **Settings**.

## What each part shows

### Networks

The networks are on the left, by tenant if you have several. The chosen one is on the right: its firewall, the
groups that may use it, and its regions with their gateways and tunnels. Regions without a tunnel are folded.
The page opens on a network that has a problem, if there is one.

- **Find** takes a name, a city, or an IP address. For an address, Tunnels says which network it belongs to, or
  which tunnel it is behind.
- **Problems** shows only the networks with a failed gateway or a tunnel that is down.
- **Overlap** says that another network uses the same addresses, in a tenant that you manage together with this
  one. Both work, but they can't be linked. **Not reported** is a gateway or a tunnel that Check Point says
  nothing about.
- Click a tunnel for its details: the networks on both sides, how it signs in, its encryption, and when it was
  last changed. **Copy for the router** copies them as text, without the shared key.
- A failed gateway shows the time when Tunnels first saw it fail. The sidebar says so too.

**Address plan** shows the private ranges in blocks of 65,536 addresses (/16), for all your tenants: what is
in each, and what is free. A range counts as used when it is behind a tunnel too. Press a free one to make a
network there.

### ZTNA

The applications that Check Point publishes: the address inside, the network, the user groups, the
policy, and whether it is on. **Open** opens one in your browser, where Check Point asks you to sign in,
and **Copy** copies that address. Applications belong to a network, not to a region.

![SASE, ZTNA: the applications, with the network and the groups of each](images/sase-ztna.png)

### Policies

The firewall rules of each network, and the **Internet Access**, **HTTPS inspection** and **File access**
rules, with the names of the members, groups and addresses in them.

![SASE, Policies: the firewall rules of a network](images/sase-policies.png)

#### Templates

With two or more tenants that you manage [together](#several-tenants), **Templates** stands at the top of
**Policies**. Check Point can't share a rule between tenants, so Tunnels keeps the template and writes its rules
into each tenant that has it.

1. Choose **New template…**, and give it a name.
2. Add **Internet Access** or **Firewall** rules. A firewall rule goes into every network of a tenant.
3. Choose the tenants, and then **Save and look at the changes**.
4. Tunnels lists what it adds, changes and removes in each tenant. Untick a tenant to leave it out for now, and
   press **Send**. Nothing is sent before that, and only to tenants set to **Read and change**.

- **Names.** A rule goes by the names of groups, addresses, services and categories. If a tenant has none with that
  name, you choose what stands for it there. Until then, nothing is sent to that tenant.
- **Order.** New rules go above the rules that a tenant has. Its own rules stay under them, and the upper
  rule wins: an Allow in a template can let through what a tenant blocks.
- **Later.** Each tenant says **Up to date**, or how many rules are missing or different, for example after
  somebody changed one in the portal. **Look at the changes…** brings them back. A rule that was renamed in the
  portal counts as missing.
- **Rules of the tenant.** If it has a different rule with the same name, Tunnels asks before it writes over it.
- **Taking away.** Take a rule or a tenant out of the template, and send it: the rules it wrote are removed there.
  If you delete the template, they stay as the tenant's own.

Each list that was sent is under **Settings** of its tenant, where you can put it back.

### Users

The groups with their networks and applications, and the members of each once you open it. **All members** shows
everybody in one list. Find a member by a part of their name or email, or filter by group, network or role:
**In no group of their own** shows who is only in the group that everyone is in.

![SASE, Users: the members with their role and groups, and the groups](images/sase-users.png)

### Objects

The addresses, services and lists of web addresses that rules name, and how many rules use each.

### Search, filters and folding

**ZTNA**, **Policies**, **Users** and **Objects** have a search and filters at the top, which look in every tenant
that shows. Click a section's name to fold it. It stays that way, also after you open Tunnels again. The button on
the right folds or opens all sections of the page.

### Settings

Whether your Mac may change the tenant, whether deleting asks for Touch ID, and what you changed from
here.

**How often it reads.** Once a minute while the page shows, and every five minutes otherwise. Policies,
members and groups are read every 15 minutes. **Check now** is under the tenant's three dots, with
**Open the portal**, **Edit…**, **New API key…** and **Remove…**. If a tenant can't be read, the page says
why and keeps what it said last.

## Your own connection to a tenant

When a network you added under [Connect › Networks](networks.md) connects to a gateway of the tenant,
SASE shows **Your network** at that tunnel, with its switch. Tunnels finds it by itself: the network's
server has to be the gateway's address, and the gateway has to have only one OpenVPN tunnel.

How much you send and receive is under **Connect › Networks**, because it is your own connection. Check
Point's API says nothing about the traffic of a tenant.

## Change a tenant

Tunnels changes nothing in a tenant until you say so. Open **Settings** on the SASE page and choose
**Read and change** for that tenant. It applies to this Mac only. The API key needs that access in the
SASE portal too: a change that the key may not make is refused by Check Point, and Tunnels says which.

![SASE, Settings: whether this Mac may change the tenant, and the recent changes](images/sase-settings.png)

| In | You can |
| --- | --- |
| **Networks** | Add a network, change its name and tags, delete it. Add or remove a region, and a gateway of a standard network; change the scale units of an enhanced one. Add, change and delete tunnels: IPsec, IPsec to two gateways, WireGuard and OpenVPN. Set split tunneling, and for an enhanced network its private DNS and routes. |
| **ZTNA** | Add an HTTPS, HTTP or remote desktop application. |
| **Policies** | Add, change, move, turn off and delete firewall, Internet Access, HTTPS inspection and file access rules. Drag a rule to move it. Turn a network's firewall or internet protection on and off. Change the inspected ports, what happens to bad certificates, and the blocked page. |
| **Users** | Invite and remove members. Add and delete groups and choose their members. Add, change and delete your own roles. |
| **Objects** | Add, change and delete addresses, services and lists of web addresses. |
| **Settings** | Change what Check Point's app shows your members for support. |

The rest stays in the portal: which groups may use a network or an application, a member's details, SSH
and VNC applications, and changing or deleting an application.

### Rules are saved together

A change to a rule is kept on the page first, and the card says how many are not saved. **Review and
save…** lists them.

![The review: what is added, changed and removed, before the rules are saved](images/sase-change.png)

Tunnels then reads the rules again. If nobody changed them meanwhile, it sends the list. Otherwise it
shows what the other person did and sends nothing until you choose. **Discard** drops your changes. They
are also dropped when you quit Tunnels.

### Everything else is sent at once

For a network, a region, a gateway or a tunnel, Check Point takes a few minutes. The page says that it is
working on it, and shows the result when it is done.

**A tunnel's shared key** is typed, or made with **Make one**. Tunnels sends it to Check Point once and
doesn't keep it, so copy it to your router while the form is open. The user name and key of a new OpenVPN
tunnel are in the portal.

### Deleting asks first

It says what goes with it, and for a network or a region you type its name. Your Mac then asks for
Touch ID or your password; you can turn that off under **Settings**. What is deleted can't be brought back
from Tunnels.

### Recent changes

Under **Settings**, they list what was changed from this Mac in the last 30 days. **Put back…** returns a
list of rules, a group's members, a name, split tunneling, private DNS, a route, an address, the inspection
settings, the blocked page, internet protection or the support options to what they were before that
change. For a list of rules it first shows what was changed since, and what putting it back does. Everything
else is written over as it is.

## What is kept, and where

| What | Where |
| --- | --- |
| The API key | Your Keychain, for this Mac only |
| The tenants, and the networks, gateways, tunnels, applications and group names they said last | `sase.json`, which only you can read |
| What you changed in the last 30 days | `sase-changes.json`, which only you can read |
| Templates, with the names in their rules | `sase-templates.json`, which only you can read |
| Members, groups and policies | In memory only |
| Tokens, tunnel keys and passwords in Check Point's answers | Nowhere: dropped as they are read |

Nothing goes anywhere but to Check Point, and to the web address of an MCP server if you chose one.
**Remove…** deletes the tenant's key, its data and its list of changes from your Mac, and changes nothing at
Check Point. More in [Privacy and security](privacy-and-security.md).

## If something goes wrong

If the key may not read a part, that part says which access is missing, and the rest still shows. The
messages are explained in [Troubleshooting](troubleshooting.md#check-point-sase).
