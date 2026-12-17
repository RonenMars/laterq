---
title: "Agent Queue Phase 2 Design"
doc_type: plan
topic: automation
status: active
summary: "Design for a shared task queue that any agent can add to and only Claude Code drives, on top of the Phase 1 launchd runner."
---

# Agent queue, phase 2: many producers, one driver

Status: built and installed 2026-11-18 (`bin/later`, `depends-on` in the runner, `/inbox` skill, a shared `later` skill, one instruction line each in Codex and Cursor `AGENTS.md`, and the launchd agent). A `codex exec` dispatcher is not built, because the design has one driver. Builds on `docs/tools/agent-queue.md` (the Phase 1 runner and `agent-queue-push-prs`).

## Goal

Any agent (Codex, Cursor, another Claude session, you) can add a task. Exactly one agent, Claude Code, executes them, unattended, one at a time.

## Pieces

| Piece | Role |
|---|---|
| `bin/later` | The only producer interface: a shell command every agent can call (enqueue, `list`, `cancel`) |
| `bin/agent-queue-run` | Unchanged claim-and-run loop; gains a prompt-task dispatcher |
| `~/.agent-queue/inbox/` | Optional holding area: `later --review` parks a task here until `/inbox` approves it |
| `/inbox` skill (`ai-tools/claude/skills/inbox`) | Lists inbox tasks, shows each prompt in full and moves approved ones to `pending/`, rejected ones to `rejected/` |

No MCP server in this design: every agent already runs shell commands, so a CLI is the lowest common interface. An MCP wrap of `later` is a later follow-up; it would call the same verbs and must not become a second producer.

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
- Fixed limits on every run: `--allowedTools` from a short list, `--permission-mode dontAsk` and `--max-budget-usd`. Both flags exist in `claude --help` (checked 2026-11-18).
- `--max-turns` is not in `claude --help` (checked 2026-11-18), so the budget cap is the hard stop: `later --budget` defaults to 2 and is capped at 5.
- One job at a time (unchanged), so a long task delays the rest. Background execution is a later change.

Since 2026-12-09 the allowlist and `dontAsk` are no longer the whole limit: a probe showed user settings widen a headless run, so prompt jobs also run `--restricted` in a sandbox, and of the user's hooks only the two commit guards still apply. See "Prompt-job guard-rail" in `agent-queue.md`.

## Why dontAsk, and the trust catch

`~/.claude/settings.json` sets `defaultMode: auto`, and a headless run inherits it. In auto mode a classifier approved `touch denied.txt` even though it was not on the allowlist, so the list was advisory. With `--permission-mode dontAsk` anything not on the list is denied (tested: `touch` and `curl` denied, `.git/hooks/pre-commit` write denied).

The catch, tested 2026-11-18: under dontAsk, `Bash(git ...)` allow rules did not take effect in a directory without its own trust entry in `~/.claude.json` (`~/dev` is trusted, `~/dev/worktrees/*` is not inherited, and none of the 30 worktrees has an entry). A real worktree (`ali-sum/build-extension`) and fresh sandbox repos denied `git log`; `~/dotfiles`, which is trusted, allowed it; a bare `Bash` or `Bash(ls:*)` rule worked everywhere. The cause is inferred from that pattern, not read from the CLI. Owner's decision: keep dontAsk and trust each worktree that needs git by opening `claude` there once. In an untrusted worktree a queued run can read, edit and write but not run git.

No longer true since jobs run `--restricted` (2026-12-09): on 2026-12-17, with Claude Code 2.1.348, a prompt job in a fresh worktree with no trust entry ran `git status`, `log`, `add` and `commit` (signed, `%G?` = G), and the run added no trust entry. Opening `claude` in a worktree first is not needed.

## Trust

Anything that can enqueue can steer a Claude run with repo access. A prompt-injected Cursor session could queue a harmful task.

Decision (owner, 2026-11-18): direct enqueue (option 2). Tasks go to `pending/` with no approval; `later --review` and `/inbox` remain for a task you want to read first.

Options:

1. **Inbox approval (available with `--review`).** `later --review` writes the task to `inbox/`; `/inbox` moves an approved task to `pending/`. It cannot be the default per producer: `--from` is a label any agent can type, and a token file would not help because every agent runs as the same user (automated security review, 2026-11-18).
2. **Direct with strict limits (chosen).** Every producer writes to `pending/`; safety rests only on the tool allowlist, budget cap and directory allowlist below.

Common to both:

- `--cwd` must be under `~/dev/worktrees/` (or another allowlist); `later` rejects anything else.
- No merge, deploy, `git push --force` or secret reads: the tool allowlist excludes them, and the existing hooks still apply.
- The push-hours rules apply inside the job as in a normal session; `agent-queue-push-prs` already encodes them.
- `--from` is not authentication. With direct enqueue, any agent that can run a shell (including a prompt-injected one) can queue a Claude run that edits and commits inside `~/dev/worktrees/`; the limits above bound what it can do, they do not stop it being queued.
- A run cannot write under `.git/` (so no planted git hooks); `Edit(...)` deny rules cover `Write` as well.

## What it cannot do

- Tasks that need a human decision mid-run fail or stall.
- Jobs run sequentially, and a job that came due while the Mac slept runs on wake.
- Results come back only through `done/`, `failed/` and `logs/`; producers poll.

## Build order

1. `later` with `--at`, `--cwd`, `--from`, writing to `pending/` and the claude dispatcher header.
2. Tests in a sandbox: due, future, failing, `depends-on`, a rejected `--cwd`.
3. Inbox directory; the `/inbox` skill is written (Claude-only, user-invoked, `disable-model-invocation`), but nothing creates inbox files until `later` exists.
4. One line each in Codex `AGENTS.md`, the Cursor rules and a Claude skill so the agents know the command.

## Verified

Sandbox, 20 checks passing (before direct enqueue became the default, when `later` routed by `--from`), then 11 more after it (default pending, `--review`, verbatim prompt, deny rule, five rejections, dependency chain): `later` writes the job file, rejects a `--cwd` outside the worktree root (plain, `..` and symlink escapes), a bad `--from`, `--at`, `--budget` or missing prompt, keeps a prompt containing `$HOME`, backticks, `$(...)` and the word PROMPT unexpanded, and the runner never touches `inbox/`, waits for a missing dependency, runs a job after its dependency, and fails a job whose dependency failed.
One real headless run through the runner (`claude -p`, budget 0.5): the job reached `done/` and the log held the reply, in about 15 seconds.

Also verified after the final change: `later` writes to `pending/` by default and to `inbox/` with `--review`; a headless run wrote an allowed file and was denied `.git/hooks/pre-commit`; a job queued with `later` ran to `done/` through the installed launchd agent (about 70 seconds from queueing, `claude` works under launchd's minimal PATH).

Verified with real headless runs under dontAsk: off-list `touch` and `curl` denied, allowlisted `git status` ran (once, in a repo where it worked), `.git/hooks` write denied, a `--review` job stayed in `inbox/` while the runner ran, and a commit made by a headless run in an earlier test (before dontAsk) was signed (`%G?` = G).

Not verified: a headless commit under dontAsk in a trusted worktree, `/inbox` moving a job (the skill itself has not been run), and a mutant check. A headless run in a worktree leaves a `.remember/` folder from the Remember plugin hook; keep it out of `git add`. No mutant check was run.

## Open questions

- Does headless `claude -p` reach the Chrome extension for the website-test case? Unverified.
- Should a failed task retry once, or only notify?
