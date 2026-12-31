# AI in Tunnels

Tunnels can ask an AI that you already use why a tunnel doesn't work, let it
fill in a new tunnel or a shared link that you describe in a sentence, get a
command from it in a terminal session, and see why a request to a shared link
failed. It is off until you connect one, in **Settings › AI**, and Tunnels does everything
else without it.

![A tunnel that is up while nothing answers behind it, and the answer on the right: why, the log line that shows it, and what to try](images/ai-explain.png)

| You want to | Where | Read |
| --- | --- | --- |
| Know why a tunnel fails | **Explain this**, in its details or in the menu | [Explain a problem](#explain-a-problem) |
| Add a tunnel without the form | **New tunnel › Describe it** | [Describe a tunnel](#describe-a-tunnel) |
| Get a command, or understand some output | **Ask** above a session, or right-click lines you selected | [In a terminal session](#in-a-terminal-session) |
| Know why a computer can't connect or pair | **Explain this** under **Connect** | [Explain a computer](#explain-a-computer-under-connect) |
| Share a port from a sentence | **Share a port › Describe it** | [Describe a shared link](#describe-a-shared-link) |
| Know why a request to your app failed | **Shared links › Requests › Explain this** | [Explain a request](#explain-a-request-to-a-shared-link) |

There is no AI service of Tunnels' own. Your question goes straight from your
computer to the AI you choose.

Looking for the other way round, an agent that uses Tunnels? See
[AI agents](agents.md).

## Connect an AI

| | What you need | What it costs |
| --- | --- | --- |
| **ChatGPT** | A ChatGPT Plus or Pro plan. **Continue with ChatGPT** opens OpenAI's page in your browser, and you sign in there. | Nothing extra: it counts toward your plan's limits. **Manage usage** shows them. |
| **Grok** | SuperGrok or X Premium, and xAI's Grok Build app on this computer, signed in. | Nothing extra: it counts toward your plan's limits. |
| **On this Mac** or **On this computer** | On a Mac with Apple Intelligence, Apple's built-in model. Otherwise [Ollama](https://ollama.com) with a model. | Free. Nothing leaves your computer. The answers are simpler. |
| **Your own server** | The IP and port of a server that speaks the same language as OpenAI's, such as LM Studio, Ollama, llama.cpp, vLLM or a LiteLLM gateway. An API key if it wants one. | Free, on your own hardware. |
| **API key** | A key for Claude, Gemini, OpenAI or xAI. | The provider bills you for each question. |

![Settings › AI with two AIs connected, and what may be sent](images/ai-settings.png)

To connect one:

1. Open **Settings › AI** and press the button beside the AI you use.
2. Sign in, or give the address and the key. For ChatGPT your browser opens;
   come back to Tunnels when it says you can.
3. Try it: select a tunnel that stopped and press **Explain this**. You see what
   is sent, and nothing goes out before you press **Send**. (A model on this
   computer is asked at once, because nothing leaves it.)

For your own server, `192.168.1.50:1234` is enough: Tunnels adds `http://` and
`/v1`. Without encryption it only connects to this computer and to private
networks (10.x, 172.16 to 172.31, 192.168.x, 169.254.x, Tailscale's 100.64 to
100.127, and names that end in `.local`), and it says that others on that
network could read your questions and the key. Any other address needs `https`.

A Claude or Google AI plan can't be used inside other apps this way. With one
of those, connect Tunnels to [Claude Code or Antigravity](agents.md) instead.

You can connect more than one and choose for each question. The one you used
last is chosen the next time, and when one gives no answer, the others are
offered. **Disconnect**
removes the sign-in or the key from your computer, and tells OpenAI to end the
sign-in.

## Choose the model

ChatGPT, Ollama, your own server and an API key can offer several models. Until
you choose one, the first that they offer answers. Choose another:

- in the sheet that shows what is sent, before you press **Send**;
- under an answer, where the name of the model that gave it is. Another one
  gets the same question again, and so does another AI from the same list;
- in **New tunnel** and **Share a port**, under **Describe it**;
- in **Settings › AI**.

Tunnels asks for the list of models with your sign-in or key, and sends nothing
else for it. Apple's model and Grok Build have no choice.

## Explain a problem

When a tunnel stopped, or it is up but nothing answers behind it, press
**Explain this** in its details or in the menu. The answer says what the most
likely cause is, shows the line of the log it comes from, and lists what to
try. Below it you can ask a follow-up.

The line under **What shows this** is always one that is really in your log:
Tunnels looks it up, and leaves out one that isn't.

What to try has buttons, and they are Tunnels' own: open the server's ports,
the log or the editor, check the server's identity, test, or try again. An AI
can't add another kind. Every login still counts toward the
[limit](staying-unbanned.md).

A command for the server is never run for you. **Put in a terminal** opens a
new session and writes it at the prompt without pressing Return. Tunnels does
that only for commands it knows: ones that look at something, and ones that
restart a service. Any other command can only be copied, with a note to read
it first.

When a server shows a new or changed identity, the steps are always Tunnels' own:
ask whoever runs the server, and compare. An AI's steps are not shown there, and
a command that starts another `ssh`, or restarts the one you came in with, is
dropped from any answer.

An AI can be wrong. Nothing changes until you press something.

In a terminal, `tunnels explain NAME` does the same, and `tunnels explain NAME
--show` prints what would be sent and sends nothing.

## Explain a computer under Connect

![A computer that can't connect, and why](images/ai-connect.png)

A computer that uses this one, and can't connect, has **Explain this** next to
its problem under **Connect**. So has **Pair** when it fails, and the answer
stays in the same window.

The AI gets the error, where the other computer listens, and whether its
address is on a network that this computer is on now, with names and addresses
replaced. It never gets the invitation. What to try can only have these
buttons: **Try again**, **Paste an invitation…** and the log. Nothing is paired
or connected until you press one.

When something answers there with another key, the steps are Tunnels' own.

## Describe a tunnel

![New tunnel, filled in from a sentence](images/ai-describe.png)

In **New tunnel**, write what you want in **Describe it**, such as "the Postgres
on db-staging, through the bastion, on port 5433 here", and press **Fill in**.
Fields that the AI filled in are marked until you change them. Under your
sentence you see how it understood you, what you still choose, and the tunnel in plain
words. Nothing is saved or started until you press **Save and start**.

The AI only takes the sentence apart. Tunnels fills in the form, by its own
rules:

- **A server** has to be in your ssh config, in a tunnel you already have, or
  in your sentence. Any other is left out, and the field stays empty.
- **The user, the port and the login** come from your ssh config or that other
  tunnel when it is there.
- **The key** is the one that your ssh config or that other tunnel names for the
  server. Otherwise you choose it. AI never sees or picks one.
- **The service's port** is the usual one for services Tunnels knows, such as
  5432 for Postgres, unless you gave another. A port that only the AI came up with
  is listed under **You still choose**.
- **The port on this computer** is one that is free.

It gets your sentence and the names of the hosts in your ssh config, as they
are, and nothing else: no addresses, users or keys from that file, and none of
your tunnels. Something that looks like a password in the sentence is taken out.

The switch **New tunnel or shared link from a sentence** in **Settings › AI**
hides it.

## Describe a shared link

**Share a port** has **Describe it** too: write "my Vite dev server for 8 hours,
with a password" and press **Fill in**. Nothing is shared until you press
**Share**. Under **In plain words** you read who can open what, and for how long.

Tunnels fills in the form by its own rules here as well:

- **The port** is one that you wrote, or one that something answers on now.
- **The free relay** is chosen only when your sentence has the word "relay",
  because its owner could see the traffic. Otherwise that stays your choice.
- **Your server** is filled in only when its name is in your sentence and it is
  in the form.
- **The time** is one from the list, and never longer than you asked for, unless
  you asked for less than the shortest.
- **The password** is made by Tunnels. AI never sees it.

The AI gets your sentence, and the names and ports of the web servers that run
on this computer. It doesn't get their folders, the names of your servers, or
your links. Something that looks like a password in the sentence is taken out.

## Explain a request to a shared link

![A failed request to a shared link, and why it failed](images/ai-request.png)

A request that failed (a status of 400 or more, or no answer) has **Explain
this** where you see the request. The answer says what went wrong in your app,
shows the words of the response it comes from, and lists what to try. Its only
buttons are **Replay** and **Edit & resend**. A request that was turned away for a missing
password has no **Explain this**: it never reached your app.

The AI gets one request, the one you pick, and nothing of the others:

- the method, the path, the status, the time it took and the content type;
- the names of the fields in the body. Each value is replaced by its kind:
  `text`, `number`, `true or false`. Parts of the path that don't look like a
  plain word, and values after the `?`, are replaced as well;
- the response of your app as it is, up to 4,000 characters, without what looks
  like a password. An app can repeat in its response what a visitor sent, so
  read it before you send it.

It never gets cookies, an authorization or a signature, or a visitor's address:
no header but the content type is sent.

The switch **Requests to a shared link** in **Settings › AI** hides it.

## In a terminal session

![Ask in a session, with a command ready for the prompt and the exact text the AI got, where the password is left out](images/ai-terminal.png)

**Ask**, above a session, opens a panel beside the terminal, or under it where
the session is narrow. It answers a question about what you see there, or gets
you a command. Press one of the questions, or write your own, such as "why is
this log empty?". You get one answer and one command at a time, with what the
command does and whether it only reads.

**Put at the prompt** writes the command in that session and doesn't press
Return, so it runs only when you do. Pressed again, it doesn't type the command twice: the
button says **At the prompt** and only takes you there. When something else is typed at the
prompt, Tunnels leaves it as it is and says so. After `sudo ` it is typed as you expect. When it has ended, the AI reads what it
printed and goes on, without another button. **Read it now** does that for a
command that keeps running. The answers before are behind a link at the top.

**From a warning on Servers**, on the Mac, Ask opens by itself: **See what takes
space** and **See its log** put a command at the prompt, and the panel shows the
question that goes with it, such as how full the disk is and what can go. Nothing
is sent yet. You press Return, and when the command has ended, Ask goes on with
the question. Before that you can press **Ask now**. A host with **Never let AI
read this host** opens without the panel.

**The AI reads a session once you allow it.** On the Mac, Tunnels asks this once for each AI,
with your first question here or [under **Servers**](#about-a-server), and your yes counts for
both. **See the exact text** shows what goes: today's date, the end of
this session, at most 200 lines, and on the Mac the list of commands you ran in it, with addresses and anything that looks like a password
replaced. Names stay as they are, such as those of users, servers and
containers, because the AI needs them to give you a command that works.

- **Allow and ask** sends it. From then on the newest lines of a session also go with each
  question you ask there, and each time a command from Ask that you
  ran has ended. Nothing goes in between, and not for other commands you run.
- **Ask without it** sends only your question and the kind of server, such as
  "Ubuntu 24.04". It is for this session.
- **Stop**, beside **Sees this session**, ends it for this session. **Let it** undoes that.

On the Mac, your yes is for all your sessions and servers, also after a restart. It is for
that one AI at that address: change its address or disconnect it, and it is gone. Under
**Settings › AI**, **May read servers and Terminal sessions without asking** turns it off, and
both places ask again. A yes from a version that sent less, only the last lines or only
a server's numbers, doesn't count here: Tunnels asks once more. On Linux you choose for each session.

Tunnels asks for each AI, also for a model on your own computer, and whatever **Show me what is sent first** says in Settings.
The session's lines aren't read while a program such as `vim` fills the window.

**It remembers the session**, on the Mac. While an AI is connected, Tunnels keeps the
commands you run in a session and what each printed, also the ones you typed yourself and
also after `clear`. With a question goes the list: each command, how much it printed,
and whether it worked. When the AI needs what an earlier one printed, it looks that up, and
the answer says so: **Read what this printed**. So it still knows at the end of a long
session what you did at the start, and closing Ask or changing to another AI loses none
of the commands.

- It is only in the app's memory. Closing the session or quitting Tunnels deletes it,
  and nothing is kept for a host with **Never let AI read this host**.
- An answer that needs a look takes longer: the AI is asked again, up to four times
  for one question.
- A long output keeps its start and its end. Of all outputs together, about 2 MB are
  kept, and the oldest go first.
- Whether a command worked is known only where the shell
  [marks its commands](user-guide.md#commands). Without the marks, Tunnels tells
  commands from the prompt, and several lines pasted at once count as one command.
- A model on your own computer gets a shorter list and can't look anything up: small
  models get lost in it.
- It begins when the session opens, or when you connect the first AI.

**Passwords and other secrets stay here.** Tunnels takes them out on your
computer, before anything is sent:

- what has a name such as `DB_PASSWORD`, `client_secret` or `api-key`, however
  it is written; keys, tokens and hashes; long random strings; and what follows
  a question for a password;
- all that a command printed that shows secrets, such as `cat .env`, `printenv`
  or `docker inspect`: the AI gets only "output left out";
- the passwords of your saved hosts, wherever they appear.

When something may be a password and Tunnels isn't sure, it asks **Is this a
password?** and sends nothing until you press **Hide it** or **Not a password**.
What an earlier command printed is treated more strictly: there Tunnels hides such a word
without asking. It remembers your answer while the session is open. Under each answer it says how many
secrets it hid, and **See the exact text** shows what the AI got.

Your screen still shows everything. A password that is an ordinary word, in the
middle of ordinary text, can't be recognized. For a server that must never be
read, turn on **Never let AI read this host** when you edit the host: Ask then
gets only your question there, and **Explain these lines…** is gone.

Tunnels reads the kind of server over the session's own connection, without a
new login.

On the Mac, Ask goes on while you look at another session or page, and when a
command from it ends there. The session shows **Done** when the answer is in, or
**Needs you** when Ask waits for your choice. Closing the panel or the session, or **Stop**,
ends it.

Tunnels waits up to 3 minutes for an answer, 10 for a model of your own (Ollama,
or a server whose address you typed), and 2 for Apple's model. On the Mac, Ask
says how long it has been waiting after half a minute. A follow-up that failed or
was stopped stays in the chat with **Try again**, which sends it with the session
or the readings as they are then. Nothing is sent again by itself.

**Explain these lines…** is in the right-click menu when you have selected
something. You see what is sent first, and can edit it: only the lines you
selected, at most the last 200, with addresses and anything that looks like a
password replaced. The answer says what they mean and what to try, and
you can ask a follow-up. That one also reads the session, if you allow it.

Tunnels checks each command itself and doesn't take the AI's word for it:

- one that only looks at something, or restarts a service, can be put at the
  prompt;
- one that deletes, or that Tunnels doesn't know, can only be copied, with a
  note to read it first;
- one that shows secrets, such as `cat .env`, is left out, and so is one with
  hidden characters or a line break.

Nothing is put at the prompt while a password is being asked or a program such
as `vim` fills the window.

The switch **Terminal** in **Settings › AI** hides both.

## About a server

On the Mac, **Ask** under **Servers** answers questions about one server in its panel,
without opening a session: "How is it doing?", "What can I do about the disk?", or your
own words.

The AI gets your question and what the page shows of that server: what it is, its
system, disk, memory, load, whether it waits for a restart, and its containers' names
and states. No address, name of the server, user, key or anything from a terminal.
A name that isn't made of plain letters is left out. Addresses and passwords in
your question are replaced, by the same rules as in a session.

A container has its own **Ask**, with its own chat. The AI then gets what the panel shows of
that container: its name, image, state, ports, processor, memory and restarts, and
nothing of the server or the other containers. Its settings, environment and log are never read for it.

Before the first question, Tunnels asks whether that AI may see your servers and Terminal
sessions. It is one question for both places: once you pressed **Allow and ask** here or
[in a session](#in-a-terminal-session), the other doesn't ask. **See the exact text** shows
what goes to the letter, before and after. Later questions send the newest readings with them.
Another AI asks again, and **Settings › AI** turns it off. A host with **Never let AI read this
host** is never read, whatever you allowed.

If your question names another server on the page, Tunnels stops before anything is sent.
**Ask about** that one takes the question there, and you allow it there as usual, or ask about
this one anyway. The names are compared on your Mac.

A command in the answer isn't run. **Put in a terminal** opens a session with it at the
prompt, and you press Return. One that deletes something can only be copied. The chat
isn't saved. A host with **Never let AI read this host** has no **Ask**.

## What is sent

This is about explaining a problem with a tunnel; what **Describe it**, a terminal session,
Connect and a request to a shared link send is above.

![What is sent, with names replaced, before you press Send](images/ai-send.png)

Before a question goes out, Tunnels shows all of it, and you can edit it.
(You can turn that off in Settings. A model on your own computer is asked at
once, and you see the text if you then ask another AI.) It has:

- the versions of Tunnels, your system and ssh;
- the tunnel's state, its forwards, and how many logins were used;
- the end of its log, up to 40 lines.

With **Replace names** on, which is the default, the names of servers, users
and tunnels, addresses and key paths become `server-1`, `user-1` and so on.
They are put back in the answer on your computer. Read the text before you
send it: Tunnels can't know every name that a server writes in its messages.

Tunnels never adds a key, a passphrase or a password, or anything that went
through the tunnel, and takes out of the log what looks like one, by the same
rules as [in a terminal session](#in-a-terminal-session).

## What AI in Tunnels can't do

- **Act by itself.** It writes text. You press the button.
- **Work in the background.** It is asked only when you ask. In a session that
  you allowed, it also reads what a command from Ask printed, once you ran it.
  The same goes for a command from a warning on Servers.
- **Follow orders from a server.** The log has words that servers wrote, and
  the AI is told that they are data. If one fools it anyway, all it can change
  is the text you read and which of the fixed buttons you see.
- **Use tools.** Grok Build is started with all its tools taken away, in an
  empty folder, and Tunnels stops it if it reports any.

## Where things are kept

- The ChatGPT sign-in and API keys: in your Mac's Keychain (item "Tunnels:
  AI"), or on Linux in the desktop's keyring. Never in a file.
- Which AI you connected and the switches: in `ai.json`, see
  [Files](files.md).
- The answers: nowhere. They are gone when you close them or quit.

What the AI's provider keeps is up to its terms and your settings there. Grok
Build keeps its own copy of each question in its folder on your computer.
Tunnels asks OpenAI not to store the questions it sends.
