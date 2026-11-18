---
title: "Agent Queue Phase 2 Design"
doc_type: plan
topic: automation
status: active
summary: "Design for a shared task queue that any agent can add to and only Claude Code drives, on top of the Phase 1 launchd runner."
---

# Agent queue, phase 2: many producers, one driver

Status: built 2026-11-18 (`bin/later`, `depends-on` in the runner, `/inbox` skill); the per-agent instruction lines (build step 4) and the launchd install are not done. Builds on `docs/tools/agent-queue.md` (the Phase 1 runner and `agent-queue-push-prs`).

## Goal

Any agent (Codex, Cursor, another Claude session, you) can add a task. Exactly one agent, Claude Code, executes them, unattended, one at a time.

## Pieces

| Piece | Role |
|---|---|
| `bin/later` | The only producer interface: a shell command every agent can call |
| `bin/agent-queue-run` | Unchanged claim-and-run loop; gains a prompt-task dispatcher |
| `~/.agent-queue/inbox/` | Holding area for tasks that need your approval (see Trust) |
| `/inbox` skill (`ai-tools/claude/skills/inbox`) | Lists inbox tasks, shows each prompt in full and moves approved ones to `pending/`, rejected ones to `rejected/` |

No MCP server: every agent already runs shell commands, so a CLI is the lowest common interface.

## Producer interface

```bash
later --at 21:15 --cwd ~/dev/worktrees/<repo>/<slug> --from codex "review the integration branch and write findings to review.md"
later --cwd <dir> --from cursor --depends-on <job-name> "<prompt>"
```

- `--at` is optional (default: next runner tick). A date is optional (default: today, or tomorrow if the time has passed).
- `--from` names the producer and is recorded in the job; it is a label, not authentication.
- `later` prints the job file name, which the producer uses to check `done/` or `failed/` and read `logs/`.

## Job file

Phase 1 jobs are plain shell scripts. Phase 2 keeps that, and `later` writes a script whose header carries the metadata as comments:

```bash
#!/bin/bash
# from: codex
# cwd: /Users/<user>/dev/worktrees/<repo>/<slug>
# kind: claude
# depends-on: 2026-11-18T15-48_review.job
cd "$cwd" && claude -p "$(cat <<'PROMPT'
...task text...
PROMPT
)" --allowedTools "Read" "Grep" "Glob" "Bash(git *)" --max-budget-usd 5
```

The runner needs no new format: it still runs a script. `depends-on` is the one addition: the runner skips a job until the named job is in `done/`.

## The driver

- Claude Code only, run headless with `claude -p`.
- Fixed limits on every run: `--allowedTools` from a short list, and `--max-budget-usd`. Both flags exist in `claude --help` (checked 2026-11-18).
- `--max-turns` is not in `claude --help` (checked 2026-11-18), so the budget cap is the hard stop: `later --budget` defaults to 2 and is capped at 5.
- One job at a time (unchanged), so a long task delays the rest. Background execution is a later change.

## Trust

Anything that can enqueue can steer a Claude run with repo access. A prompt-injected Cursor session could queue a harmful task.

Decision: inbox approval (option 1), as built. Option 2 is kept for reference.

Options:

1. **Inbox approval (built).** `later --from <anything but claude-code>` writes to `inbox/`; `/inbox` moves an approved task to `pending/`. Tasks from Claude Code itself skip the inbox.
2. **Direct with strict limits.** Every producer writes to `pending/`; safety rests only on the tool allowlist, budget cap and directory allowlist below.

Common to both:

- `--cwd` must be under `~/dev/worktrees/` (or another allowlist); `later` rejects anything else.
- No merge, deploy, `git push --force` or secret reads: the tool allowlist excludes them, and the existing hooks still apply.
- The push-hours rules apply inside the job as in a normal session; `agent-queue-push-prs` already encodes them.
- `--from` is not authentication, so inbox approval is the real control.

## What it cannot do

- Tasks that need a human decision mid-run fail or stall.
- Jobs run sequentially, and a job that came due while the Mac slept runs on wake.
- Results come back only through `done/`, `failed/` and `logs/`; producers poll.

## Build order

1. `later` with `--at`, `--cwd`, `--from`, writing to `pending/` (no inbox yet), and the claude dispatcher header.
2. Tests in a sandbox: due, future, failing, `depends-on`, a rejected `--cwd`.
3. Inbox directory; the `/inbox` skill is written (Claude-only, user-invoked, `disable-model-invocation`), but nothing creates inbox files until `later` exists.
4. One line each in Codex `AGENTS.md`, the Cursor rules and a Claude skill so the agents know the command.

## Verified

Sandbox, 20 checks passing: `later` routes codex to `inbox/` and claude-code to `pending/`, rejects a `--cwd` outside the worktree root (plain, `..` and symlink escapes), a bad `--from`, `--at`, `--budget` or missing prompt, keeps a prompt containing `$HOME`, backticks, `$(...)` and the word PROMPT unexpanded, and the runner never touches `inbox/`, waits for a missing dependency, runs a job after its dependency, and fails a job whose dependency failed.
One real headless run through the runner (`claude -p`, budget 0.5): the job reached `done/` and the log held the reply, in about 15 seconds.

Not verified: that an off-allowlist tool is denied rather than prompting, `/inbox` itself (no inbox file has gone through it), and commit signing inside a headless run. No mutant check was run.

## Open questions

- Does headless `claude -p` reach the Chrome extension for the website-test case? Unverified.
- Should a failed task retry once, or only notify?
