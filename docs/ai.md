# AI in Tunnels

Tunnels can ask an AI that you already use why a tunnel doesn't work. It is
off until you connect one, in **Settings › AI**, and Tunnels does everything
else without it.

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
| **Your own server** | The IP and port of a server that speaks the same language as OpenAI's, such as LM Studio, Ollama, llama.cpp or vLLM. An API key if it wants one. | Free, on your own hardware. |
| **API key** | A key for Claude, Gemini, OpenAI or xAI. | The provider bills you for each question. |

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
  gets the same question again;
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

## What is sent

Before a question goes out, Tunnels shows all of it, and you can edit it.
(You can turn that off in Settings. A model on your own computer is asked at
once.) It has:

- the versions of Tunnels, your system and ssh;
- the tunnel's state, its forwards, and how many logins were used;
- the end of its log, up to 40 lines.

With **Replace names** on, which is the default, the names of servers, users
and tunnels, addresses and key paths become `server-1`, `user-1` and so on.
They are put back in the answer on your computer. Read the text before you
send it: Tunnels can't know every name that a server writes in its messages.

It never has a key, a passphrase or a password, or anything that went through
the tunnel.

## What AI in Tunnels can't do

- **Act by itself.** It writes text. You press the button.
- **Work in the background.** It is asked only when you ask.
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
