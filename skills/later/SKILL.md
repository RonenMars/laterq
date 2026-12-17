---
name: later
description: Queue a task for Claude Code to run unattended at a set time, from any agent (Claude Code, Codex, Cursor). Use when the user says "later", "at 21:15 do X", "queue this", "schedule this task", or wants a task to run after the current session ends.
---

# Later

Queue a task that Claude Code runs headless (`claude -p`) through the launchd agent-queue runner. Only Claude Code runs queued tasks, whichever agent queued them.

Needs laterq cloned at `~/dev/laterq` with `scripts/install.sh` run (that starts the runner); the commands below call that clone.

```bash
~/dev/laterq/bin/later --at 21:15 --cwd ~/dev/worktrees/<repo>/<slug> --from <claude-code|codex|cursor> "<self-contained prompt>"
~/dev/laterq/bin/later --at 21:00 --cwd ~/dev/worktrees/<repo>/<slug> --npm --budget 15 --from <claude-code|codex|cursor> "<self-contained dependency-upgrade prompt>"
~/dev/laterq/bin/later --run push-prs --only <repo>/<slug> --at 18:40 --from cursor
~/dev/laterq/bin/later --run fork-pr --only <repo>/<slug> --at 18:40 --from cursor
~/dev/laterq/bin/later --run merge-pr --repo <owner/name> --branch <name> --at 18:50 --depends-on <push-job> --from cursor
~/dev/laterq/bin/later --kind web-test --at 21:15 --from <claude-code|codex|cursor> "<self-contained prompt about a page on localhost>"
~/dev/laterq/bin/later list [--pile pending|inbox|running|done|failed]
~/dev/laterq/bin/later move <job> --at <HH:MM|YYYY-MM-DDTHH:MM>
~/dev/laterq/bin/later cancel <job> [--chain]
```

- `--cwd` is required for a prompt and must be inside `~/dev/worktrees/`, with a path of only letters, digits and `._/@+-` (no spaces). Anything else is rejected.
- `--npm` widens a prompt job for a dependency upgrade: besides git it may run `npm install [<pkg>@<ver>...]`, `npm run lint`, `npm run lint:fix`, `npx vitest run [...]` and `npx ncu [...]`, with the newest nvm node on `PATH`, an npm cache of the jobs' own (`~/.cache/laterq-npm`, not `~/.npm`), and network to `registry.npmjs.org` only. No `npm run build`: the PR's CI builds. `~/.npmrc` stays hidden, so private packages do not install. `--budget` may go up to 20. Local callers only: no `--token`, `--kind` or `--run`. It still does not push: chain `--run push-prs --only <repo>/<slug> --depends-on <job>`.
- `--run merge-pr` needs `--repo` and either `--pr` or `--branch` (looked up when the job runs; stops if there is no open PR). `--run push-prs` needs `--only <repo>/<slug>` and/or `--worktree <path>` (repeatable); it never queues an unscoped sweep.
- `--run fork-pr` is for a repo you cannot push to: it takes exactly one `--only <repo>/<slug>` or `--worktree <path>`, forks the repo if the clone has no fork yet, pushes the branch to the fork and opens the PR on the original repo, under the same push hours.
- Single git actions, one `--only <repo>/<slug>` each unless noted: `--run commit --message <title>`, `--run amend [--message <title>]` (unpushed commit only), `--run revert --commit <sha>`, `--run cherry-pick --commit <sha>`, `--run sync` (rebase on main), `--run branch --branch <name>` (new worktree), `--run tag --tag <name>` (pushed commit only), `--run close-pr --repo <owner/name> --pr <n>`, `--run delete-branch --repo <owner/name> --branch <name>` (only if its tip is in a merged or closed PR).
- Your own PR, with `--repo <owner/name> --pr <n>`: `--run edit-pr --message <title and body>`, `comment-pr --message <text>`, `draft-pr`, `ready-pr`, `reopen-pr`, `rerun-ci`. `--run status [--only <repo>/<slug>]` emails you a report of unpushed work and open PRs.
- `--kind web-test` takes a prompt and no `--cwd`: the run gets Chrome tools only, in the one Chrome browser `~/.config/laterq/policy.json` names under `kinds` (its window must be open), and may open only `http://localhost` and `http://127.0.0.1` pages (any port). It has no files, no shell and no git; it cannot log in anywhere, and a login page, CAPTCHA or JavaScript dialog stops it. That profile holds logins and a link can lead off localhost, so use it only for the user's own local pages (`docs/tools/agent-queue.md`, Job kinds).
- `--at` is `HH:MM` (today, or tomorrow if passed) or `YYYY-MM-DDTHH:MM`; omit it to run on the next tick.
- `--depends-on <job file name>` waits for an earlier job to finish; `--budget <usd>` defaults to 2, max 5 (20 with `--npm`); `--review` holds the job, prompt, `--run` or `--kind`, for `/inbox` approval.
- It prints the job path. Check `~/.agent-queue/done/` or `failed/` and read `~/.agent-queue/logs/<job>.log` for the result.
- `later list` prints one JSON object per line for `pending/`, `inbox/`, read-only `running/`, and jobs that landed in `done/` or `failed/` in the last 24 hours (`name`, `pile`, `due`, `kind`, `waiting_on_cancelled`, `waiting_on_dependency`, and when present `repo`, `depends_on`, `from`, `budget_usd`, `cwd`, `finished`, `token`). `--pile <pile>` prints one pile.
- `later move <job> --at <time>` gives a pending or inbox job a new due time (a rename; it stays in its pile) and points queued dependents at the new name. It refuses running jobs. It prints the new path.
- `later cancel <job>` unschedules a pending or inbox job into `cancelled/` (not `failed/`). It refuses running, done, failed, or already-cancelled jobs. `--chain` also cancels still-queued dependents; it does not stop a job already running. Mode 1 leaves waiters queued; list flags them with `waiting_on_cancelled`. Inbox reject (`/inbox`) is a different motion.
- `--token <name>` is for a remote caller, which the MCP door passes in; an agent on this Mac leaves it out. The token's entry under `tokens` in `~/.config/laterq/policy.json` limits what it may queue and its budget, holds its jobs in `inbox/` unless the entry says `review: false`, and lets `move` and `cancel` take only its own jobs (`docs/tools/agent-queue.md`, Tokens).

## Writing the prompt

The run has no conversation: it sees only the prompt. Name the repo state, the goal and what "done" means, in one self-contained message. A task that needs a human decision mid-run will fail or stall.

The run can read, edit and write inside its worktree, and `git status|diff|log|add|commit`. It cannot read or write outside the worktree, reach the network, use MCP tools, push, merge, deploy, touch `.git/`, `.husky/` or `.claude/`, or run other shell commands: anything off the list is denied, not prompted.

It sees the worktree's root `CLAUDE.md`, not the user's global one or their settings, so put any other rule it must follow in the prompt. The repo's pre-commit hook runs under the same limits: one that needs the network or files under home fails the commit.

Git commands only work in a worktree Claude Code trusts. In an untrusted one the run can still read, edit and write files but every git command is denied, so open `claude` in the worktree once and accept the trust dialog before queueing a task that needs git. To push worktree branches and open PRs after hours, use `later --run push-prs --only <repo>/<slug>` (see `docs/tools/agent-queue.md`). Two merges are two `--run merge-pr` jobs chained with `--depends-on`.

Never put secrets in the prompt: it is stored in a file under `~/.agent-queue/`.
