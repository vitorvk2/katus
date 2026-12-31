# Katus guide

Every feature and setting, in detail. For the short version, see the [README](../README.md).

A native macOS agent orchestrator. One always-on engine decides where each request
goes: a small local model, a larger local model, OpenRouter, Claude Code, Codex or
Antigravity (`agy`). Cheap work stays on the Mac; expensive agents only run when the
request needs them.

The repository has two parts that talk over a Unix socket:

- **Engine and CLI** (`Sources/`, Swift package): routing, agents, storage, the `katus` command.
- **App** (`App/`, SwiftUI): quick panel, voice, the main window with every job, and the routing log.

## How a request is routed

1. **Rules** (instant, no model)
   - `@claude`, `@codex`, `@agy`, `@local`, `@heavy`, `@openrouter`, `@conductor` force a destination
     (Portuguese aliases work too: `@pesado`, `@regente`, `@gemini`).
   - `#private` / `#privado` keeps the whole job on local models.
   - Inputs above `routing.gatekeeperTokenLimit` (4000 tokens) skip the gatekeeper and go to the conductor.
2. **Gatekeeper**: Gemma 4 E2B on oMLX, always loaded, returns `{destination, confidence, sensitive, title}`
   in about a second. Low confidence goes to the conductor; personal data never goes to OpenRouter.
3. **Conductor**: Claude leads requests that are long or mix several kinds of work. With the katus
   tools it delegates subtasks to other agents in parallel (`delegate`, `wait_for`, `message_agent`,
   `stop_agent`), picking the agent and the effort (haiku, sonnet or opus for Claude; reasoning effort
   for Codex) or leaving the choice to the gatekeeper. It also runs long commands in terminals it can
   read (`open_terminal`, `read_terminal`, `write_terminal`). Code agents get their own worktree
   branched from the job's, and the conductor merges their branches.

Rate limits fall back automatically: Claude → Claude via `agy`, Codex → Claude, agy → Claude, OpenRouter → local.

## Jobs and shared context

- Every invocation starts a **new job with empty context**.
- `katus -c` continues the latest job, `katus -t <id>` a specific one.
- Choosing an agent (in the app, with `--agent`, or with `@codex` and the other aliases) pins it to that
  conversation until you choose another one or **Automatic** (`--agent automatic`). Automatic routing
  and quota fallbacks do not overwrite the saved choice.
- Agent menus show only destinations enabled and usable in Settings, including the conductor following
  Claude's switch and local destinations backed by oMLX or Apple Intelligence.
  **Settings > Agents > Apple Intelligence > Block Apple Intelligence in conversations** independently disables Apple's
  replies, compaction, capsules and reply analysis. Routing, permission checks and transcription
  remain available. With oMLX also off, local destinations disappear from the pickers and routing;
  private conversations wait for a local agent instead of falling back to the cloud.
- The same agent continuing a job resumes its native session (`claude --resume`, a Codex thread, `agy --conversation`).
- A different agent receives the job **capsule**: a short living summary the local model rewrites after every turn.

## Usage

```sh
katus "resume esse email: ..."              # gatekeeper picks the destination
katus @codex "corrige o bug da paginação"   # forced destination
git diff | katus "revisa esse diff"          # piped stdin is appended
katus -c "agora escreve isso no Notion"      # continue the latest job
katus --private "analisa meus gastos"        # local models only
katus --detach "pesquisa X"                  # return now, follow later

katus jobs                   # recent jobs
katus show <id>              # capsule and timeline
katus cancel <id>
katus decisions              # routing log
katus correct <n> claude     # teach the gatekeeper (used as examples from then on)
katus status
```

Code requests run in the current git repository (or `-C <dir>`); everything else runs in
a private folder per job.

## Code jobs: worktrees and permissions

When a job's folder is inside a git repository, Claude, Codex and agy work in a **worktree of
their own** (`~/.katus/worktrees/<repo>/<job>`, branch `katus/<title>-<id>`), created from the
commit your checkout is on. Your checkout never changes until you decide:

```sh
katus changes <id> [--diff]       # what the job changed, uncommitted edits included
katus merge <id> [-m "message"]   # into the branch your checkout is on; the worktree goes away
katus pr <id>                     # push and open (or update) a pull request with gh
katus discard <id>                # delete the worktree and its branch
```

A worktree the agents left untouched is removed when the turn ends. The app does the same from
the job's inspector (Review Changes…). Turn worktrees off in Settings > Agents to let agents work
in the checkout itself.

### Permissions: agents work freely, the guard asks what matters

Agents skip their own permission prompts (Claude with `--dangerously-skip-permissions`, Codex
without a sandbox and with the `untrusted` policy, so every command comes to Katus first). `agy` runs in
its own sandbox (`--sandbox`) and does not go through the guard. For Claude and Codex, each call that
changes something goes through the **guard**:

1. Reading, editing inside the job's folder, builds, tests and local git pass at once.
2. Pushes, deploys and infrastructure, other machines, `sudo`, sending data over the network and
   changes outside the folder always go to you. Commands that run other commands (`env`, `xargs`,
   `bash -c`, `git submodule foreach`, `find -exec`) are judged by what they run, a `cd` counts
   for the paths after it, and a path the guard cannot know (`$HOME/...`) counts as outside.
3. Claude Code's own permission settings count too: what `.claude/settings.json` or
   `settings.local.json` in the job's folder (or its repository root) allows is not asked again,
   and what they or your global `~/.claude/settings.json` deny or ask about is asked. Global
   rules that allow a whole tool (`Bash`, `Edit`) are left out: they would leave nothing to guard.
4. The rest is judged by the on-device model (Apple Intelligence or Gemma, as for the gatekeeper)
   against what you asked, the project's `CLAUDE.md` and `AGENTS.md`, and the folder's rules. It can
   only let a call through or ask; refusing is always your call.

**Folder rules** belong to a folder and everything below it, and the closest folder wins: a trust
level (free, normal, careful) and rules in plain words ("never push to main"). Set them in the
job's inspector or from the terminal:

```sh
katus rules ~/work/client --level careful --notes "Emails to clients need my approval"
katus rules                                 # what is in force here
katus guard "git push origin main"          # what the guard would do, without running it
```

Requests show up in the job, on its Desk, in the quick panel and as a notification with Allow and
Deny; `katus approve <id>` (or `--all` for the rest of the job) and `katus deny <id>` answer them.

### Questions

Claude's AskUserQuestion (which skills use) and Codex's user input requests reach you as a card
with the options, and as a notification with them as buttons plus a reply field. A reply that
ends by asking you something flags the job as waiting and can be answered from the notification
too. From the terminal: `katus answer <id> "..."`. `katus tell <id> "..."` sends a message to the
agent while it works.

### Stopping

Stopping a job stops its agents and everything they started (a test runner, a dev server), and a
subtask stopped midway keeps its work on its branch, committed. Closing a terminal on the Desk
stops what runs in it. When the engine is restarted (`katus install`, logout), running jobs end
as cancelled; if it ever dies without cleaning up, the next start stops the processes it left
behind and marks those jobs as interrupted. An agent that prints nothing for `agentIdleMinutes`
while it waits neither on you nor on its subtasks is taken as stuck: it is stopped and its turn
fails saying so.

### Deleting

Delete a job from its menu, the trash button in its toolbar or ⌘⌫. It waits in Recently Deleted at
the bottom of the sidebar, where it can be restored, for 7 days; then the engine removes it for good
with its folder (a worktree's branch is kept). `katus delete <job>` and `katus restore <job>` do the same.

### Effort

Picking Claude, the conductor, Codex or agy in a composer (or in a schedule) shows an effort menu:
the agent's default, low, medium, high, extra high or max. The job keeps it for its next messages
until it is changed. Claude Code and agy take it as `--effort`, Codex per turn (max is xhigh there).
From the command line: `katus --agent claude --effort high "…"`, and `--effort` on `katus schedule add`.

### Scheduling

A schedule is a request Katus sends on its own at set times: at times of day (every day, or on the
days picked) or every few hours. Each run starts a job named after the schedule, or continues the job
of the run before, so the agent remembers what it found then. Set them up in the app (Schedules in
the sidebar), with `katus schedule add`, or by asking an agent ("every weekday at 8, summarize my
email"): Claude and Codex have `schedule_create`, `schedule_list` and `schedule_delete`.

```sh
katus schedule add --name "Resumo" --at 08:00 --days mon,tue,wed,thu,fri "Resuma meus emails"
katus schedule add --name "Monitor" --every 2h --to claude --continues "Veja se saiu versão nova do Swift"
katus schedule                 # list, with the next run of each
katus schedule run <id>        # run one now; pause, resume and remove work the same way
```

The engine checks schedules twice a minute. A run missed while the Mac slept happens once when it
wakes, and the schedule goes on from there.

### Sandbox

Scheduled runs work in Docker (Settings > Agents > Sandbox, on by default): Claude or Codex runs
in a `katus-agent` container that sees only the job's folder (read and write; the whole repository
when the folder is inside one), the job's own folder and pasted files (read only). Nothing else of
the Mac is there: no home folder, apps or Keychain. The guard and your answers work as usual, since
the agent still talks to Katus over stdin and stdout. Docker Desktop is opened when it is closed,
and given two minutes; the first run builds the image, which takes a few minutes.

Agents in the container reach Katus's own tools (memory, earlier jobs, schedules) over the bridge:
a port on the Mac's loopback (47821 by default, in Settings), which containers reach at
`host.docker.internal`. Each run gets a token that opens it to its own job only, and only while it
runs; the tools that open terminals or delegate stay outside.

Every agent works on a schedule. Claude, Codex and agy run in the container; the conductor too,
delegating to agents that also run there (terminals, which open on the Mac, are refused to it). The
local models, OpenRouter and Apple Intelligence write text only, so they run as usual, and a private
schedule stays on the Mac with them.

Logins in the container: Claude uses your subscription through a token, set with
`katus sandbox login` (it runs `claude setup-token` and keeps the token in secrets.json). agy logs in
once with `katus sandbox login agy`, which opens it in the container. Codex uses your login, copied
once. The container's home folder (sessions, logins) lives in
`~/Library/Application Support/Katus/sandbox/home`; `katus sandbox build` rebuilds the image with the
latest CLIs.

### Compacting

A long conversation can be folded into a summary: type `/compact` in its composer (or
`/compact <what to focus on>`), or run `katus compact <job>`. An enabled summarizer writes the summary from the
conversation (Claude, then Codex, then an on-device model; a private job stays on this Mac); the agents' own sessions are dropped and the next
message starts a fresh one from the summary. The timeline shows where it was compacted and opens
from there; earlier messages are a click away.

Claude, Codex and agy also compact their own context when it fills up, inside the same session;
the timeline marks it and the activity line says so while it runs. When an agent runs out of
context anyway ("Prompt is too long"), Katus compacts the conversation itself and tries the
request again once, from the summary.

## Telegram

The engine can receive and send **text and files** through a Telegram bot, even with the app closed.
It accepts exactly one numeric account ID, only in that account's private chat: the sender ID and
chat ID must both match, and bot senders, groups, channel posts and other users are silently ignored.
Photos, documents, videos, video notes, animations, stickers, audio and voice notes are accepted.
Other message types (such as contacts and locations) get an explanatory notice. The bot token stays in `secrets.json` (0600), never in the
repository or IPC settings responses.

Incoming files are downloaded only after checking the owner, with a **20 MB per-file** limit.
The original filename and caption are kept; photos use the largest available size. Albums wait for
one quiet second and arrive as one turn. Media captions are never executed as channel commands.
Files remain in the job's `telegram/incoming` folder and appear as attachments in the app, using
the same CLI-agent attachment flow as files added in the composer. Interpretation depends on the
chosen agent's tools and supported formats; the channel does not claim to inspect file contents itself.

Voice notes and audio of up to **10 minutes** are converted by `ffmpeg` to 16 kHz mono WAV and passed
to the existing transcription service. Install `ffmpeg` on the Mac if it is missing (`brew install ffmpeg`).
The transcript accompanies the original file. If conversion/transcription is unavailable, or the audio
is longer, the original still reaches the agent with an explanatory note. Blocking Apple conversations
continues to apply; transcription uses its separate setting.

The main agent can return files using `telegram_send_file`, saving them first in the job's
`telegram/exports` folder. Only the current enabled Telegram job can send, and the destination is
always its configured owner. A snapshot enters the durable outbox and stays until Telegram confirms
delivery. Supported images/audio/video display natively; other files, or rejected native formats,
are sent as documents. The limit is **50 MB per file** (photos over 10 MB are sent as documents).
These limits follow the hosted [Telegram Bot API](https://core.telegram.org/bots/api#sending-files).

**Settings > Telegram** controls the channel without restarting the engine: enable/disable, bot ID,
owner account ID, replace/remove the masked token, import from Hermes and set compaction intervals.
The connection state and latest problem appear there. Save applies credential/interval edits;
the enable switch applies immediately (and saves the entered credentials when enabling).
Disabling pauses sending and receiving while keeping the conversation and pending messages.
Removing the token also disables the channel. Importing keeps the current enabled/disabled state.
An existing bot's owner cannot be changed, so pending messages never go to another account.

To reuse the bot and sole allowed account already configured in Hermes:

```sh
katus telegram import-hermes                 # reads ~/.hermes/.env and verifies getMe + getWebhookInfo
katus telegram status                        # configuration only; never prints the token
katus install                                # restart the engine with the new configuration
```

Stop Hermes's gateway before starting Katus's Telegram channel: the Bot API allows only one polling
consumer per bot. Katus reports conflicts and retries; it does not disable Hermes or remove an
existing webhook. The importer refuses wildcard, username or multiple-user allowlists. A different
Hermes file can be supplied with `--file /path/to/.env`.

All messages go to **one active Katus job named Telegram**, persisted across engine restarts. `/new`
switches to a fresh job with empty context, keeping the selected agent and workspace preferences.
It cancels the previous execution, closes earlier queued inputs (recording them in the old history),
and removes unsent replies/files from that conversation. Later inputs go to the new job. The old
conversation stays saved in Katus. Rotation and acknowledgement are atomic, so retrying the same
Telegram update or restarting the engine cannot create extra conversations.
Incoming text and media
gets an immediate receipt (with a queue notice when busy), and the bot shows typing while working.
Normal messages queue while a turn or compaction runs; consecutive queued texts are combined into
one turn, preserving their content and order without crossing slash commands, agent switches or
media. In automatic mode, simple greetings and connectivity checks use an enabled local agent directly,
avoiding CLI startup and integration loading. Apple's conversation switch and explicit agent choices
still take priority.
Updates and the receiving cursor are saved in SQLite before
acknowledgement; accepting a turn saves its input and removes it from the queue in one transaction.
Replies and approval/question notices use a durable outgoing queue, split into chunks within
Telegram's message limit, with retries for network errors and rate limits. Delivery is at least once:
if Telegram accepted a message but its response was lost, retrying can duplicate that chunk.
Outgoing Markdown is converted locally by `Sources/KatusCore/Telegram/Scripts/telegram-format.js`
to the Telegram Bot API's supported HTML subset (`parse_mode: HTML`). Headings, emphasis, links,
lists, quotes and code are preserved; tables become fixed-width text and source HTML is escaped.
The script splits the rendered text at 4000 UTF-16 units, preserving emoji and closing/reopening
formatting in every chunk. HTML and plain-text fallback are persisted together, so retries never
reparse a partial code block. Media captions use the same conversion and a 1024-unit rendered limit.
If Telegram rejects the entities, delivery retries once as plain text. Legacy queued messages remain
plain text. The bundled Marked lexer and converter run in JavaScriptCore without a model call,
Node installation or runtime downloads; `katus install` copies their resource bundle beside the CLI.
For standalone debugging: `node Sources/KatusCore/Telegram/Scripts/telegram-format.js < message.md`.
Formatting reference: [Telegram HTML style](https://core.telegram.org/bots/api#html-style).
A turn interrupted by an engine restart stays recorded as interrupted, rather than executing twice.
Deleting the job pauses incoming work while it is in Recently Deleted; restore it to continue.

In the bot's private chat:

- `/start` or `/help`: show commands.
- `/new`: start a fresh conversation immediately, retaining the agent and saving the old history.
- `/agent`: list available agents; `/agent codex` pins one, `/agent automatic` restores routing.
- `/compact [focus]`: use the same compaction flow as the app, after the current turn.
- `/status`: show the job, selected agent and whether it is running.
- `/stop`: cancel the current turn (queued messages remain).
- `/approve ID` or `/deny ID`: answer a permission request from this job only.
- `/answer ID text`: answer an agent question. Multiple questions use a JSON object keyed by question.

The engine also compacts automatically when idle after **20 replies or 360 minutes**, whichever
comes first; the time limit requires at least two replies since the last compaction. Manual compaction
resets the same counters. A failed automatic attempt leaves the conversation and queued messages
intact, with a five-minute retry delay. Edit these in Settings > Telegram, or directly in `config.json`
(direct file edits require an engine restart):

```json
{
  "telegram": {
    "enabled": true,
    "botID": 123456789,
    "accountID": 987654321,
    "compactEveryTurns": 20,
    "compactAfterMinutes": 360
  }
}
```

The IDs above are examples; the importer writes the actual IDs locally. Set a compaction limit to
`0` to disable that limit, or `enabled` to `false` to stop the channel. Existing channels refuse a
changed owner ID, so earlier queued replies cannot be redirected to a different account.
Protocol reference: [Telegram Bot API](https://core.telegram.org/bots/api).

## Memory

Agents share one long-term memory, reached through the `katus` MCP server that the engine
hands to Claude and Codex on every run (`katus mcp`; agy still gets the job capsule in its prompt).

- **Your vault** (Obsidian, `memory.vault`, Notes by default) is your personal brain. Agents read all of
  it; facts about you go to its `memoria/` folder, committed to the vault's git. Nothing about
  executions is written there.
- **Agent knowledge** (how to run a repo's tests, project conventions) lives in Katus's SQLite.
- **Earlier jobs**: the capsules of non-private jobs are searchable, so an agent can find "the job
  from yesterday" without reading its transcript.
- **Proposals**: after a job the local model may suggest something worth remembering. Nothing is
  saved until you keep it (app Memory tab, or `katus memory review`). Near-duplicates of what is
  already known are dropped.
- **Isolated folders** (`memory.isolatedFolders`): jobs whose folder is inside one of these are walled
  off from memory both ways. Their agents get no search, read or write (the tools refuse), `recent_jobs`
  only lists other isolated jobs, and their capsules and proposals never enter memory. Use it for work
  folders when the vault is personal.

Search is hybrid: SQLite FTS5 plus EmbeddingGemma 300M embeddings on oMLX, merged by reciprocal
rank fusion. The index (`memory.sqlite`) is a cache and can be deleted at any time.

Tools: `memory_search`, `memory_read`, `memory_write`, `job_context`, `recent_jobs`.

```sh
katus memory search "viagem japão"    # what the agents would find
katus memory review                     # proposals waiting for you
katus memory approve 3 / discard 3
katus memory knowledge                  # what agents learned
katus memory add "Title" "content"      # teach them yourself
katus memory forget 3
```

## The app

- **Quick panel**: tap ⌃⌥Space anywhere to type, hold it to talk (transcribed on this Mac by the
  same Gemma model that routes). It picks up the frontmost app, selected text, the browser tab
  and the Finder selection as removable context, and shows the route and the answer as it streams.
- **Main window**: new jobs (⌘N), every job as a timeline (route, tools, permission requests, replies,
  changes), an inspector with the capsule, the worktree and its changes, agent sessions (take one over
  in Terminal) and usage, the Memory tab (search, proposals to review, agent knowledge), and a routing
  log where any decision can be corrected in one click.
- **Desk**: any job can be shown as a grid instead of a timeline, and jobs the conductor leads open
  that way. Each agent gets a tile with its transcript in a terminal, its model, effort and time,
  the requests waiting for you, and a line to message it while it works. Terminals of the job sit
  next to them, live (SwiftTerm); finished sessions can be taken over by hand in a terminal tile.
- **Elsewhere**: menu bar item, Services menu ("Send to Katus"), `katus://ask?text=...` (fills the panel, you send it),
  and an "Ask Katus" shortcut for Shortcuts and Siri.

Build it with Xcode 27 (the project is generated from `App/project.yml`; Debug builds use the
bundle id `dev.katus.app.debug`, so they run next to the installed app):

```sh
brew install xcodegen
cd App && xcodegen generate && open Katus.xcodeproj
```

Selected text and window titles need Accessibility permission (Settings > Context > Allow access).
Set your team with `export KATUS_TEAM=<team id>` before `xcodegen generate` (or under Signing &
Capabilities) so macOS keeps the microphone and Accessibility permissions across builds.

## Install

Requires macOS 26+, oMLX running locally, and the `claude`, `codex` and `agy` CLIs in `~/.local/bin`.

```sh
swift build -c release
.build/release/katus install     # copies to ~/.local/bin and starts the LaunchAgent
```

`katus install` also sets up `dev.katus.backup`, a LaunchAgent that copies the database every day
(`katus backup` does it at once). `katus uninstall` stops the engine and removes the LaunchAgents. Data stays in
`~/Library/Application Support/Katus` (SQLite database, `config.json`, per-job folders);
logs go to `~/Library/Logs/Katus/engine.log`.

## Configuration

`~/Library/Application Support/Katus/config.json` is created with the defaults on first run.
Only the keys you change need to stay in the file; it is merged over the defaults.

| Key | Default | Notes |
|---|---|---|
| `models.gatekeeper`, `models.local` | `mlx-community--gemma-4-e2b-it-4bit` | oMLX model ids |
| `models.heavy` | `mlx-community--gemma-4-e4b-it-4bit` | private work that needs more reasoning |
| `models.openrouter` | `openrouter/free` | needs a key (below) |
| `models.claudeViaAgy` | `claude-opus-5-5-high` | fallback when the Claude quota runs out |
| `routing.gatekeeperTokenLimit` | 4000 | larger inputs go to the conductor |
| `models.embedding` | `mlx-community--embeddinggemma-300m-8bit` | memory search |
| `memory.vault` | Notes in iCloud, writable `memoria/` | your Obsidian vault |
| `memory.proposeMemories` | true | let the local model suggest memories |
| `memory.isolatedFolders` | (none) | folders whose jobs never touch memory, e.g. work |
| `routing.minConfidence` | 0.55 | below this the conductor decides |
| `claude.arguments` | (none) | extra CLI flags; permission flags are ignored |
| `codex.arguments` | (none) | `-s`, `-a` and `-c key=value` override the guard's defaults |
| `agy.arguments` | `--sandbox --dangerously-skip-permissions` | |
| `maxConcurrentAgents` | 3 | CLI agents running at once |
| `worktrees` | `~/.katus/worktrees` | where code jobs get their worktrees |
| `approvalMinutes` | 30 | how long a permission request waits |
| `agentIdleMinutes` | 30 | a CLI agent silent this long is stopped as stuck; 0 never stops one |
| `backup.folder` | `~/Library/Mobile Documents/com~apple~CloudDocs/Katus` | daily copy of the database (`katus-YYYY-MM-DD.sqlite`); empty turns it off |
| `backup.keep`, `backup.hour` | 4, 9 | days of copies kept, and the hour the copy is made |

OpenRouter key: set it in Settings > Agents, or export `OPENROUTER_API_KEY`. Do not pass keys as command
arguments: they stay in your shell history.

## Development

```sh
swift build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test   # Swift Testing needs Xcode's toolchain
.build/debug/katus daemon      # engine in the foreground
```

The engine listens on `~/Library/Application Support/Katus/engine.sock` (newline-delimited
JSON, see `Sources/KatusCore/IPC/Protocol.swift`).
