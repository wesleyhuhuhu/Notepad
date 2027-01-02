# Local LLM, from anywhere

Chat with models running on your PC from a website hosted on GitHub Pages, and run Claude Code sessions on any of your computers from the same site.
- **Chats and sessions live on the PC.** Every device shows the same list, and replies keep going when you close the page.
- **Projects have memory.** Every project folder gets its own `CLAUDE.md`. The model reads it on every message, can read the project's code (read-only), and can write or update the `CLAUDE.md` for you.

```
Phone / laptop browser
   │  https://<you>.github.io/<repo>/      (static page, GitHub Pages)
   │
   ▼  https://<pc-name>.<tailnet>.ts.net   (Tailscale Funnel, public HTTPS)
bridge/server.js  on your PC, port 8787    (token check, CORS, CLAUDE.md tools)
   │
   ▼  http://127.0.0.1:8090                (Basalt)
Basalt  ──  your model on the GPU
```

GitHub Pages only serves static files, so the page can't run the model itself. It sends your messages to the **bridge** on your PC, which Tailscale Funnel makes reachable over the internet. Your PC has to be on with the bridge running.

## What's in here

| Path | What it does |
|---|---|
| `docs/index.html` | The website. GitHub Pages serves this folder. |
| `bridge/server.js` | Local server: checks the access token, streams chat from the model, manages projects and their CLAUDE.md files. No npm install needed (Node 18+). |
| `bridge/chats.js` | Chats stored on the PC, and replies that run in the background. |
| `bridge/hosts.js` | Computers that run Claude Code sessions for the website, and those sessions. |
| `bridge/people.js` | What each person may reach with Codepad: everything, their own projects, or nothing. |
| `host/browser.mjs` | The browser Codepad sessions can open pages with. |
| `host/folder-guard.mjs` | Refuses commands that reach outside the session's folder, for people with limited access. |
| `bridge/chats/` | Your chats and sessions, one folder each (messages plus attached images and files). Never committed. |
| `reader/` | Turns PDF, Word, Excel, PowerPoint and EPUB files into text, with [MarkItDown](https://github.com/microsoft/markitdown). Set it up once with `reader\setup.ps1`. |
| `host/claude-remote.mjs` | The program that runs Claude Code sessions on a computer (uses the Claude Agent SDK). The PC starts its own copy. |
| `cli/` | `claude-local` (Claude Code in a terminal with your model) and `claude-remote` (let the website run sessions on another computer). |
| `bridge/config.json` | Your settings and **secret access token**. Created on first run; never committed. |
| `bridge/backups/` | A copy of each CLAUDE.md is saved here before every change (last 50 per file). |
| `start.ps1` | Turns on Funnel and runs the bridge, which starts Basalt and loads the model. |
| `install-autostart.ps1`, `autostart.ps1`, `stop-bridge.ps1` | Start all of that automatically at login (a Windows task), and stop it. |

## Projects and CLAUDE.md

Projects are the folders inside `projectsRoot` (set to `Documents\Projects`). Each one's memory file is `<project folder>\CLAUDE.md`.

```
Documents\Projects\
  CLAUDE.md               ← global: applies to every chat (who you are, how you like answers)
  Car Scraper\
    CLAUDE.md             ← this project only: what it is, stack, structure, commands, notes
  Music Player\
    CLAUDE.md
```

- **Pick a project** in the menu at the top of the site. Chats that aren't in a project are under **General Chats**, the menu's first section. A project's chats are listed on the left; **New chat** starts another one in that project.
- **New project…** in that menu creates the folder plus a starter CLAUDE.md (Overview, Tech stack, Structure, Commands, Conventions, Notes).
- **Generate project notes from code**: the model lists the project's files, reads the README and main source files, and writes the CLAUDE.md. Use it on existing projects, and again later to refresh it.
- On every message the model gets the global CLAUDE.md plus the selected project's. Ask it to "remember" something and it decides which file it belongs in (project facts → project file, things about you → global).
- The website calls these files **project notes** (and global notes). The **Project notes** button opens an editor with a project/global switch, so you can read and edit either file yourself. On a phone this button and the model are under the message box, beside the context use, and the "Model can edit project notes" checkbox is in the editor.
- Untick **Model can edit project notes** under the message box to make the files read-only for a chat. `"allowModelEdits": false` turns edits off entirely; `"allowCodeReading": false` stops the model reading project code.

To keep context small, the model has a **search tool** (`search_project`) that returns only matching lines, and it can read just a range of lines from a file. It's told to search first and read only what it needs, rather than whole files.

What the model can and can't touch:
- It can **read** files inside the selected project folder only. Paths outside it (`..\`, absolute paths, symlinks out) are refused.
- It can't read `.env` files, private keys, certificates or similar secret files, and it skips folders like `.git`, `node_modules`, `bin`, `obj` and `venv`.
- The only files it can **write** are CLAUDE.md files. To change code or run commands, start a **Codepad** session instead (see below).

**Web access in chats.** Plain chats can search the web (`web_search`, through the same Exa key as Claude Code's WebSearch) and read web pages (`web_fetch`, in parts of about 12,000 characters). The model is told today's date, so it searches for current information. With a Brave key, searches also bring passages from Reddit threads (see Web access below).
- Pages on the PC itself, your home network or your tailnet are refused, so a web page can't trick the model into reaching local services.
- `"allowWebTools": false` in `bridge/config.json` turns both off. Without an Exa key, chats can still read pages but not search.
- Measured: "what's the latest Node.js LTS?" took one search and one page read, about 48 s, and the answer was correct with sources.

## Images and video

If the model can see images (the model menu says so), attach them with the paperclip button, by pasting, or by dragging files onto the chat.

- **Images** are shrunk in the browser to at most 1280 px on the longest side before sending.
- **Video** is turned into still frames, about one per second, up to 8 frames, along with a note telling the model the timestamps. The model sees images, not motion, and there's no audio. The browser has to be able to play the file: MP4 and WebM work everywhere, while iPhone HEVC videos work in Safari.
- Up to 16 images per message, counting each video frame.
- Images use context: on Qwen3.8 27B, one token per 32×32 pixels, so a 1280×800 image is about 1,000 tokens and a video frame about 350. Earlier images are sent again with every message in the same chat.
- Attached images are saved on the PC with the chat (`bridge/chats/<id>/files/`), so the model can still see them after a reload or from another device.

**Files** can be attached to a chat, too, up to 10 MB each and 25 MB per message, with any model:
- **Text files** (code, `.txt`, `.html`, `.bat`, `.csv`, …) go to the model as they are. **PDF, Word (`.docx`), Excel, PowerPoint (`.pptx`) and EPUB** files go as their text, with tables and speaker notes but without pictures (`bridge/documents.js`, `reader/`). A scan has no text: attach photos of its pages instead.
- The model gets up to 600,000 characters per message, less if its context is small or the file is mostly numbers (a digit takes about as much room as a short word). If a file is longer, its label says how much was sent ("first 27%").
- **Set up the reader** (once, needs Python 3.10+, about 90 MB to download): `powershell -ExecutionPolicy Bypass -File reader\setup.ps1`, then restart the bridge. Without it, only text files work. It makes its own Python environment in `reader/.venv`, with the exact versions in `reader/requirements.txt`. Each file is read in a process of its own that is ended after 90 seconds, and nothing in a document is opened or run: no links, no linked pictures, no macros.

## Context and compaction

The context meter under the message box shows how much of the model's context the chat uses (for example `12.3k / 55.3k`). It turns orange near the compaction point and red near the limit. A `~` means it's an estimate.

Compaction works like Claude Code's:

- **Automatic:** when a chat passes 80% of the context (`compactAt` in `config.json`), the bridge has the model write a structured summary of the older messages. The summary covers goal and requests, key facts and decisions, files and code, problems and fixes, current state, next steps and progress. It replaces those messages. The newest few messages are kept word for word. Thinking is switched off for the summary so it fits in the room that's left. Very long chats are summarized in parts.
- **Manual:** the **Compact** button summarizes the whole chat now, like `/compact`, with an optional "focus on…" note.
- **What happens to the chat:** compacted messages stay visible but faded, and are no longer sent. A "Context compacted" marker shows the summary, which you can expand.
- **CLAUDE.md:** CLAUDE.md files are re-read on every message, so compaction never loses them. In a project, each compaction also writes the summary's **Progress** section into that project's CLAUDE.md, so even a brand-new chat starts from it. A backup is kept, and you can untick this in the Compact dialog.

Measured on the RTX 5070 Ti: a ~40k-token chat compacted to about 2k tokens in roughly 45 seconds, and the model still answered detailed questions about it correctly.

Compaction keeps a long chat going, but it can't help a single message that's too big. A message that fills most of the context, like a 90k-token paste into 96k, leaves almost no room. Put big documents in the project folder instead; the model searches them and reads only the parts it needs.

Settings in `config.json`: `"autoCompact": false` turns automatic compaction off; `"compactAt": 0.7` compacts earlier.

## More than one person

Each person sees only their own chats and Claude Code sessions. You and the people in `bridge/config.json` sign in with an access token; anyone else signs in with just a name.
- **Your account:** `accessToken` in `bridge/config.json`, named by `"ownerName"`. It's an admin: a **Mine | <name> | Everyone** switch under **New chat** (a menu once there are more people) changes whose chats the list shows. **Everyone** groups them by person: you first, then the others by name, each with their five newest conversations and **Show more**.
- **Other people:** `"users": [{ "name": "Partner", "token": "…", "admin": false }]`. Tokens need at least 16 characters. `"admin": true` would let that person view the others' chats too. Restart the bridge after changing the list.
- **Signing in with just a name:** send someone the **invite link** (**Settings → Invite link**, `https://<site>/#invite=<code>`). The page asks for their name, and that name is their login.
  - **A name belongs to whoever used it first.** Anyone else who types it reads that it's already in use, and to try adding a last name. Each name gets a token of its own, kept by the browser. After signing out, the person it belongs to types it again in the same browser and is back in their chats.
  - **Another device, or a browser that forgot them:** their **sign-in link** (**Settings → Your sign-in link**, `https://<site>/#token=<key>`) signs them in there. Whoever has it is signed in as them. If someone lost theirs, **Link** next to their name under **Settings → Codepad access** gives it to you to send. (Safari forgets a site after 7 days of use without a visit to it.)
  - Without the invite link nobody new can sign in. **Replace** makes a new one and the old one stops working; people who have signed in before keep their access.
  - That goes for your own name and the ones in `bridge/config.json` too. **This is my name** under the message asks for the access token.
  - They can use Codepad right away, in projects they make (**Own projects only**, below); full access isn't possible. Turn **They can use Codepad right away** off under **Settings → Codepad access** and they have ordinary chats only, except where you picked something for a person. **Can't sign in** there blocks a name and keeps its chats, and **New people can sign in with the invite link** turns new names off.
  - They get a **Sign out** button next to their name. It clears everything of theirs from that browser.
  - Limits: 20 new names a day and 30 tries per 15 minutes from one address, 50 names in all. The invite code is only 4 characters, so after 10 wrong ones in an hour from one address, or 40 from everywhere, no invite is accepted until the hour is over (people who are signed in don't notice). The people and the invite code are in `bridge/people.json`; what the browser gets is signed with `bridge/signing-key` (delete it and restart to sign everyone with a name out; they then need a new sign-in link from you).
- **Signing in with a token:** the person types their name, presses **This is my name** and enters their token, or opens the one-click link `https://<site>/#bridge=<bridge address>&token=<their token>`. (A link to another bridge than the one the page is set up for asks first, and never gets the sign-in for this one.) For the partner account, that link is in `bridge/partner-link.txt` (ignored by git; keep it private). The sidebar shows **Signed in as <name>**, and **Test connection** says whose token it is.
- **What's separate:** chat lists, live updates and every chat action. Someone else's chat looks the same as one that doesn't exist (404), even when asked for directly by its id. Chats from before this (no `owner` in `chat.json`) belong to you.
- **What's shared:** the models. Projects, their CLAUDE.md files, the global CLAUDE.md and the computers that run Claude Code sessions are shared by everyone with **Full access** (below).
- **Note and `claude-local`** work with any user's token. Note sessions started in a terminal belong to whoever's token that computer's host uses.

## Chats live on your PC

Chats are stored by the bridge in `bridge/chats/`, not in the browser. The website is a window onto them.
- **Same chats everywhere:** the list on the left (on phones, a drawer: tap ☰ or swipe right; swipe left to close it) is the same on every device. Each chat has its own link (`…/#chat=<id>`), so a chat opened on your laptop can be continued on your phone.
- **Replies run on the PC:** closing the tab, locking the phone or losing signal doesn't stop a reply. Open the chat again and it catches up, then keeps streaming. Two devices can watch the same reply live.
- **Several chats per project:** **New chat** starts another one in the selected project. Picking a project shows its chats; open, rename or delete them from the list. Deleting moves the chat to `bridge/chats/.trash/`.
- **One reply at a time:** the model runs one reply at a time. A message sent while another chat is replying waits ("Waiting for the model…") and starts after it. Side questions (below) are the exception.
- **Code blocks** have a header with the language, the file and a Copy button. It stays at the top while you scroll through a long block. The file is what the reply names: in the line that opens the block, the text or heading before it, or a comment in its first line (`nameFiles` in `docs/index.html`, the same in the app). It has to fit the block's language; if it isn't clear which file is meant, none is shown.
- **Math:** formulas in replies (`$…$`, `$$…$$`, `\(…\)`, `\[…\]` and `\begin{…}` environments) are drawn with [KaTeX](https://katex.org), loaded from cdnjs like the other libraries. Code is coloured by [highlight.js](https://highlightjs.org) when the block names its language. Code blocks, prices and shell variables are left as text.
- **Status dots:** pulsing = replying, green = a reply you haven't read yet, red = ended with an error, orange = a Claude Code session waiting for your approval. If you allow notifications, the site also tells you when a reply finishes or a session needs approval while the page is in the background.
- **Thinking levels:** the model menu shows how much the model in use thinks before it answers: Qwen4 has off, low, medium and extra high (its usual level), Nano has low, high (its usual level) and max. The choice counts for everything you ask that model, chats and Codepad sessions alike, on all your devices; everyone has their own. A reply that is running keeps its level, and the next message gets the new one. The level stands near the start of what a model reads, so after a change it reads a long conversation again once. Terminal sessions keep their own `/effort`. The bridge learns the levels from the model's server and keeps them with everyone's choices in `bridge/thinking.json` (`bridge/thinking.js`; `POST /api/thinking` with `{ model, level }`).
- **Links in a reply** open in a new tab.
- **Read on one device, read on all:** the PC keeps up to where you've read each conversation (`bridge/read-marks.js`, in `bridge/read-marks.json`), so opening it on one device clears its green dot on the others, and signing out doesn't bring the dots back. A reply that finishes in the open conversation counts as read if someone used that page in the last two minutes (in the app: while it's on the screen). Only your own conversations get a green dot, also when you look at everyone's. What finished before the file was made counts as read. `POST /api/chats/<id>/read` with `{ at }`; it doesn't count as using the PC for its sleep timer.
- **Stop:** works from any device. If the bridge restarts mid-reply, that reply is marked as stopped.
- **Lost connection:** the page says "PC unreachable", keeps trying, and catches up by itself once the PC is back. A message that couldn't be sent goes back into the message box, and the reason stays above it until you close it or send again.
- **Thinking:** what the model thought isn't shown in the conversation (one Codepad reply can think over a hundred times). The line under each reply has a small **Thinking** link, with the number of parts if there are several; it opens all of it in order, each part followed by the step it led to. It also works while the reply is being written.
- **Generation status:** while a reply or Claude Code session works, a line under it shows what the model is doing: *Reading the search results · 4 s*, then *Thinking · 512 tokens · 54 tok/s*, then *Writing*. Nano answers one request at a time, so with two chats or sessions at once one of them shows *Waiting for another reply to finish · 12 s* until it is its turn. A finished reply shows its stats: tokens (and how many were thinking), tokens per second, time to first token and prompt size. A low tokens/s (below ~40) usually means the model has spilled out of GPU memory (see Model loading).
- **Long ones open quickly:** most of a long Codepad session is the model's thinking and what its steps printed, which stay folded. A device gets the conversation without them (`GET /api/chats/<id>?brief=1`) and loads a message whole when you open one of its folded parts (`GET /api/chats/<id>/messages/<message id>`). The site draws the end first and adds the messages above it while it's idle. Larger answers from the bridge are compressed. A 10 MB session is sent as about 0.3 MB.

**Long replies:** **Start of reply** at the top goes back to where the reply on screen starts, with the end of your message above it. It works while the reply is still being written, and the page then stays there. **Latest** at the bottom goes back to the newest text and follows it again.

**Queue:** a message sent while a reply is running waits above the message box, and goes out when that reply is done. Press Enter, or the round button beside Stop. Several go out one after the other, each once the reply before it is done.
- **Send now** stops the reply in progress (what's written so far stays) and sends that message right away. The pencil puts a message back in the box to change it, × removes it.
- **After Stop, an error or a bridge restart** the queue is on hold: nothing goes out by itself until you press **Send now** or send something else.
- **Where it is:** on the PC, in the chat's `chat.json` (its pictures and files in `files/`), so the page can be closed. Up to 20 messages per chat. It works in chats, Codepad and Note sessions, and `/compact` can wait in a session's queue too.
- **How:** `POST /api/chats/<id>/queue` with a message (sent at once if nothing runs), `{ now: id }` or `{ remove: id }`.

**Try again** under the last reply answers the same message once more. The arrow beside it does that with another model, which is then the model in use for everything.
- **In a chat** the earlier answers are kept: `‹ 1 / 2 ›` switches between them, with the model that wrote each. The conversation goes on from the one on show.
- **In a Codepad session** it goes back to before your message and sends it again, attachments included. Files that were already changed stay as they are, and there is one version.
- **Not possible** for compacted messages, commands, and sessions started in a Note terminal (`POST /api/chats/<id>/retry`, with `{ version: n }` to show another answer).

**Copy** under a reply copies all of it, as Markdown.

**Rewind** (beside the time under each message you sent; with a mouse, point at the message) goes back to before that message. It and everything after it leave the chat, and its text returns to the message box so you can change it and send it again. **Undo** brings everything back, until something new is sent or compacted (`POST /api/chats/<id>/rewind` with `{ messageId }` or `{ undo: true }`).
- **Only the conversation goes back.** Files that Codepad changed and project notes stay as they are, and attachments have to be added again.
- **Not possible** for compacted messages (the model only has their summary), commands such as `/compact`, sessions started in a Note terminal, and while a reply is running. Sessions compacted before 2026-12-25 can still show the button on such a message; it then says why it can't.
- **Codepad sessions:** Claude Code keeps its own copy of the conversation, so the host finds the message there (by the id the bridge gave it, or by text and time for older ones), and the next message resumes from the entry before it (`resumeSessionAt`). A host on another computer needs this version too.

## Claude Code with your local model

`cli/` has launchers that start [Claude Code](https://claude.com/claude-code) using the model on your PC instead of Anthropic's servers. They work on the PC itself or on any other computer, through the public bridge address. Your normal `claude` command is unchanged; the launcher sets everything only for the session it starts.

**Install on Windows.** Copy both files next to `claude.exe`, which is already on your PATH:
```powershell
Copy-Item cli\claude-local.ps1, cli\claude-local.cmd "$env:USERPROFILE\.local\bin\"
```

**Install on macOS or Linux:**
```bash
mkdir -p ~/bin && curl -fsSL https://raw.githubusercontent.com/wesleyhuhuhu/Notepad/main/cli/claude-local.sh -o ~/bin/claude-local && chmod +x ~/bin/claude-local
```
If `~/bin` isn't on your PATH, add `export PATH="$HOME/bin:$PATH"` to `~/.zshrc`.

**Use:** run `claude-local` in a project folder. The first run asks for:
- **the bridge address:** `http://127.0.0.1:8787` on the PC itself, or your `https://…ts.net` address anywhere else;
- **the access token.**

Both are saved (Windows: `%APPDATA%\claude-local\config.json`, macOS/Linux: `~/.config/claude-local/config`, readable only by you). Any normal `claude` options pass straight through, e.g. `claude-local -p "fix the failing test"` or `claude-local --continue`.

| Option | What it does |
|---|---|
| `--all-tools` | Every Claude Code tool. By default only Read, Edit, Write, Bash, Grep, Glob, WebFetch, WebSearch, and the ones for questions, plans, the checklist and stopping background commands are sent: ~6.5k tokens of tool descriptions instead of ~14.2k (measured 2026-12-29 with 2.1.291). |
| `--max-output N` | Longest reply, thinking included (default 32768 with a 192k+ context, as with Qwen4 in Basalt; else 16384). Lower leaves more room before compaction; higher allows longer thinking. |
| `--context N` | Tell Claude Code a smaller context than the loaded model's. |
| `--reserve N` | Tokens kept free before Claude Code auto-compacts, beyond room for one full reply (default 8000 with a 192k+ context, else 3000). Lower compacts later. But if a turn overflows the real context, Basalt refuses the request, so don't go much lower. |
| `--setup` | Change the saved address or token. |

**How it works:**
- **The bridge's endpoint:** the bridge exposes Anthropic's API format at `/v1/messages`, protected by the access token, and forwards it to the model server. Claude Code puts some system messages in the middle of the conversation, and Qwen's chat template rejects those ("System message must be at the beginning"), so the bridge folds them into the neighbouring user message.
- **Settings the launcher passes:** it asks the bridge which model is loaded and its context size, then starts Claude Code with:
  - `ANTHROPIC_BASE_URL` and `ANTHROPIC_AUTH_TOKEN` pointing at the bridge;
  - every model setting set to that model;
  - **`CLAUDE_CODE_MAX_CONTEXT_TOKENS`** set to the model's real context, which is what makes Claude Code auto-compact before it overflows. (The `--autocompact` flag and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` only accept 100k–1M.)
  - `CLAUDE_CODE_MAX_OUTPUT_TOKENS` set to 32768 with a 192k+ context (Qwen4 in Basalt, 262k), else 16384.

**Web access.**
- **WebFetch** reads a page at an address (it asks before each new site). Bash can also use `curl`, `git clone` and `gh`.
- **WebSearch** normally runs on Anthropic's servers: Claude Code sends a small request carrying Anthropic's `web_search` server tool, which a local model server can't run. The bridge answers those requests itself with [Exa](https://exa.ai), in the same format, so the model gets titles, addresses and excerpts from each page, then reads the useful ones with WebFetch.
- **Setup:** create an Exa account, copy an API key, put it in `bridge/config.json` as `"exaApiKey": "…"` and restart the bridge. The key stays on the PC: other computers running `claude-local` search through the bridge and need nothing extra. Without a key, searches fail at once with a message saying what to add.
- **Cost:** Exa's free balance is $10 a month. With the defaults (`"webSearchType": "auto"`, 8 results, 1,500-character excerpts) a search costs about $0.007, so roughly 1,400 searches a month; `"lite"` costs about $0.004. The bridge window logs each search with its cost.
- **Other services:** `"webSearchProvider"` picks the service. `exa` is the only one so far; others can be added to `searchProviders` in `bridge/server.js`.
- **Reddit:** Exa has no Reddit threads, and Reddit doesn't let programs open its pages. With a [Brave Search](https://brave.com/search/api/) key, the bridge searches Reddit through Brave (`bridge/reddit.js`), which gives back passages from the threads. It works in chats, in Codepad and with `claude-local`.
  - **Every search** brings the three best threads (about 10,000 characters) after Exa's results, unless it's limited to another site. `"redditThreads"` sets how many; 0 turns this off. If Brave doesn't answer within 4 seconds, the search goes on without them.
  - **More of Reddit** (up to about 20 threads): only Reddit when the model limits the search to `reddit.com` (or `reddit.com/r/name`), and both services when the words mention Reddit or a subreddit. Without a Brave key everything goes to Exa.
  - **Setup:** subscribe to Brave's Search plan, create a key, and run `node bridge/brave-key.js`. It asks for the key without showing it, tries it with one search and saves it as `"braveApiKey"` in `bridge/config.json`. Then restart the bridge.
  - **Cost:** $5 per 1,000 searches, with $5 of free credit a month (December 2026). A monthly limit can be set in Brave's dashboard. When it's reached, searches go on with Exa alone, and one that asked for Reddit is told why there is none.
  - **Links to threads:** Reddit pages are refused at once in chats and Codepad, and the model is told to search for the thread's title instead. Without that, a model loses minutes on other ways in, which Reddit blocks too. A short link (`/s/...`) has no title, so there the model asks for it, or for the text.
  - `"redditTokens"` (8192) is about how much text a search for Reddit brings, at most 32768.

**Room to work.** Sessions compact at the real context minus the reply cap (32,768 at a 192k+ context, else 16,384) minus a reserve (8,000 or 3,000). That is about **680.1k** with both Qwen4 and Nano (721k). Codepad steps can be longer, 65,536 at a 384k+ context, without compacting earlier: when one no longer fits, Basalt refuses it with the exact sizes, and the bridge asks again for what does fit, never less than 32,768 (`stepThatFits` in `bridge/server.js`). A compaction's summary is such a step too (checked in Claude Code 2.1.291). The `claude-local` launchers stay at 32,768 from 192k up (`--max-output` changes it). Claude Code itself compacts at its *declared* context minus 13,000 minus the reply cap, but it counts at most 20,000 of the cap, so the launchers and `host/claude-remote.mjs` work the declared context back from the point we want. Until 2026-12-25 they didn't allow for that limit: compaction was due at 501k, after requests had stopped fitting at 491.5k, and a session failed with "request exceeds the context window". If a request still doesn't fit, the bridge rewrites Basalt's error into Anthropic's wording (`contextOverflow` in `bridge/server.js`), and Claude Code asks for a shorter reply or compacts by itself.

**Token counts are checked.** Some servers report the whole prompt as `input_tokens` and repeat the part they reused from their cache as `cache_read_input_tokens`. Claude Code adds them up, so it would see a session at nearly twice its size and compact far too early. The bridge subtracts the reused part when a server does that (`fixAnthropicUsage` in `bridge/server.js`).

The reply cap covers thinking too. At 8,192 a long think, for example while weighing several pages of web search results, could hit it ("API Error: Claude's response exceeded the 8192 output token maximum"), so the default became 16,384. Since 2026-12-08 sessions on a 192k+ context (Qwen4 in Basalt) got 32,768, and since 2027-01-01 Codepad sessions on a 384k+ context (Qwen4 and Nano) get 65,536, because long thinking at the highest level can need more (Basalt spends at most three quarters of the cap on thinking). Claude Code takes up to 128,000 for a model it doesn't know. Measured earlier with a 55.3k context:

| Reply cap | Free for work | Compacts at about |
|---|---|---|
| 32,000 (Claude Code's default) | 17.3k | 22k |
| **16,384 (launcher default)** | about 21k | about 26k |
| 8,192 | 29.2k | 34k, but long thinking can hit the cap |
| 4,096 | 33.3k | 38k, but long thinking may get cut off |

**Tested:**
- **Windows:** Claude Code found and fixed two bugs in a small Python project and ran its tests, in 29 seconds.
- **macOS script:** run through the public address from another shell, it answered a question about the code.

**Limits:**
- **Smaller context:** Claude Code needs about 32k or more to be useful, and the launcher warns below that.
- **Reliability:** Claude Code is built for Claude, so expect the local model to be less reliable on long, multi-step tasks.
- **Harmless messages:** Claude Code may print `unrecognized_model` and a note about auto-mode billing because requests go through a gateway. Both can be ignored.

**Security:** commands and file edits happen on the computer where you run `claude-local`, with Claude Code's usual permission prompts. The bridge only lends that computer the model. Anyone with your token can use the model through `/v1/messages`, but can't run anything on your PC.

### Codepad access

**Settings → Codepad access** (only the owner sees it) sets what each other person can reach on the PC. Changes apply right away; giving someone less stops a session of theirs that's working. Kept in `bridge/people.json` (not in git).

| Access | What it allows |
|---|---|
| **Full access** | Every project and connected computer, like the owner. Files outside a session's folder ask for approval first. |
| **Own projects only** (everyone new) | Codepad on this PC, in projects they made. Everything else on the PC is refused, also in Auto mode. |
| **No Codepad** | Ordinary chats only. |

For the last two, projects they didn't make don't exist: not in the menu, not in chats, not by asking for them by name. They also have general notes (CLAUDE.md) of their own instead of the global one, can't see or connect other computers, and get a 403 for this setting. To give someone a project that exists already, add its name to their `"projects"` in `bridge/people.json` and restart the bridge.

**How a session with "Own projects only" is kept in its folder** (`limitedTo` in `host/claude-remote.mjs`):
- **Every tool call is checked before it runs**, whatever the approval mode, and refused with a reason the model can act on. File tools: the path, with links followed. Commands (`host/folder-guard.mjs`): every path in them, read the way the shell does: quotes, variables, `cd`, `$(…)`, redirections, here-documents, `/c/…`, `C:\…`, `..`, links. Also code on the command line (`python -c`, `node -e`, `powershell`, `cmd /c`) and scripts in the folder that a command runs.
- **A home and a temp folder of their own** (`Projects\.guests\<id>\home`) take the place of yours: `~`, `$TEMP`, `%USERPROFILE%`, `~/Downloads`. Your keys, tokens and saved logins aren't passed on (`git push` with your GitHub login doesn't work). `/tmp` is refused, because Git's shell has one for the whole PC.
- **Also refused:** programs that act on the whole PC or its saved passwords (`shutdown`, `reg`, `schtasks`, `net`, `cmdkey`, …), `taskkill /IM` for programs that aren't in the folder, and starting another assistant (`claude`, `note`, …), which would have no limits.
- **Settings files in the folder don't count** (`.claude/settings.json` could allow things or run hooks).

**False alarms.** Programs aren't blocked, only where they reach: `python app.py`, `node`, `npm install`, `git`, tests, local servers, downloads and checking them all work. Python packages need a virtual environment (`python -m venv .venv`), so guests don't install into the PC's own Python. What gets refused although it's harmless: a program that isn't on `PATH`, called by its full path (`C:\Users\…\ninja.exe`), `/tmp`, and looking in the PC's real Downloads. Checked with 1,156 commands from real sessions: 102 refused, all of which do reach outside the folder or act on the whole PC (14 only to call a build tool in the user folder), and 20 more for using `/tmp`.

**What it can't do.** It reads what a command says. A program that puts a path together while running can still open it, so this stops a model's mistakes and plain attempts, not someone determined to get out. Only give access to people you'd trust with that. A wall for the rest would be a separate Windows account for these sessions.

**Tokens.** Every session, also yours, has a token of its own that only reaches the model and only while the session exists. Before, a command could print the owner's.

## Claude Code from the website

The website calls these sessions **Codepad**; underneath, they are Claude Code. The **Codepad** button starts one on one of your computers. Your local model does the work, and you watch and steer it from the website, on any device. It's like Claude Code's own Remote Control, which only works with Anthropic's servers.

- **How it runs:** a small program, `claude-remote`, runs Claude Code on that computer through the Claude Agent SDK. It connects **out** to your PC's bridge (through the Funnel address), so nothing needs to be opened on that computer. The PC starts its own copy with the bridge, for the folders in `Documents\Projects`.
- **Projects:** on the PC, a session in a project folder belongs to that project.
  - It's listed with the project's chats, tagged **Codepad**.
  - The header shows its folder instead of the project menu, and the **Project notes** button opens that project's file.
  - Claude Code reads the project's CLAUDE.md and the global one. If the project has none, a starter CLAUDE.md is created when the session starts, for Claude Code to fill in when you ask.
  - In the dialog, the selected project's folder is picked for you, and **+ New project…** creates one (folder plus starter CLAUDE.md).
  - Sessions in other folders, or on other computers, are listed under **Codepad sessions**.
- **Approvals:** each session has one of three modes, picked when you start it:
  - **Ask before every file change and command** (default): each one shows a card with **Allow**, **Allow for this session** or **Deny**.
  - **Allow file changes; ask before commands.**
  - **Allow file changes and commands (no approvals):** it works on its own. Use it in folders you don't mind it changing.
  - **Allow for this session** covers every later request of the same kind: all commands, or all file changes (the button says which). It lasts as long as the session, including after a model switch or a restart, and ends when you pick a permission mode. The rules Claude Code itself suggests aren't used, because they match only the exact same command.
  - In every mode, web searches and page reads never ask, reading files in the folder never asks, and changing a file outside the session's folder always asks.
  - Commands that name a path outside the folder ask too, but that check can't be complete: `cd .. && …` or a program the command starts can still reach outside once commands are allowed.
- **Attachments:** the paperclip (or paste or drag) takes images, videos and any other file, up to 10 MB each and 25 MB per message. Images and video frames go to the model directly. Other files are saved in the session's folder under `uploads/` (never overwriting) and Claude Code is told where they are.
- **Context meter:** shows how much of the context the session's last model call used. Right after a compaction it shows an estimate (`~`): Claude Code's count of what's left plus the system prompt and tools, which that count leaves out. The next call replaces it with the exact size. Claude Code compacts the session by itself one reply cap plus a reserve before the end: ~41k with Qwen4 and Nano (at ~680.1k of 721k). `CLAUDE_REMOTE_RESERVE_TOKENS` sets the reserve (default 8000 with a 192k+ context, else 3000). Lowering the reserve compacts later, but risks a turn overflowing the real context, which Basalt refuses.
- **Keeps working:** the session continues while the page is closed. The chat list shows an orange dot while it waits for you.
- **Stop and resume:** **Stop** interrupts it. If that computer or the bridge restarts, the next message resumes the same session with its memory.
- **Tools:** sessions get Read, Edit, Write, Bash, Grep, Glob, WebFetch and WebSearch, and the ones below, with the same model settings as `claude-local`. The list is `TOOLS` in `host/claude-remote.mjs`. Left out: subagents, schedules, worktrees, skills, workflows, notebooks and the PowerShell tool (2.4k tokens by itself, and Bash runs PowerShell too).
- **Questions** (`AskUserQuestion`): a card with choices to pick, up to four questions at a time. What you type in the message box while one is open answers it too, and **Skip** tells the model to decide itself. It asks in every approval mode.
- **Plans** (`ExitPlanMode`): in Plan mode the finished plan comes as a card: **Approve** (it then asks before each change and command), **Approve and allow file changes**, or **Ask for changes**, which keeps it in Plan mode. For guests the plan file is in the project, under `.claude/plans/`.
- **Checklist** (`TaskCreate`, `TaskUpdate`, `TaskList`, `TaskGet`): what it set itself to do, as one card in the reply that follows the work and folds when it's done (`bridge/checklist.js`). The list is kept outside the conversation, so it survives compacting; what's still open comes back in a later reply, and a step finished there is ticked off on the earlier cards too. A reply that ends with steps of its own still open is asked about them once (the `Stop` hook in `host/claude-remote.mjs`): finish them, tick them off, or leave them open and say why.
- **Background commands** can be stopped by the model itself (`TaskStop`), instead of ending every program with that name.
- **Documents** (`read_document`): PDF and Office files in the folder are read as text through `reader/`, long ones in parts of 40,000 characters. Like Read, it asks only outside the folder.
- **Pictures** (`find_pictures`): up to six pictures of something from the web, through Brave's image search (`bridge/pictures.js`), so the model sees how a character, product or place really looks before it draws it. It uses the same Brave key as the Reddit searches ($5 per 1,000 searches), with strict safe search, and only loads the small copies that Brave serves. Without a key the tool isn't there. Pictures need a version of the model with vision, so with Nano the bridge loads that one.
- **A browser** (`@playwright/mcp`, Microsoft's [Playwright MCP](https://github.com/microsoft/playwright-mcp)): the model can open the pages it makes, click, type, read errors and take screenshots, which you see by opening the step. It's the Chrome or Edge on that computer, without a window and with an empty profile, so none of your logins. It asks the first time; **Allow the browser this session** covers the rest. It needs about 0.6 GB while it's open. Adds about 2,500 tokens of tool descriptions. **Not for people with limited access**: a page can reach whatever this PC can, and Playwright says itself that it's no security boundary. The tool that runs code outside the page is left out (`LEFT_OUT` in `host/browser.mjs`).
  - `host/browser.mjs` sits between the model and Playwright. The browser starts with the first page and ends after 5 minutes without use. A file in the folder opens by its path, without a web server (it's served on 127.0.0.1, only from that folder). What's on the page and its console errors come with opening it. A server that is still starting is waited for (6 seconds). A page that hangs ends the browser, and the model is told why.
- **Unused sessions are closed** after 30 minutes (each holds about 400 MB). The next message resumes one within a second or two, with the conversation the model has already read. Not while a command it started, such as a web server, is still running, or while a question waits for you.
- **Plan mode asks you**, not the model, before a command: Claude Code would otherwise let the model judge that itself (`useAutoModeDuringPlan`).

**Set up the PC** (once): `npm install --omit=optional` in the `host` folder, then restart the bridge. New project folders show up in the Codepad dialog within a few seconds. The bridge window shows `Claude Code host "<name>" connected`. To turn it off, set `"codeHost": false` in `bridge/config.json`; `"codeHostName"` changes the name shown.

**Add another computer.** It needs [Node.js](https://nodejs.org) 18.14+, Claude Code, and `claude-local` set up once (that saves the bridge address and token). Then run `claude-remote` in the folder you want to allow:
- **Windows:** copy `cli\claude-remote.ps1` and `cli\claude-remote.cmd` next to `claude-local` (e.g. `%USERPROFILE%\.local\bin`).
- **macOS / Linux:**
  ```bash
  curl -fsSL https://raw.githubusercontent.com/wesleyhuhuhu/Notepad/main/cli/claude-remote.sh -o ~/bin/claude-remote && chmod +x ~/bin/claude-remote
  ```

The first run downloads `claude-remote.mjs` and installs the SDK (skipping the SDK's own copy of Claude Code: your installed `claude` is used). It stays running until you close it.

| Option | What it does |
|---|---|
| `--root <folder>` | A folder sessions may work in (repeat for more). Default: the current folder. The website offers each root and the folders directly inside it (not cache or build folders like `__pycache__` or `node_modules`), and the list updates within seconds when you add a folder. Anything else is refused. |
| `--name <name>` | How the computer appears on the website. Default: its computer name. |
| `--update` | Download the latest `claude-remote` first. |
| `--bridge <url>`, `--token <token>` | Use these instead of claude-local's saved ones. |

Measured with the PC's own host: a "create a file and run it" task took about 45 s including two approvals.

**Side questions** get a quick answer without interrupting what's running: type the question and press the arrow button beside Stop (**Ask aside**), or send `/btw <question>` at any time. It works in chats and Codepad sessions (not in sessions started in a Note terminal), and the answer appears in its own dashed card.
- **What it knows:** the conversation so far, including the reply being written. It answers from that alone: no tools, and it says so if it would need one.
- **It stays out of the conversation:** the model never sees the card again, and Rewind takes cards after that message along. One side question at a time per chat; the × removes a card.
- **Speed:** Qwen4 answers beside the running reply (`"max-running": 2` in Basalt's config, which the bridge reads): 0.8-0.9 s in a chat and 3.4 s in the middle of a Codepad task. The main reply slows to about 50 tok/s for that moment. Nano does one thing at a time, so there the question waits for the current step: 8-21 s in a test. Its second slot would have to read the whole conversation again (37 s at 55k tokens), so it's left at one.
- **How:** `POST /api/chats/<id>/aside` with `{ question }` or `{ dismiss: id }`. Chats are answered by the bridge (`asideCore` in `bridge/server.js`), Codepad sessions by the SDK's `askSideQuestion`, which isn't documented, so check it after updating the SDK.

## Replies and images

The model and its settings are in Basalt's config (next section).

**Loop breaker (`bridge/loops.js`):** the bridge watches the thinking and text of every streamed reply: Claude Code, website chats and Note. When the text ends in the same passage repeated back to back at least 3 times (and at least 600 characters), it stops the reply. The connection to the model closes, which stops the generation, and the reply ends normally with a note: *The model started repeating itself, so the bridge stopped this reply. Say "continue" to pick up from here.* The log says `stopped a loop`.
- Only back-to-back copies count, so repetitive code (the same block with different lines between) and lists of numbers are left alone. Run over 14,855 real files (549 million characters: this repo, Note's source, the projects folder), it flagged 5, all genuinely the same line over and over (log dumps, a generated data table).
- A loop that changes a number each time ("Step 5…", "Step 6…") isn't caught; tool-call arguments (file contents being written) aren't checked.

The bridge shrinks bigger images to 1600 px on the long side before they reach the model (`bridge/images.js`, using Windows' own image library). The website already sends them at 1280 px or less.

## The main models in Basalt (Qwen4-35B-A3B and Mistral 5 Nano)

[Basalt](https://github.com/jesdga95/basalt) is an inference engine for NVIDIA Blackwell cards (RTX 50 series). It keeps the experts of a mixture-of-experts model that don't fit in VRAM in system RAM, and serves the OpenAI and Anthropic APIs itself. The default model is **Qwen4-35B-A3B Unbound**, an uncensored version of Qwen4 (`"model": "qwen4-35b-a3b-unbound"` and the `"basalt"` block in `config.json`; see `config.example.json`). The bridge code is `bridge/basalt.js`.

**Files (outside this repo):**
- `C:\basalt\basalt-v0.11.0-windows-x64\` (since 2026-12-25; 0.7.2 is kept beside it for going back): the release archive, with a `.venv` holding its Python packages and NVIDIA's CUDA 13 runtime and cuBLAS (`pip install nvidia-cuda-runtime==13.* nvidia-cublas==13.*`).
- `C:\basalt\models\Qwen4-35B-A3B-Unbound-NVFP4.basalt` (34.4 GB, from `nokeepai/Qwen4-35B-A3B-Unbound-Basalt`).
- `C:\basalt\models\NemoChonk-Nano-95B-A7B-Heretic-MXFP4.basalt` (59.2 GB, from `L3Digital/NemoChonk-Nano-95B-A7B-Heretic-Basalt`).
- `C:\basalt\basalt_config.json`: each model's alias (must match `"id"` and `"models"` in the bridge config) and settings. Qwen4: `"kv": "nvfp4"`, 720,896 context, `"vision": "dynamic"`, `"max-running": 2` (for side questions). Nano (several entries, some with images): `"kv": "fp8"`, 720,896 context, `"vision": "off"` (`"dynamic"` for the ones with images). The earlier 262k int8 setup is saved beside it as `basalt_config.262k-int8.json`.
- `C:\basalt\start-basalt.ps1` runs it by hand (stop the bridge first). The bridge doesn't use it.

**How the bridge runs it:** the bridge starts `basalt.exe serve` itself (log: `bridge/logs/basalt.log`) and sends requests for its models to it on port 8090. A model name the bridge does not know, such as one that has been deleted, gets the model in use.
- **One model for everything (since 2026-12-27):** Basalt holds one model at a time, so chats and Codepad sessions don't have one each. They all use the model in use: the one picked last, on any device and by anyone. Picking one in the menu loads it right away (`POST /api/model`). It is remembered in `bridge/model-in-use.json` and loaded again after a restart; `"model"` in `config.json` only matters the very first time. The secondary model has its own GPU, so a session or a device's chats can stay on it.
- a reply that is running when the model is switched finishes first. A Codepad task goes on with the new model from its next step instead of loading the old one back, unless its conversation is too long for the new one: then it stays on its own, and the session says so. Claude Code in a terminal keeps the model it asks for, which is then the one in use;
- the chip at the top of the website shows the model in use (green once it's loaded). Click or tap it for a menu of every model, with its context size and whether it's loaded; `/model` alone opens the same menu;
- switches are shown as they happen: a line in the session says which model it was switched to, and while a model loads, the status at the top and the line above the message box say **Loading <model>…**;
- a conversation too long for the new model (its context minus the room kept for compacting) is compacted on the current model before the switch, in Claude Code sessions and ordinary chats alike. The menu says so beforehand, and if compacting fails or is stopped the model stays as it was. It works even when the new model isn't loaded: the bridge remembers each model's context from the last time it was loaded (`bridge/model-contexts.json`);
- while Qwen4 is the one in use, the bridge starts Basalt again if it stops. Basalt left running by an earlier bridge is reused.

**Mistral 5 Nano Heretic** (95B, 7B active; an uncensored version of Mistral 5 Nano) is a second Basalt model, `mistral-5-nano-heretic`: type `/model mistral`, or pick it in the menu. Basalt holds one model at a time, so the bridge unloads the old one, waits 8 s for Windows to hand its RAM back, then loads the new one (45-75 s to Nano, 35-40 s back). A reply that is still running finishes first.
- **Speed through the bridge:** 92-120 tok/s; a 94k-token prompt is read in 16 s.
- **720k context (raised from 262k on 2026-12-26, by way of 524k):** Basalt's recommended size is 262k; the model goes up to 1M. The context is on the card (1.6 GB at 262k, about 4.4 GB at 720k when full). Measured through the bridge, one run each, 10 codes hidden in each document:

  | | 262k | 524k |
  |---|---|---|
  | Short replies (3) | 103 / 108 / 127 tok/s | 101 / 109 / 120 tok/s |
  | 59k-token document | 15 s to the first word, 92 tok/s, 10/10 | 15 s, 95 tok/s, 10/10 |
  | 217k-token document | 38 s, 116 tok/s, 10/10 | 38 s, 104 tok/s, 10/10 |
  | 435k-token document | too long | 80 s, 107 tok/s, 10/10 |
  | Most graphics memory used | 14.6 GB | 14.7 GB |

  The 36 GB version read a 280k-token document in 112 s and wrote at 37 tok/s, also 10/10. The setups before are saved as `basalt_config.before-nano-524k.json` (262k) and `basalt_config.before-nano-1m.json` (524k).

  **Why not 1M:** it loads, but a nearly full conversation leaves Basalt no graphics memory for its fast prompt reading, and it falls back to a very slow one (`no room for prompt buffers and staging, reading in decode windows` in its log). Codepad sessions compact at about 680k with the 720k limit, before the drop. Speeds are from about 25 s of reading, except 217k and 674k, which were read whole:

  | Conversation | Reads at |
  |---|---|
  | 217k | 5,600 tok/s |
  | 535k | 4,400 tok/s |
  | 637k | 3,500 tok/s |
  | 674k (at the 720k limit) | 2,800 tok/s: 239 s to the first word, 10/10 codes, then 54-78 tok/s |
  | 706k-740k | 2,400 tok/s |
  | 779k | 1,300 tok/s |
  | 830k | 123 tok/s (almost 2 hours) |

  At 720k, short replies ran at 95 / 100 / 111 tok/s, the least free RAM was 4.9 GB, and the 36 GB version read a 674k document at about 1,900 tok/s (not read whole). Not tested with a game open.
- **It needs nearly all the RAM:** about 48 GB for itself, so about 55 GB free as Windows counts it. The step is sharp: with every expert in RAM, Basalt fills the rest of the card with copies of the busiest ones (110-120 tok/s). Just short of that it drops the copies (about 60), and with less still, part of it stays on the SSD (`experts on SSD` in `basalt.log`, 26-45). The image encoder takes about 3 GB more, so images are only loaded when needed:
- **Images (since 2026-12-26):** there is one Nano in the menu. A request with a picture in it (new, earlier in the conversation, in a tool result, or in a chat being compacted) loads Nano with images first, which takes 45-60 s, plus reading the conversation again. It's the same model file with `"vision": "dynamic"`, so it takes no extra disk space.
  - **Memory:** it runs in SSDamn (see below) with a limit, set by `"imageSettings"`: at most 48 GB in all (41 GB of experts), and the biggest of 41, 37, 34, 28 and 20 GB that leaves about 5 GB free (4 GB in a very long conversation). If SSDamn doesn't work, Basalt's 28 GB and 20 GB versions with images are used.

    | With images | Writing | Free RAM left |
    |---|---|---|
    | 41 GB limit | 44-52 tok/s | 3-4 GB of the 51-54 GB that were free |
    | 34 GB limit | 39-44 tok/s | 10 GB |
    | 41 GB limit, picture in a 499k-token conversation | 43-45 tok/s, read in 174 s, 3 of 3 codes and the picture right | 4 GB |

  - **Back to full speed:** it answers text too, so chats with and without pictures can go on side by side. The full Nano comes back 5 minutes (`"imagesMinutes"`) after the last request with pictures in its conversation: right after the reply that runs then, before any that wait in line, or at once if none runs. The next message in the chat with pictures loads this version again (about a minute).
  - Beside a game Nano has images on all the time: that costs 2 GB there and no speed.
- **Making room:** Basalt only takes RAM that is already free, and apps such as Chrome hold more than they need while there is plenty. So when less than `"freeRamGB"` (in the `"basalt"` block) is free, the bridge first runs `bridge/squeeze-ram.ps1`: other apps' idle memory goes to Windows' compressed store or the page file. Nothing is closed. The PC is short of RAM for up to about 25 s meanwhile, so the heavy part is skipped while CS2 runs. The bridge log says `made room for mistral-5-nano-heretic: 50.6 -> 55.3 GB`.
- **Beside a game (since 2026-12-26):** the full model leaves too little RAM: with CS2 open, free RAM fell under the 2 GB where Basalt refuses requests (`RAM low`). So while CS2 runs, the bridge loads the same model with a limit on the RAM its experts take; the rest is read from the SSD.
  - **What happens:** CS2 starts (noticed within about 5 s) → a running reply finishes → Nano is unloaded, which frees about 48 GB → it loads again with a 28 GB limit (about 60 s), in SSDamn (next point). It stays that way until 5 minutes after CS2 closed, then the full model comes back: right after the reply that runs then, before any that wait in line, or at once if none runs. While a conversation with pictures is in use, the biggest setting with images that fits comes back instead. Closing and reopening the game within the 5 minutes reloads nothing. Qwen4 is left alone: about 26 GB stayed free with it and CS2.
  - **SSDamn (since 2026-12-26):** [SSDamn](https://github.com/selimsengil/ssdamn) is a build of Basalt that is faster when part of a model stays on the SSD (`"low-ram": true`). Version 0.1.0 is in `C:\ssdamn`, with its own config, `ssdamn_config.json`. It runs Nano beside a game; Qwen4 and the full Nano stay in Basalt, because this build doesn't have Qwen4 and Basalt is faster once all of Nano fits. The bridge runs one of the two at a time, on the same port.

    | Beside CS2 | Basalt, 28 GB | SSDamn, 28 GB |
    |---|---|---|
    | Writing, short conversation | 26-38 tok/s | 27-29 tok/s |
    | Writing at 250k-280k tokens | 10-14 tok/s | 28-29 tok/s |
    | Wait when a step adds ~1,000 tokens | 40-50 s | 6 s |
    | Reading about 270k tokens again | 280 s | 80 s |
    | Free RAM at the lowest | 1.9 GB (36 GB limit) | 12.7 GB |

    With 6 GB held as a stand-in for the game instead, the same questions gave 20-26 tok/s in Basalt and 34-42 in SSDamn (42-47 with a 36 GB limit). Basalt's long waits come from copying in every expert that isn't on the card, the SSD's included, whenever more than 320 new tokens are read.
  - **If SSDamn doesn't work:** when it is missing, doesn't start, stops, or can't load Nano, the bridge uses Basalt's low-memory settings below until the game is over, then gives it another chance. To do without it, take the entries with `"engine": "ssdamn"` out of `"lowMemory"`.
  - **Never in the middle of a reply:** every request to Basalt goes through one gate (`send` in `bridge/basalt.js`). The line of waiting requests is there too, not in Basalt, which gets only as many as it answers at a time. A swap waits for running replies, goes before the requests in line, and these keep their places.
  - **CS2 starts during a long reply:** the full model and the game share the RAM until the reply ends. The bridge asks other apps to give back RAM they aren't using (at once, then at most once a minute while under 3 GB is free), and the full Nano has `"ram-reserve-mib": 1024` in Basalt's config, so Basalt stops a reply under 1 GB free instead of 2 GB. Measured with a 24,310-token reply (3 min 54 s), CS2 in its menu and another 3 GB taken for 90 s: the reply finished whole and free RAM never fell below 3.2 GB. A message sent meanwhile was answered after the swap. An error is still possible if the game and other apps take more than that.
  - **If RAM is still short:** with less than 39 GB free before loading it takes the 20 GB limit (in Basalt: 36 GB if 48 GB are free, then 28, then 20). The same if a limit doesn't load, or Basalt stops a request for lack of RAM; the request is asked again if nothing of the reply was sent yet. Running short without CS2 (another big program) also switches to low memory, for at least 5 minutes and until nobody has used it for a minute. In a session that keeps going, full Nano comes back between two steps after 15 minutes (`"backAfterShortMinutes"` in the `"basalt"` block), if about 46 GB would be free (`"freeRamGB"` less 9, as the estimate comes out low). Nano then reads the conversation again, so if RAM runs short again within 30 minutes of that, the wait doubles, up to 2 hours.
  - **Speed in Basalt:** 36 GB: 39-43 tok/s (29-43 with CS2 in a deathmatch), 28 GB: 26-38, 20 GB: 27-37. A 13k-token prompt takes 19-25 s, a 44k one about 35 s. Tested with CS2, Chrome and Discord open for 25 minutes: no stopped requests, 1.9 GB free at the lowest.
  - **Settings:** `"gaming"` in `config.json` (`"processes"`: add other games' .exe names; `"backAfterMinutes"`) and `"lowMemory"` in the `"basalt"` block, whose ids are entries in Basalt's config (or in that of the `"engine"` they name) with a `resident-budget-gib`. The code is `bridge/gaming.js`. The model menu says when and why Nano is slower.
- **Processor:** the 5700X3D works out about 40% of the experts itself. Basalt uses one worker per core minus one, plus a coordinating thread, so Nano alone takes about 56% of the CPU while it writes (almost none while idle). `"pool-workers"` in a model's entry in Basalt's config changes that. Measured 2026-12-26 with no game open:

  | Workers | Full: CPU | Full: speed | 36 GB: CPU | 36 GB: speed |
  |---|---|---|---|---|
  | 7 (default) | 56% | 109 tok/s | 52% | 40 tok/s |
  | 4 | 37% | 103 tok/s | 35% | 37 tok/s |
  | 3 | 31% | 100 tok/s | 30% | 36 tok/s |
  | 2 | 25% | 85 tok/s | 24% | 33 tok/s |

  The low-memory versions used beside a game have `"pool-workers": 3`, which leaves the game about half the cores; the full Nano keeps the default. Reading a 12k prompt took the same time at every count. Basalt has no `no-pool` for this model.
- **One crash (2026-12-25, 11:03 PM):** `illegal memory access` while reading a 140k-token prompt, with NVIDIA driver errors 13 and 153 in the Windows log. It matches a known bug in Basalt 0.11.0 ([issue 4627](https://github.com/jesdga95/basalt/issues/4627)); the likely fix (PR 4180) is merged but not in a release yet. Basalt restarts itself. 24 more prompts of 143k tokens ran clean.

**Unbound against the original Qwen4 (2026-12-25).** Same tests, same settings. The differences are within chance, so Unbound replaced the original:

| | Original | Unbound |
|---|---|---|
| Picking the right tool | 37/37 | 37/37 |
| Small bug-fixing jobs | 24/24 | 24/24 |
| Facts hidden in a 150k-token document | 2/2 questions | 2/2 (also at 379k tokens) |
| Reading an image | 1/1 | 1/1 |
| HumanEval (Python) | 157/164 | 160/164 |
| MMLU-Pro (150 questions) | 131 | 131 |
| Spelling codes backwards | 36/40 | 37/40 |
| Conversation / prose / structured, tok/s (mean of 2) | 345 / 289 / 799 | 349 / 281 / 816 |
| Prompt 16k / 64k, tok/s | 8,480 / 12,226 | 8,515 / 12,185 |

**Nano Heretic against the original Nano (2026-12-25).** It replaced the original too:

| | Original | Heretic |
|---|---|---|
| Picking the right tool | 33/37 | 34/37 |
| Small bug-fixing jobs | 24/24 | 24/24 |
| Facts hidden in a 140k-token document | 2/2 questions | 2/2 (one after the crash above) |
| HumanEval (Python) | 163/164 | 161/164 (the two extra misses are questions whose own example contradicts the check) |
| Conversation / prose / structured, tok/s (mean of 2) | 98 / 128 / 274 | 97 / 128 / 283 |
| Prompt 16k / 64k, tok/s | 2,278 / 4,415 | 2,288 / 4,422 |

General knowledge and refusals were not tested.

**Basalt 0.11.0 against 0.7.2 (original models, 2026-12-25, `basalt-bench --community`, mean of two runs each):**

| | Conversation | Prose | Structured | Prompt 16k / 64k |
|---|---|---|---|---|
| Qwen4, 0.7.2 | 297 | 234 | 717 | 8,530 / 12,528 |
| Qwen4, 0.11.0 | 339 | 280 | 785 | 8,467 / 12,226 |
| Mistral 5 Nano, 0.11.0 (one run) | 102 | 133 | 304 | 2,195 / 4,446 |

**Measured on this PC (2026-12-08, 0.7.2; decoding was slower that day than in the 0.7.2 rerun above):**
- **`basalt-bench --community`:** prompt read 7,518 tok/s (16k) and 11,860 tok/s (64k); decode 163 tok/s on conversation, 199 on prose, 652 on structured output (drafting with DFlash 2, 62–93% accepted).
- **Through the server:** 228–302 tok/s on short replies.
- **Fit:** 13.5 GB of the model on the card plus 6.1 GB of experts in RAM, peaking at 15.2 GB at 128k context.
- **Bottleneck:** the card runs at PCIe 3.0 x8 here (the 5700X3D's board), and experts that miss the GPU cache cross that link. Other 5070 Ti owners on PCIe 5.0 report about 270–325 tok/s on conversation.
- **API checks:** the reasoning puzzle, a tool call, reading an image and Claude Code's streaming format all worked.
- **262k context (raised from 131k the same day):** the KV cache is elastic: it takes GPU memory only as a conversation grows, up to 3.0 GB at 262k. GPU memory stayed at 15.2 GB throughout.
  - A 194,154-token prompt (real source code with one planted fact) was read in 14.5 s (13,631 tok/s) and the fact was found.
  - Decoding at that length ran at 77 tok/s, because the KV cache takes expert-cache room (cache hits fell from ~98% to 75%).
  - Short replies right after were back at 267–300 tok/s.
  - Claude Code compacts at about 240k.
- **524k context with an NVFP4 KV cache (since 2026-12-08, later the same day):** NVFP4 halves the KV cache, so 524k fits in about the room 262k took with int8 (3.6 GB at full length).
  - Measured with real source code and three facts planted at 10%, 50% and 90% depth. Each reply quoted all three in order, then wrote ~300 words.
  - 369k-token prompt: read in 28 s, generated at 200 tok/s. 444k-token prompt: read in 40 s, 194 tok/s (expert cache hits 91%).
  - int8 at 262k, same test at 108k tokens: 8.6 s, 207 tok/s. So NVFP4 at 444k generates as fast as int8 did at 108k; short replies stayed at 310–350 tok/s.
  - Cost: Basalt measured NVFP4 KV at KLD +0.006 and top-1 agreement −0.23 points against int8 (its quality suite, ordinary-length conversations). Not measured at very long context.
  - Reading a whole 450k conversation again after a compaction or restart takes about 40 s.
- **720k context (since 2027-01-02):** the same as Nano's; the model goes up to 1M. One run on a separate engine with the same settings, with codes hidden in a growing conversation:

  | Conversation | Writing speed | Codes found |
  |---|---|---|
  | Short | 266–340 tok/s | – |
  | 235k tokens | 291 tok/s | 4/4 |
  | 455k tokens | 294 tok/s | 7/7 |
  | 603k tokens | 207 tok/s | 9/9 |
  | 694k tokens | 193–223 tok/s | 12/12 |

  - Short replies are as fast as with the 524k limit (269–321 tok/s right before).
  - Reading all 694k took about a minute in total. A 130k conversation beside the 694k one worked, at about 60 and 100 tok/s.
  - Not measured: two nearly full conversations at once, and quality beyond finding the codes.
  - Claude Code compacts at about 680.1k. The setup before is saved as `basalt_config.before-qwen-720k.json`.

**Sampling:** Basalt uses the model's own defaults (temperature 1.0, top-p 0.95, top-k 20), which is what Qwen recommends for thinking. The loop breaker works the same way, since it reads the streamed reply.

## A second model on the other GPU

The RTX 5070 Ti runs the main models in Basalt; the RX 6800 XT (which drives the screens and games) runs a smaller model at the same time, with room left for a game.

- **What runs:** `Qwen3.8-9B-heretic-uncensored` Q4_K_M ([mradermacher's GGUF](https://huggingface.co/mradermacher/Qwen3.8-9B-heretic-uncensored-GGUF), 5.24 GB) with a 64k context, in llama.cpp's own `llama-server` (Vulkan build).
- **Where:** `amd\llama.cpp\` (the [llama.cpp release](https://github.com/ggml-org/llama.cpp/releases) `llama-bXXXXX-bin-win-vulkan-x64.zip`, unzipped) and `amd\models\`. The `amd` folder isn't in git.
- **How it starts:** the bridge starts it (hidden, port 1235, local only) and checks it every 30 s, starting it again if it stops. Restarting the bridge restarts it too (~20 s to load); one that's already running is reused. Its output goes to `bridge\logs\second-model.log`. The card is found by name (`"gpu": "6800 XT"`), so device numbering doesn't matter.
- **Loading and unloading:** three ways:
  - **Website:** **Settings** has a **Secondary model** dropdown: choosing the model loads it, **None** unloads it, and once it's on you can have it unload after 10 min, 30 min, 1 hour or 2 hours unused. Picking it in the model menu at the top loads it too.
  - **On the PC:**
    - `.\second-model.ps1` shows its state.
    - `.\second-model.ps1 off` unloads it, e.g. before a game.
    - `.\second-model.ps1 on` loads it (10–20 s).
    - `.\second-model.ps1 -Idle 30` sets auto-unload; `-Idle 0` turns it off.
  - **Unloaded by you:** it stays off, also through bridge restarts and reboots, until you load it. Messages to it get "unloaded, load it…" instead of an answer.
  - **Unloaded after being unused:** the next message to it loads it again, then answers.
  - The choice is saved in `bridge\second-model-state.json`. The bridge never unloads it in the middle of a reply.
- **Who:** you and the people in `users` in `bridge\config.json`. Someone who signs in with just a name can't load or unload it, doesn't see it in Settings or the model menu, and a request of theirs that names it anyway is answered by the model in use. They can still switch the main model.
- **Using it:**
  - **Website:** pick `qwen3.8-9b-heretic` in **Model**. Chats on the two models run at the same time; chats on the same model take turns.
  - **Note:** `note setup` (version 0.28.5 or newer) adds a second model, **Lite**; switch with `/model`. Note calls it `note-lite` and never sees the real name.
  - **Codepad sessions on the website:** pick the model in the session bar, next to the permission mode, or type `/model 9b` (picking one of Basalt's models goes back). Claude Code fixes its model and context size when it starts, so the switch restarts the session's Claude Code on the new model with your next message and resumes the same conversation. If the conversation is past the point where Claude Code would compact on the new model (its context − ~23k), it's compacted first on the current model, shown as a `/compact` turn, and the switch happens when that finishes. For the 9B that point is ~42k tokens. To know the conversation's real size, each session tags its model calls (an `x-local-llm-chat` header) and the bridge records the size of the last one. `claude-local` in a terminal keeps using the 27B.
  - It can't see images (no vision file).
- **Measured on the 6800 XT:**
  - **Q6_K vs Q4_K_M** (measured 2026-11-26 with the game closed; the same 9 checks: math, a fact, JSON, a bug, logic, working code, a tool call, a code word hidden in ~20k tokens):

    | | VRAM | Short reply | At ~20k tokens | Reading the prompt | Checks passed |
    |---|---|---|---|---|---|
    | Q6_K, 64k (before) | 9.5 GB | 60 tok/s | 47 tok/s | 793 tok/s | 8/9 |
    | **Q4_K_M, 64k (now)** | **8.1 GB** | | | | |
    | Q4_K_M, 32k | 6.5 GB | 74 tok/s | 56 tok/s | 940 tok/s | 8/9 |

    Both missed the same arithmetic question. Q4_K_M at 64k has the same weights as at 32k, so it should run at about the same speed; only the memory differs.
  - **Next to CS2:** the Q6_K didn't fit. Measured in a match: CS2 6.1 GB, the ProtonVPN app 1.7 GB, Discord 0.9 GB. Windows gave the 9B only 6.6 GB and moved the other 3.3 GB into system RAM, which the card reads over the riser's PCIe 3.0 x8 link, far slower than VRAM. Q4_K_M at 64k (8.1 GB) is still tight with all of those open. Closing the ProtonVPN window and turning off Discord's hardware acceleration frees ~2.6 GB. Check with Task Manager → Performance → the 6800 XT: "Shared GPU memory" rising means it's spilling.
  - **Freezes:** on 2026-11-26 the PC froze twice when alt-tabbing out of CS2 while the Q6_K was loaded. The screen froze but audio kept playing, and it needed a hard restart. Windows recorded GPU timeouts (LiveKernelEvent 141) and an AMD driver hang report at both times. The likely cause is the overfilled card plus an AMD driver that fails to recover. **Unload the 9B before playing** (`.\second-model.ps1 off`).
  - **While a game runs on the same card, they compete.** Measured with CS2 open: the 9B read a long prompt at only 80–130 tokens/s, and the game loses frames while the 9B works. Short replies are fine; leave long prompts for when you're not playing. Capping the game's FPS leaves more room.
- **Settings found by testing:**
  - Flash attention and a q8_0 KV cache both cut prompt reading on this card to 100–250 tokens/s at 20k+ tokens, so both are off.
  - A 256-token batch saves ~1 GB at 64k for ~7% slower prompt reading.
  - Change them with `"flashAttention"`, `"cacheTypeK"`, `"cacheTypeV"`, `"batch"`, `"context"` or extra `"args"` under `"secondModel"` in `bridge\config.json`. `"enabled": false` turns it off. The bridge needs a restart to pick up changes, and the running `llama-server` has to be stopped as well.

## Sleep when unused, wake on a message

The PC can sleep when nobody needs it and wake when someone opens the website or app, or sends a message. A sleeping PC can't receive anything itself, so a Raspberry Pi Pico W or Pico 2 W in one of its USB ports does: the website leaves a note in a small mailbox on the internet (a free [Supabase](https://supabase.com) project), and the Pico, which looks there every 3 seconds while the PC sleeps, wakes it, like a keyboard does and with a "magic packet" over the home network.

- `wake/main.py`: the program on the Pico (MicroPython). `wake/setup.ps1` puts it there.
- `wake/mailbox.sql`: the mailbox.
- `bridge/sleep.js` and `bridge/power.ps1`: decide when the PC sleeps, put it to sleep, and talk to the Pico over the cable. No Windows setting is changed.

**Setting it up**
1. Make a Supabase project (the free plan is enough) and run `wake/mailbox.sql` in its SQL editor.
2. `powershell -ExecutionPolicy Bypass -File wake\setup.ps1`, and do what it says. It asks for your Wi-Fi name and password (2.4 GHz); they go to the Pico over the cable and nowhere else. Leave the Pico plugged in.
3. In `bridge/config.json`: `"sleep": { "url": "https://....supabase.co", "key": "sb_publishable_..." }` (the project's URL and publishable key), then restart the bridge. Its log shows a line to add to `pc.names`: the SHA-256 of this PC's secret name. Add it in the SQL editor: `insert into pc.names (hash, per_hour) values ('...', 60);`
4. At home, open Settings on the website, press **Sleep now**, and open the website on your phone. Only after that has woken the PC once can you choose a time there ("After 30 min unused").

**When it sleeps:** nobody used the website, the app, the model API, the keyboard or the mouse for that long; no reply, Codepad task or model load is going; no game runs; no other program keeps the PC awake (a video, a download, Claude while it works); and the Pico answered within the last 5 minutes and reaches the mailbox. Without the Pico the PC stays awake.

**What wakes it:** opening the page or app, sending, opening a chat, starting to type, signing in. A page that is just left open doesn't.

**What the mailbox holds:** whether the PC is asleep, how many notes there were and when the last one came, and the SHA-256 of the PC's secret name. No chats, no tokens. Whoever knows the name could wake the PC (at most 60 times an hour) and see whether it's asleep, nothing else. To change it, delete `bridge/sleep-state.json`, restart the bridge and add the new line from its log.

**Good to know**
- The models are unloaded before it sleeps, because what's on a graphics card may not outlast it. After waking, the one in use loads again as soon as someone uses the PC.
- Woken by something else (Windows' own maintenance, for example), it goes back to sleep after 5 minutes.
- The PC has to be sleeping, not shut down: the bridge starts after you sign in to Windows.
- For people who sign in for the first time while it's asleep: make up a second name, add its SHA-256 with `per_hour` 4 and `trusted` false, and put the name in `DEFAULT_WAKER` in `docs/index.html`. Everyone can read it there, so it can only wake the PC, and only 4 times an hour.
- Supabase pauses free projects after a week without activity. The Pico looks in at least every 20 seconds, which should count. If it's paused anyway, the PC simply stays awake, and Settings says the Pico isn't ready.
- Why not ntfy.sh: it [takes no notes from websites](https://blog.ntfy.sh/2026/12/16/abuse-cross-site-publishing/) since December 2026.
- The Pico's light: steady means ready, blinking means no connection.
- Other remote access to the PC doesn't work while it sleeps either.

## One-time setup

### 1. Turn on Tailscale Funnel
Tailscale is already installed and signed in on this PC. Funnel has to be allowed once for your tailnet:

```powershell
tailscale funnel 8787
```

If it prints a link saying Funnel isn't enabled, open it, approve, then press Ctrl+C. (`start.ps1` runs Funnel in the background from then on.)

### 2. Put the site on GitHub Pages
1. Create a new repository on github.com (for example `local-llm`). Free accounts need it to be **public**; that's fine, because the token, config and `CLAUDE.md` are in `.gitignore` and never uploaded.
2. Push this folder:
   ```powershell
   git init
   git add .
   git commit -m "Local LLM web chat"
   git branch -M main
   git remote add origin https://github.com/<your-username>/<repo>.git
   git push -u origin main
   ```
3. On GitHub: **Settings → Pages → Build and deployment → Deploy from a branch → `main` / `/docs` → Save**. After a minute the site is at `https://<your-username>.github.io/<repo>/`.
4. Optional: put that address in `"siteUrl"` in `bridge/config.json`, and `start.ps1` will print a one-click setup link.

### 3. Lock CORS to your site (recommended)
In `bridge/config.json`, change `"allowedOrigins": ["*"]` to `["https://<your-username>.github.io"]`.

## Every day

**Automatic (set up on this PC).** The **Local LLM bridge** task starts everything when you log in to Windows. It turns on Funnel and runs the bridge hidden, which loads the model in Basalt. The task keeps the bridge going, restarting it within about 10 seconds if it ever stops. It runs on its own, so closing other apps doesn't stop it.
- **Recovers by itself:**
  - **Basalt:** the bridge checks it every 30 s and starts it again, with the model it had, if it stopped.
  - **The bridge:** the task also runs every 5 minutes. While the bridge runs, those runs are skipped; if the bridge has ended for any reason, the next one starts it again. Measured: back 40 s after a full stop.
- **Log:** `bridge\logs\bridge-<date>.log` has the bridge window's output, without the access token. Logs older than 14 days are deleted.
- **Stop it:** `.\stop-bridge.ps1`. The task's 5-minute check starts it again; to keep it off, remove the task (below).
- **Remove it:** `.\install-autostart.ps1 -Remove`. Running `.\install-autostart.ps1` sets it up again (no administrator rights needed).

**By hand:**

```powershell
.\start.ps1
```

It prints your **public bridge URL** and **access token**. Open the GitHub Pages site, click **Settings**, paste both, and **Test connection**. The browser remembers them. (If `siteUrl` is set, just open the printed one-click link instead.)

Option: `-NoFunnel` keeps it local-only. The first model is `"model"` in `bridge/config.json`; after that, the one picked last.

To stop public access entirely: `tailscale funnel --https=443 off`.

- **CLAUDE.md generation:** takes about a minute for a small project. The model reads the key files, not a whole large codebase.

## Security

- Anyone with the bridge URL **and** the token can use your model, read your chats, read the code in your project folders (through the model), create project folders, and edit CLAUDE.md files.
- With Claude Code sessions they could also **ask for commands to run** on your connected computers. Those still need an approval click on the website, but the token is what protects the website. Use a long random token and keep it private. To change it, delete `accessToken` from `bridge/config.json` and restart; a new one is generated. Then enter it again on each device and run `claude-local --setup` on other computers.
- What someone else can reach is up to **Settings → Codepad access**.
- **Anyone with the invite link can sign in, and with Codepad they can run programs on this PC**, under your Windows account. The folder check stops plain attempts to leave their folder, not someone who means to (a one-line program is enough). Only send it to people you trust, and replace it if it gets passed on.
- Sessions only work inside the folders each computer allows (`--root`), and `claude-remote` checks the folder again before starting.
- The bridge only listens on `127.0.0.1`; the internet reaches it only through Funnel.
- After 10 different wrong tokens from one address, that address is locked out for 15 minutes. A device that keeps trying an old token counts once.
- The token is saved in your browser's local storage for the site. Use **Settings** to clear it on shared computers.
