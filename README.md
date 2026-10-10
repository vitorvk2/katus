# katus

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
3. **Conductor**: Claude reads the whole request with tools disabled and either keeps it
   (resuming the same session, so the input is already in context) or writes a brief for another agent.

Rate limits fall back automatically: Claude → Claude via `agy`, Codex → Claude, agy → Claude, OpenRouter → local.

## Jobs and shared context

- Every invocation starts a **new job with empty context**.
- `katus -c` continues the latest job, `katus -t <id>` a specific one.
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

Anything an agent may not do on its own waits for you instead of failing:

- **Claude** sends its permission requests to a tool served by `katus mcp` (`--permission-prompt-tool`).
  Your own Claude settings still decide what needs asking.
- **Codex** runs through `codex app-server` with sandbox `workspace-write` and approval policy
  `on-request`: it asks before going past the sandbox (other folders, the network when blocked).

Requests show up in the job, on the Desk, in the quick panel and as a notification with Allow and
Deny. From the terminal: `katus approve` lists them, `katus approve <id>` (or `--all` for the rest
of the job) and `katus deny <id>` answer. Unanswered requests are denied after `approvalMinutes`.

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
- **Desk**: every agent at work, one lane per job and one card per agent, connected in the order
  the orchestration handed the work along (conductor, then the agent it chose). Cards show the model,
  the time, the latest steps, what the agent is saying and any request waiting for you.
- **Elsewhere**: menu bar item, Services menu ("Send to Katus"), `katus://ask?text=...&send=1`,
  and an "Ask Katus" shortcut for Shortcuts and Siri.

Build it with Xcode 27 (the project is generated from `App/project.yml`; Debug builds use the
bundle id `dev.katus.app.debug`, so they run next to the installed app):

```sh
brew install xcodegen
cd App && xcodegen generate && open Katus.xcodeproj
```

Selected text and window titles need Accessibility permission (Settings > Context > Allow access).
Set your team under Signing & Capabilities so macOS keeps the microphone and Accessibility
permissions across builds.

## Install

Requires macOS 26+, oMLX running locally, and the `claude`, `codex` and `agy` CLIs in `~/.local/bin`.

```sh
swift build -c release
.build/release/katus install     # copies to ~/.local/bin and starts the LaunchAgent
```

`katus uninstall` stops the engine and removes the LaunchAgent. Data stays in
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
| `routing.minConfidence` | 0.55 | below this the conductor decides |
| `claude.arguments` | `--permission-mode acceptEdits` | extra CLI flags |
| `codex.arguments` | `--sandbox workspace-write` | also `-a <policy>` and `-c key=value` |
| `agy.arguments` | `--sandbox --dangerously-skip-permissions` | |
| `maxConcurrentAgents` | 3 | CLI agents running at once |
| `worktrees` | `~/.katus/worktrees` | where code jobs get their worktrees |
| `approvalMinutes` | 30 | how long a permission request waits |

OpenRouter key: `security add-generic-password -s katus -a openrouter -w <key>` (or `OPENROUTER_API_KEY`).

## Development

```sh
swift build
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test   # Swift Testing needs Xcode's toolchain
.build/debug/katus daemon      # engine in the foreground
```

The engine listens on `~/Library/Application Support/Katus/engine.sock` (newline-delimited
JSON, see `Sources/KatusCore/IPC/Protocol.swift`).
