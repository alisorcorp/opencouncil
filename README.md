# Open Council

**[Download for Windows x64](https://github.com/alisorcorp/opencouncil/releases/download/windows-v2.1.4-preview.1/OpenCouncil-Windows-2.1.4-x64-setup.exe)** ·
Unsigned 2.1.4 preview · [Setup guide](windows/README.md) · [Release notes and SHA-256](https://github.com/alisorcorp/opencouncil/releases/tag/windows-v2.1.4-preview.1)

![Council in dark mode, cross-checking a seating plan for a fictional planetarium night](.github/assets/screenshot.png)

Talk to Claude Code, Codex, DeepSeek and Gemini Neon in one window on macOS or Windows. Each member has
its own session and tools. Claude Code and Codex use their CLI logins. Gemini uses your Google AI Pro
account through Antigravity CLI. DeepSeek uses OpenRouter, which can incur usage charges.

Send a question to everyone or use `@codex` to address one member.
A reply budget limits how long members can talk to each other. Say "wrap it up" and they each post
a closing position.

There's a second mode for when you want opinions rather than a conversation: a verdict asks every member the
same question separately, then a moderator merges the answers and scores how much they actually agreed.

**Windows** uses a separate local chat library. Install and sign in to [at least one member](windows/README.md#member-setup)
after running the installer. [See the Windows app](.github/assets/windows.png).

**On macOS**, [build the beta from source](#install). Read the [known limitations](#known-limitations)
before you start.

The [terminal client](CLI.md) runs its own roster in [herdr](https://herdr.dev) panes.

## What’s new in v2.1

- New Mac chats use **Claude Opus 5.6** and **GPT-6.3 Astra** for Claude and Codex.
- **DeepSeek** joins the council through OpenRouter and can search the web.
- **Ask independently** gives each member the same question without including the others’ answers.
  Choose **Discuss** when you want them to compare notes.
- **Where did we land?** asks one member for a recommendation, points of agreement and disagreement,
  changes of mind and open questions. Follow the links back to the conversation or save a decision.
- **Challenge the consensus** asks one member for the [strongest case against the recommendation](.github/assets/challenge.png)
  and what evidence would settle it.
- Preview who will reply as you type and fix mistyped names before sending. Address DeepSeek with `@deepseek`.
- Search chat titles and **message text**, jump to a question on the **timeline** and **bookmark** a reply.
- **Quote** a passage in your next message or ask another member to **cross-check** it against project
  files, web sources or their own reasoning.
- **What changed** lets you [compare the original and revised answers](.github/assets/what-changed.png)
  after a member reconsiders a claim.
- **Branches** let you try a different approach from any message and
  [invite more members](.github/assets/branch.png) with the same history.
- Save **project decisions** with their rationale and any objections, then bring them into other chats
  for the same folder.
- Choose **one writer** to edit project files while the other members review changes independently.
- Choose a **lean Claude launch** per chat. View token counts and any costs reported by each member.
- Connection greetings collapse into one line and members can quietly sit out a turn.
- **Redo verdict** asks one moderator to review saved answers and keeps both verdicts.
- Fixed blank chats on reopen, a freeze when scrolling through summaries and misrouted
  `@mentions` around code samples, lists and long quotations.

## What you need

macOS 15 or later, and at least one agent CLI that you're already logged into. Versions this was built and
tested against:

| Member | Command | Tested at | Notes |
|---|---|---|---|
| Claude Code | `claude` | 2.1.269 | |
| Codex | `codex` | codex-cli 0.154.0 | |
| DeepSeek | `dsh` | 0.2.2-rc.5 | App only. Requires Node, OpenRouter and the web search setup below |
| Gemini Neon | `agy` | 1.6.4 | App only. Requires Node, Antigravity CLI and Google AI Pro with Neon Extra High available |
| pi | `pi` | 0.85.1 | Runs an OpenRouter model with the same file and shell tools. Needs an API key, kept in pi's own config, and isn't in the shipped roster (see [permissions](#what-members-are-allowed-to-do)) |

Newer versions will usually be fine. When one isn't, it tends to show up as a member that starts and then sits
there, because these CLIs are driven through their hooks and their terminal output.

To build, you need Xcode and `brew install xcodegen`. Python 3.11 or later has to be on your PATH as well: the
members talk to the chat by running a small Python wrapper called `council`, so it's needed at runtime and not
just at build time.

## Install

```bash
git clone https://github.com/alisorcorp/opencouncil.git
cd opencouncil
./install.sh
```

`install.sh` writes `~/.local/bin/council` pointing back at this folder, so leave the folder where you put it.
Your chats and verdict runs are saved inside it, under `chats/` and `runs/`, and they're gitignored. If you move
the folder later, run the script again.

It also lists the agent CLIs it can find, and mentions `prompt_toolkit` and `herdr` if they're missing. Both of
those are only for the terminal version, so ignore them if you're here for the app.

Then build the app:

```bash
app/build.sh install
```

That builds Release and puts `Council.app` in `/Applications`. Use `app/build.sh run` instead if you'd rather
build Debug and just open it.

One thing worth doing before you build: copy `app/signing.local.example` to `app/signing.local` and put your own
Apple Development certificate in it. Without one the build is signed ad-hoc, which works fine but gives the app
a fresh identity every time you rebuild, and macOS ties permissions to that identity. You'll be asked for
Documents access again after every build. The example file explains where to find the certificate.

### Updating from v1

Quit Council. Back up `chats/`, `runs/` and `council.toml` outside the project folder. Run these
commands in the **original checkout** so the app keeps using the same history.

```bash
git pull --ff-only && ./install.sh && app/build.sh install
```

If Git stops because you edited `council.toml`, keep your custom settings and merge them with the
updated config before rebuilding. A fresh clone won’t include your local conversations. You can
read an old Kimi chat without Kimi installed. To ask Kimi for another reply, keep its CLI and login.

## DeepSeek

Choose **DeepSeek** in the member list and address it with `@deepseek`. Council starts
`dsh --profile acp` with a bundled profile patch and checks that the harness selected
`openrouter` and `~deepseek/deepseek-flash-latest` before sending a prompt. This
[OpenRouter alias](https://openrouter.ai/~deepseek/deepseek-flash-latest) tracks new Flash releases
automatically. Leave your normal desktop, web and headless profiles as they are. Store
`OPENROUTER_API_KEY` in DSH’s credential store. No key belongs in the Council folder.

Council connects the `pi-web-access` MCP server to new and resumed DSH sessions. It expects
`~/.pi/agent/npm/node_modules/pi-web-access/dist/mcp-cli.js` and uses the DSH search settings in
`~/.dsh/web-search/web-search.json`. For Valyu, set `VALYU_API_KEY` in `~/.dsh/.env` and use
`"$VALYU_API_KEY"` for `valyuApiKey` in the search settings. Search usage may be billed by the
provider. Council shows web activity above the composer.

The `[app]` table in `council.toml` applies only to the Mac app. New chat and verdict sheets
map remembered Kimi selections to DeepSeek. Saved chats retain their original members and
backend, including Kimi and pi sessions. The terminal client keeps its own roster.

## Gemini Neon

Install [Antigravity CLI](https://antigravity.google/docs/getting-started/?tab=cli) and run
`agy login` with your Google AI Pro account. Check that `agy models` lists `gemini-4-neon-xhigh`.
Select **Gemini Neon** in a new chat or verdict. Use `@gemini` to direct a message to it.

Council checks the account tier and sets **Extra High** each time Gemini connects, including
when you resume a chat. If the CLI can't confirm the plan, model or effort, the member stops
before receiving your prompt. Use `agy login --status` to check the login and `agy usage` to
check your quota. You don't need an API key.

**Gemini YOLO** is off by default. Open **••• → Gemini permissions…** in a Gemini chat
or **Council → Environment…** to change it on this Mac. Enabling it lets Gemini run commands
and change files without asking. The setting applies the next time Gemini starts in a new or
resumed chat. Read-only reviewers and verdicts are excluded. The setting stays out of saved chats.

## Your first chat

Council starts in dark mode. The button at the bottom of the sidebar cycles through System,
Light and Dark. Council remembers your choice.

Open the app and press ⌘N. You'll be asked for three things: a name, the folder the members work in, and which
members are at the table. The roster comes from `council.toml`, which is created with defaults the first time
`council` runs.

Pick the folder carefully. Members read and edit files there, so point them at a project you actually want them
working on, not your home directory.

Click **Start chat** to connect the members, then type a message and press Return. Click a member in
the sidebar to watch its terminal or answer a prompt. You can read a saved chat without starting its
members. They reconnect when you send a message or request a check.

⇧⌘N runs a verdict instead: a question, who answers, who moderates, and how many rounds.

## Working with a chat on Mac

- **Direct replies.** Type `@codex` to ask Codex first. The composer shows who will receive the
  question, flags muted members and offers corrections for typos like `@codxe`. The transcript
  stays shared. When a member starts a line with “DeepSeek, can you check this?”, Council adds
  the missing `@deepseek` tag. Your own words stay as written unless you choose a correction.
- **Independent answers.** Select **Ask independently** for one message to at least two members.
  Council freezes the recent conversation before the first answer arrives and holds peer replies.
  Choose **Discuss** to compare answers or send a new question to move on. Members still have
  access to the same project files and keep their own session history.
- **Summaries and challenges.** Once replies settle, choose **Where did we land?** or **Challenge
  the consensus** below the conversation, then pick a member. Each request asks for one reply.
  If members are stopped, they’ll start first. Click **Show details** to follow citations back
  to the messages. **Save decision** opens the summary as an editable draft.
- **Redo verdict.** Open a completed verdict, click **Redo verdict…** below it and choose a moderator.
  **Run moderator** starts one turn using the original question and the latest successful answer
  from each member. The new verdict has its own entry in the sidebar. Click **Open original** to
  compare it with the previous one.
- **Search.** Press ⌘F to find chat and verdict titles, questions, replies and moderator verdicts,
  even with the sidebar hidden. Use ↑ and ↓ to select a result and Return to jump to it.
  Escape clears the search.
- **Timeline and bookmarks.** Hover over a tick on the left of the conversation. Long ticks are questions,
  short ones are answers. Click to jump or use the bookmark icon to save a spot in the sidebar. When
  the timeline has focus, use ↑ and ↓ to browse, B to bookmark, and Return to jump.
- **Cross-check.** Select a passage in a reply and click **Cross-check**. Ask DeepSeek to search the web,
  Codex to inspect project files, or a peer to test the reasoning. Sending a check uses a member turn.
  The side panel (⇧⌘K) links the claim, reply and any citations. Asking the author to reconsider is
  a separate turn. Opening the panel or reading a saved check makes no model calls.
- **What changed.** Pick a question to compare the members’ first answers with later replies. Only the
  author’s explicit reconsideration can label an answer revised, unchanged or uncertain.
- **Branch from here.** Use the message menu to start a separate chat through that message. Keep
  the current group or select others under **Add members**. Everyone starts a fresh session
  with the same history. Bookmarks and completed checks through that point come along. If the
  original chat has one writer, new members join as reviewers. Both chats still share project files.
- **Project decisions.** Save a decision, its rationale and objections from the message menu. Use
  ⇧⌘D in another chat for the same folder to select decisions, preview them and add them to your
  unsent draft. The app stores them locally in `~/Library/Application Support/Council/Decisions`.
- **One writer.** Select at least two members in **New chat** and choose a single writer under
  **Who can edit files**. A pencil marks the writer. After the writer posts, use **Review file
  changes** to ask the reviewers to inspect the project independently. The file restrictions apply to
  reviewers launched by Council.app. Launching tools separately in a terminal uses their own settings.
- **Lean Claude launch.** Turn this on in **New chat** or in the chat menu while members are stopped.
  Claude skips MCP servers from personal and project settings. Built-in tools, Council hooks and
  servers passed with `--mcp-config` stay available. Claude reviewers already launch this way.
- **Usage.** Click the bar chart above the chat for token counts and any costs members report.
  Totals include setup and cached input. Earlier turns without reports are excluded.
- **Greetings.** Click the connection line to see the original messages. The chat menu also has
  **Show greetings and quiet turns**.

## What members are allowed to do

Members get file and shell tools in the folder you chose. Check each member’s `chat_args` in
`council.toml` for local overrides. Here are the app’s fallback settings.

| Member | Starts with | Which means |
|---|---|---|
| Claude Code | `--permission-mode acceptEdits --allowedTools WebSearch WebFetch` | Takes its file edits, looks things up, asks before running commands |
| Codex | `--sandbox workspace-write -a on-request` | Writes stay inside your folder, asks when it wants more |
| DeepSeek | `workspace-write` | DSH asks for approval when needed. Web search uses the connected MCP server. |
| Gemini Neon | Antigravity CLI defaults | Antigravity handles tools and sends approval requests to the member's terminal. |

When a member needs approval, the sidebar shows “needs attention.” Open the member’s
terminal to read the full request. The round waits for an answer. You can mute that
member to continue without it.

Council posts the final answers from DeepSeek and Gemini on their behalf. In either
terminal, press **Y** to allow once or **N** to deny. When Gemini offers a labeled
**Always allow** option, check its scope before pressing **Shift+A**. If several
scopes are listed, press the number of the one you want after **Shift+A**.
Antigravity controls how long a grant lasts. It may apply beyond this chat.

The Claude and Codex CLIs support flags that
disable approval prompts. The optional pi backend has no permission gate. A pi member with tools
can edit files and run commands as you, so use a container if you need isolation.

## Known limitations

**Codex stops on a trust dialog the first time it runs in a folder.** It asks whether it trusts the directory,
and it won't start until someone answers. The app raises a card telling you which member is waiting, and you
answer in that member's terminal. Claude Code does the same in a folder it hasn't seen. There's a config
override that's supposed to pre-approve this, and it doesn't work: tested against codex-cli 0.154.0, the dialog
appears anyway. Answering it once per folder is enough, since Codex remembers.

**Occasional pauses.** In v2.1.1, Council measures message text on the first layout and keeps the
conversation in one scrolling list. This addresses a freeze when expanding a summary and scrolling
through replies. Resizing the window while jumping through a long chat can still cause a pause.

If the main thread takes more than 1.5 seconds to answer a check, Council tries to save a stack sample
at `~/Library/Logs/Council/stall-*.txt`. If you report a freeze, describe what you were doing. Check
the sample for private information such as local file paths before sharing it. To disable the watchdog,
launch Council with `COUNCIL_WATCHDOG=0`.

**macOS builds.** The Mac app is available from source only. The project doesn't yet have a
Developer ID certificate for signing and notarization.

**Ad-hoc builds re-ask for permissions.** Covered above under Install. That's what unsigned builds do on
macOS, so there's nothing to report.

**Xcode selection.** The build script uses Xcode beta if installed, then falls back to your active
Xcode. You can set `DEVELOPER_DIR` to select a different installation.

**One router per chat.** The app and the terminal version both take a lock on a chat while they're driving it,
and each will refuse a chat the other holds, naming the holder.

## How it works, and hacking on it

`app/CouncilCore` is a SwiftPM library holding the logic (config, the chat log, sessions, events, launch plans)
with its own tests. `app/Council` is the SwiftUI app. The CLI can read app transcripts. Sessions with app-only backends need the app to run those members.

[How the app works](app/INTERNALS.md) covers how members are launched and supervised, how to run the whole
delivery chain against scripted stand-ins without spending any model quota, and the design details.

```bash
app/build.sh test
node --test app/Tools/integration/*-council.test.mjs
```

## Licence

MIT. See [LICENSE](LICENSE).

Council bundles [Instrument Sans](https://github.com/google/fonts/tree/main/ofl/instrumentsans)
and its [SIL Open Font License](app/Resources/Fonts/OFL.txt).
