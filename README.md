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
- The same agent continuing a job resumes its native session (`claude --resume`, `codex exec resume`, `agy --conversation`).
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

## The app

- **Quick panel**: tap ⌃⌥Space anywhere to type, hold it to talk (transcribed on this Mac by the
  same Gemma model that routes). It picks up the frontmost app, selected text, the browser tab
  and the Finder selection as removable context, and shows the route and the answer as it streams.
- **Main window**: new jobs (⌘N), every job as a timeline (route, tools, replies), an inspector with
  the capsule, working folder, agent sessions and usage, and a routing log where any decision can
  be corrected in one click.
- **Elsewhere**: menu bar item, Services menu ("Send to Katus"), `katus://ask?text=...&send=1`,
  and an "Ask Katus" shortcut for Shortcuts and Siri.

Build it with Xcode 27 (the project is generated from `App/project.yml`):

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
| `routing.minConfidence` | 0.55 | below this the conductor decides |
| `claude.arguments` | `--permission-mode acceptEdits` | extra CLI flags |
| `codex.arguments` | `--sandbox workspace-write` | |
| `agy.arguments` | `--sandbox --dangerously-skip-permissions` | |
| `maxConcurrentAgents` | 3 | CLI agents running at once |

OpenRouter key: `security add-generic-password -s katus -a openrouter -w <key>` (or `OPENROUTER_API_KEY`).

## Development

```sh
swift build
swift test
.build/debug/katus daemon      # engine in the foreground
```

The engine listens on `~/Library/Application Support/Katus/engine.sock` (newline-delimited
JSON, see `Sources/KatusCore/IPC/Protocol.swift`).
