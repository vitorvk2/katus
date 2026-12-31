# Katus

A native macOS app that sends each request to the right AI agent: a local model, OpenRouter,
Claude Code, Codex or Antigravity (`agy`). Small tasks stay on the Mac, and the big agents only
run when they are needed.

![Several agents working on one job](docs/images/desk.png)

## What it does

- **Routes on its own.** A small on-device model picks the agent. `@claude`, `@codex` or `@local` picks it yourself.
- **Splits big jobs.** A conductor hands subtasks to several agents at once and follows them on the Desk.
- **Protects your code.** Code jobs run in their own git worktree. You review, merge or discard.
- **Asks before what matters.** Pushes, deploys and changes outside the folder wait for your answer.
- **Remembers.** Agents share one memory: your Obsidian notes and what they learned before.
- **Runs on a schedule**, inside Docker, and answers on Telegram if you turn it on.

| A job from start to end | Reviewing the changes |
|---|---|
| ![Job timeline](docs/images/job.png) | ![Changes review](docs/images/review.png) |

## Install

You need macOS 26, Xcode 27 and at least one agent CLI (`claude`, `codex` or `agy`) in `~/.local/bin`.
[oMLX](https://github.com/jundot/omlx) is optional, for the local Gemma models.

```sh
swift build -c release
.build/release/katus install        # engine and CLI

brew install xcodegen
cd App && xcodegen generate && open Katus.xcodeproj   # the app
```

## Use

Press ⌃⌥Space anywhere to type, or hold it to talk. From the terminal:

```sh
katus "summarize this email: ..."      # Katus picks the agent
katus @codex "fix the pagination bug"  # you pick it
katus --private "review my notes"      # stays on this Mac
katus -c "now make it shorter"         # continues the last job

katus jobs                             # recent jobs
katus changes <id>                     # what a job changed
katus merge <id>                       # accept it
```

## Security

Katus runs coding agents with their own permission prompts turned off. For Claude and Codex, a guard
checks each action and asks you about the risky ones. `agy` runs in its own sandbox, outside the guard.
Read [how permissions work](docs/guide.md#permissions-agents-work-freely-the-guard-asks-what-matters)
before you use it on something important.

Keys and tokens stay in `~/Library/Application Support/Katus/secrets.json`, readable only by you.

## More

The [guide](docs/guide.md) covers routing, worktrees, schedules, Docker, Telegram, memory and every setting.

```sh
swift test    # needs Xcode's toolchain
```

## License

[MIT](LICENSE)
