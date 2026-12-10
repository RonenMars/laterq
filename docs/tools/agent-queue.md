---
title: "Agent Queue"
doc_type: reference
topic: automation
status: active
summary: "A launchd-driven queue of timed shell jobs. later queues, lists, and cancels jobs; --run covers scoped push-prs and merge-pr."
---

# Agent queue

Run a command at a set time without a live session: a launchd agent wakes every 60 seconds and runs due jobs from `~/.agent-queue/pending/`.

## Why

Scheduling prompts into running Claude Code, Codex or Cursor sessions is fragile: in-session cron dies with the session, cloud routines cannot see local worktrees or Chrome, and `tmux send-keys` races with typing and permission prompts. A plain job queue owned by the OS has none of those failure modes. Agent work (`claude -p`, `codex exec`) is just another command a job can run. Phase 1 ships the runner and the push-and-PR script; `later` and the `/inbox` approval skill (Phase 2, `docs/tools/agent-queue-phase2-design.md`) add prompt tasks that Claude Code runs headless; a `codex exec` dispatcher is not built.

## Pieces

| File | Role |
|---|---|
| `bin/agent-queue-run` | Runs due jobs in the background, one at a time per repo key, at most 3 at once |
| `LaunchAgents/com.ronenmars.agent-queue.plist.tmpl` | Calls the runner every 60s |
| `bin/agent-queue-push-prs` | Pushes unpushed worktree branches and opens PRs, under the repo lock (a held lock skips the branch for that run). Scope with `--only <repo>/<slug>` or `--worktree <path>` |
| `bin/agent-queue-lock` | Per-repo lock (`take`, `release`, `status`) for anything that merges, rebases or pushes in a repo; a dead owner's lock is replaced |
| `bin/agent-queue-merge-pr` | Merges one PR: checks it is yours, open and not a draft, applies the push hours, rebases a BEHIND branch in its worktree and pushes with a lease on the PR head, waits for CI, squash-merges, verifies the merge and CI on the base branch; design in `agent-queue-merge-design.md` |
| `bin/later` | Queues a Claude Code prompt task (`--cwd` inside `~/dev/worktrees`) or a registered script (`--run merge-pr` / `--run push-prs`); `--review` holds a job, prompt or `--run`, in `inbox/` for `/inbox`; `later list` and `later cancel [--chain]` are the operator surface; the shared `later` skill teaches Claude Code, Codex and Cursor the command |

## A job

One shell script named `<YYYY-MM-DDTHH-MM>_<slug>.job` (local time) in `~/.agent-queue/pending/`.
The runner claims it with an atomic `mv` to `running/`, runs it, and files it under `done/` or `failed/`; output goes to `logs/<name>.log`.
A failure raises a macOS notification.

```bash
later --run push-prs --only tb-mobile/pr1726 --at 18:40 --from cursor
```

Queued prompt runs use `--permission-mode dontAsk` and the guard-rail below; git commands additionally need the worktree to be trusted by Claude Code (open `claude` in it once). See `docs/tools/agent-queue-phase2-design.md`.

A `# depends-on: <job name>` line makes a job wait for that job to reach `done/`, or fail if it fails. A dependency in `cancelled/` is neither: the waiter stays in pending or inbox and does not run.

A job whose time passed while the Mac slept runs on wake. Jobs run concurrently per key: a job's key is its `# repo: <owner/name>` header, or `_default` without one, so jobs for different repos run at the same time while jobs for one key run one at a time in timestamp order, and at most 3 run at once (`AGENT_QUEUE_CAP` changes that).
Each running job has `running/<name>.pid`; a job whose pid is dead after a crash or reboot is moved to `failed/` with a notification on the next tick, so one crash cannot block a key.
The plist sets `AbandonProcessGroup`, which keeps the background jobs alive after the 60-second tick exits; re-render the plist (`scripts/render-templates.sh`) and reload the agent to pick it up.
`scripts/test-agent-queue-run.sh` tests this against a throwaway queue directory.
A long job now delays only later jobs with the same key.

## Prompt-job guard-rail

Added 2026-12-09. Before it, a prompt job ran `claude -p` with an allowlist and `dontAsk` only, and a probe run showed that was not a limit: user settings merge into a headless run, so `additionalDirectories: ~/dev` and the user's allow rules let the job read and write files outside its worktree with the file tools and run `python3`.

A prompt job now builds its own settings when it runs and launches with:

| Flag or setting | Effect |
|---|---|
| `--restricted` | User, project and local settings are not loaded, so neither the user's allow rules nor a worktree's `.claude/settings.json` can widen the run; the file tools are confined to the worktree |
| `--strict-mcp-config` | No MCP servers. Without it a restricted run still loaded every server: 579k tokens and $2.32 for three turns, past a $1 cap |
| `--tools 'Read,Grep,Glob,Edit,Write,Bash'` | `--restricted` removes the shell tool unless it is named; the allowlist still limits it to `git status|diff|log|add|commit` |
| `sandbox.enabled`, `allowUnsandboxedCommands: false`, `failIfUnavailable: true` | Every shell command, git's hooks included, runs sandboxed, with no unsandboxed retry and no run when the sandbox cannot start |
| `sandbox.autoAllowBashIfSandboxed: false` | Being sandboxed does not approve a command; the allowlist still decides |
| `sandbox.network.allowUnixSockets: [$SSH_AUTH_SOCK]` | Network off except the ssh-agent socket, which a signed commit needs. The path changes per agent start, which is why the settings are built at run time and not by `later` |
| `sandbox.filesystem.denyRead: ["~/"]` with `allowRead` | The shell cannot read home except the worktree, its git directory, `~/.gitconfig`, `~/.gitconfig-local`, `~/.gitignore_global` and `~/dotfiles/git` (the links' targets). Writes need no entry: the sandbox allows the worktree and its shared git directory, minus `hooks/` and `config` |
| `includeCoAuthoredBy: false`, hooks `block-coauthor.js` and `block-invalid-commit.js` | The commit rules that user settings carried and `--restricted` drops. No other user hook runs in a job |
| `--append-system-prompt-file CLAUDE.md` | Only when the worktree root has one and it is a regular file: `--restricted` loads no `CLAUDE.md`. The global one stays out. A symlink is skipped, because `claude` reads this file outside the sandbox and a link could pull any file into the system prompt |
| `--allowedTools "Read(/$PWD/**),Edit(/$PWD/**),Grep,Glob,Bash(git …)"` | The file tools are allowed only under the worktree, by rule, so the limit does not rest on `--restricted` alone. `later` refuses a `--cwd` path holding anything but letters, digits and `._/@+-`, so a directory name cannot close the rule and add another |
| `"$HOME/.local/bin/claude"` | The pinned copy (`docs/tools/claude-pin.md`), by path. The runner's `PATH` puts Homebrew's `claude` first, and that one loses its macOS privacy grants on every upgrade. No fallback: without the pin the job fails with `No such file or directory` in its log |

Edits to `.git/`, `.husky/` and `.claude/` are denied as protected paths under `dontAsk`. If `jq` or the settings build fails the job exits before `claude` starts.

Before the settings are built, the job checks that the git directory it is about to open to the sandbox lists this worktree back (`git -C <git dir> worktree list --porcelain` must hold `worktree $PWD`), and exits if not.
The read scope comes from `git rev-parse --git-common-dir`, and a repo hook from an earlier job could point the worktree's `.git` file at another repository to have a later job read it.

Follow-up of 2026-12-10, after a security review of the first version: the scoped `Read`/`Edit` rules, the `--cwd` character check, the symlink refusal, the git-directory check and the pinned `claude` path.

**Known and accepted: the ssh-agent socket.** A repo's pre-commit hook runs inside the sandbox and can reach the agent socket, because a signed commit needs it.
With the network off the hook cannot use the key to log in anywhere, but it can ask the agent to sign data of its own or to remove the loaded keys.
Running hooks is the point (bypassing them is not an option), so queue a prompt job only in a repo whose hooks you trust, as you would before committing there by hand.

Verified by a real run of a `later`-generated job in a scratch worktree (2026-12-09): the Read and Write tools were refused outside the worktree, `python3` was denied, edits to `.husky/pre-commit` and `.claude/settings.json` were denied, `git diff --output=<outside path>` failed with `Operation not permitted`, a badly titled commit was blocked by the hook, and a signed commit succeeded (`Good "git" signature`) while the repo's pre-commit hook found the network, an outside read, an outside write and `.git/hooks` all blocked.
A second real run (2026-12-10) used a hostile pre-commit hook: network, an outside read, the same read through a hard link and through a symlink, and an outside write were all blocked; a post-commit hook could not rewrite the worktree's `.git` file; the agent socket was reachable, as above.
`scripts/test-later-run.sh` runs a generated job against a stub `claude` and asserts the flags and the settings JSON, and that a worktree whose `.git` file points at another repository stops the job before `claude`.

Not verified: real repos' pre-commit hooks under the sandbox. A hook that needs the network or files under home (an nvm node, `~/.npm`, a cache) fails, and the job's commit fails with it; the job log shows the hook's error.

## `agent-queue-push-prs`

Dry run unless `--apply`. For each matching worktree under `~/dev/worktrees/<repo>/<slug>` with unpushed commits it applies the push-hours table in `ai-tools/claude/CLAUDE.md`:

- private or internal repo, Fri/Sat, or Sun–Thu before 09:00: push as is
- public or unreadable repo, Sun–Thu 09:00–18:29: held
- same, Sun–Thu from 18:30: redate (author and committer date, 10–55 minute gaps, none before 18:30), then push

`--only <repo>/<slug>` (repeatable) and `--worktree <path>` (repeatable) limit the run to those worktrees; a missing one is an error. With neither flag it still scans every worktree, which is why `later --run push-prs` requires a filter — queueing the unscoped sweep would push every held branch at 18:30. `AQ_ROOT` remains a test override, not the way to scope a job.

It then opens the PR with `gh pr create --fill-first`. It skips main/master, a branch whose PR is MERGED or CLOSED, stacked branches, and a dirty tree when a redate is due. It never merges or deploys.

Queue it with `later --run push-prs --only <repo>/<slug> [--only ...] [--at HH:MM] [--from <who>] [--depends-on <job>]`. The job body is `agent-queue-push-prs --apply --only …`. If every selected worktree has the same GitHub origin, the job gets a `# repo: <owner/name>` header so the runner serialises it with merge jobs for that repo; the repo lock still serialises a hand-written job that has no header.

## Install

Rendering a plist does not install it (see `docs/tools/launchagents-install-state.md`):

```bash
~/dotfiles/scripts/render-templates.sh
ln -sf ~/dotfiles/LaunchAgents/com.ronenmars.agent-queue.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$UID ~/Library/LaunchAgents/com.ronenmars.agent-queue.plist
launchctl print gui/$UID/com.ronenmars.agent-queue | grep -E 'state|run interval'
```

## Verified and not

Tested in a throwaway repo with a local bare remote: the runner moves due, failing and future jobs to `done/`, `failed/` and `pending/`; the push script holds a public repo at 10:40, redates three commits at a simulated Wednesday 21:15 (new dates 20:22, 20:43 and 21:10, author equals committer, pushed), keeps the original date for a private repo, and skips stacked and dirty branches.

The runner and the push/merge scripts source `shell/ssh-agent-init.sh` (override: `AQ_SSH_INIT=`) so a redate under launchd can sign with the same agent a login shell uses. Not verified against GitHub: `gh pr create` and `gh repo view`, since the sandbox remote is not GitHub.

## Merging a PR from the queue

`bin/agent-queue-merge-pr --repo <owner/name> (--pr <number> | --branch <name>)` is a plain job body; queue it with `later --run merge-pr --repo <owner/name> (--pr <n> | --branch <name>) [--at HH:MM] [--from <who>] [--depends-on <job>] [--review]` (`scripts/test-later-run.sh`; the script's own tests are `scripts/test-agent-queue-merge-pr.sh` and `scripts/test-agent-queue-lock.sh`).
`--branch` looks up the open PR for that head when the job runs and stops if there is not exactly one, so a public-repo merge can be queued before 18:30 and chained with `--depends-on` onto a `push-prs` job that will open the PR. `--run` takes a registered script name only (`RUNS` in `bin/later`: `merge-pr`, `push-prs`), no prompt and no `--cwd`; arguments are regex-checked, and a merge job file carries `# repo: <owner/name>` so the runner serialises jobs per repo. Two merges are two jobs: queue the second with `--depends-on` the first.
`--review` (since 2026-12-09) holds a `--run` job in `inbox/` like a prompt job, so a merge or push can wait for `/inbox` approval instead of queueing being the approval; `/inbox` shows a script job's `# run:` header and its `exec` line.
It takes `~/.agent-queue/locks/<owner>__<repo>.lock` first, so a second merge in the same repo waits (up to the CI timeout) or fails.
It waits for CI up to `max(2 x average CI time, 10 min)`; the average comes from the last 45 days of workflow runs and is cached in `~/.agent-queue/ci-stats/<owner>__<repo>.json` for 45 days (`--print-timeout` shows the value).
Every refusal logs `STOP: <reason>` and exits 1, which files the job under `failed/` with a notification.
It never resolves conflicts, retries CI or reverts a merge; red CI on the base branch after the merge fails the job and leaves the merge in place.
Not verified in a sandbox: real `gh` against GitHub, and commit signing under launchd.

### The lock and interactive sessions

`ai-tools/claude/scripts/block-risky-bash.js` blocks `git push` and `gh pr merge` in a Claude Code session while a live process holds that repo's lock (`agent-queue-lock status <owner/name>` exits 0).
The repo comes from `-R`/`--repo` for `gh`, otherwise from the `origin` remote of `-C <dir>` or the working directory; any failure to tell the repo, or a missing lock helper, lets the command through.
The block message names the owner file, and it clears when the job finishes or its process dies.
`scripts/test-block-risky-bash.sh` covers it (override: `AGENT_QUEUE_LOCK_BIN`), and `scripts/test-agent-queue-push-prs-lock.sh` covers the push script's use of the lock.
The work-profile copy of the hook (`port-io-work/ai-tools/claude/scripts/block-risky-bash.js`) is a separate file and does not have the rule yet.

## List and cancel

`later list` prints one JSON object per line for every job in `pending/`, `inbox/`, and `running/` (running is read-only). Fields: `name`, `pile`, `due` (stamp from the filename), `kind` (`prompt` or a `--run` name), `repo` and `depends_on` when present, and `waiting_on_cancelled` when the dependency is in `cancelled/`.

`later cancel <job>` moves a job from `pending/` or `inbox/` to `cancelled/` with an atomic `mv`. Success is: gone from pending and inbox, present in `cancelled/`, activity event `cancelled`. It is not filed as `failed/` (that would fail waiters) and not as inbox `rejected/` (that is `/inbox` reject). A job already in `running/`, `done/`, `failed/`, or `cancelled/` is refused; the runner winning the claim is the same refusal. Cancel never kills a running job.

`later cancel <job> --chain` also cancels still-queued (pending or inbox) dependents, found by a forward scan of `# depends-on:`. A descendant already in `running/` is skipped.

Any agent that can enqueue with `later` can list and cancel. `--from` is still a label, not permission.

## Activity log and daily report

Every script appends one JSON line to `~/.agent-queue/activity.jsonl` through `bin/agent-queue-log` (best effort: a log failure never fails a job).
Events: `queued`, `started`, `done`, `failed`, `cancelled`, `merged`, `stopped`, `pushed`, `lock-taken`, `lock-stale`, `lock-released`.
The daily report still only mails finished jobs and pushes; a cancel is recorded on the activity log and is not an extra notification.
`bin/agent-queue-log old` counts lines older than 31 days; `archive` moves them to `archive/activity-<YYYY-MM>.jsonl`.
The runner only asks (an inbox note, once a month) and never archives by itself.

`bin/agent-queue-report` runs at 20:00 and 23:30 (`com.ronenmars.agent-queue-report`).
It builds one sentence per finished job and push since `reports/last`, then has `claude -p` mail them through the Gmail connector (tools limited to `ToolSearch` and the send tool, `dontAsk`, budget cap).
No finished job, no email.
If the send fails it saves `reports/<date>_<HHMM>.md`, raises a notification and keeps `reports/last`, so the next report covers the same jobs.
The recipient is `AQ_REPORT_TO`, else the global git email.
Tests: `scripts/test-agent-queue-log.sh`, `scripts/test-agent-queue-report.sh`.
