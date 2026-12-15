---
title: "Agent Queue Merge Job Design"
doc_type: plan
topic: automation
status: draft
summary: "Design for a guarded, queued PR merge script (rebase, wait for CI, squash-merge, verify main) with a per-repo lock and a per-repo CI timeout learned from history."
---

# Agent queue: guarded merge job

Status: design; steps 1 to 4 are built: the per-repo runner (`bin/agent-queue-run`), the lock helper (`bin/agent-queue-lock`), the merge script (`bin/agent-queue-merge-pr`) `later --run merge-pr` and the `block-risky-bash.js` lock rule (the push script takes the lock too); the activity log (`bin/agent-queue-log`, written by the runner, `later`, the merge script, the push script and the lock helper) and the daily report (`bin/agent-queue-report`, plist template `LaunchAgents/com.ronenmars.agent-queue-report.plist.tmpl`) are built too. Not yet installed: step 7 (re-render and reload launchd). Builds on `docs/tools/agent-queue.md` (runner, `agent-queue-push-prs`) and `docs/tools/agent-queue-phase2-design.md` (`later`).

## Why a script, not a prompt

A queued `claude -p` run cannot merge: `bin/later` fixes its tool allowlist to read, edit, write and a few `git` commands, and `dontAsk` makes that a hard limit.
Merging is outward-facing, so it belongs in a deterministic script that carries the merge rules in code, the way `agent-queue-push-prs` carries the push-hours rules.
The script is a plain shell job: the runner already runs any `.job` file.

## Decisions taken (2026-12-02)

| Question | Decision |
|---|---|
| Approval | Queueing a merge with an explicit repo and PR number is the approval. No `/inbox` hold. |
| Waiting for CI | The job blocks and polls, with a timeout derived per repo from CI history (below). |
| Concurrency | One merge pipeline per repo at a time, enforced by a lock file. |
| Scope now | This design only. |
| Cached CI average | Recomputed when the stats file is older than 45 days. |
| CI timeout | `max(2 x average, 10 min)`, as first proposed. |
| Runner concurrency | Per-repo: jobs for different repos run at the same time; jobs for one repo run one at a time (section below). |
| Force-push guards | The PR author must be `RonenMars`, the PR head must be in the same repo (no fork), and the force-with-lease target is never the base branch. |
| Start alert | A macOS notification when a merge job starts. No per-merge email. |
| Source of truth | Every queue and agent action appends to one activity log (section below). Cleaned once a month, only after your approval. |
| Daily report | One email at the end of each day's queued work: a bullet per task, each with at least one sentence of at least 6 words (section below). |
| Lock for interactive sessions | The `block-risky-bash.js` rule is built together with the script, not later. |

Consequences worth knowing:

- `--from` is a label, not authentication, so any agent that can run a shell can queue a merge. The script must therefore take the repo and PR number as literal, regex-validated arguments and log who queued it.
- A job that waits 20 minutes for CI holds its repo for those 20 minutes. With the per-repo runner below, other repos keep moving. The wait also exceeds the global "stop and report past ~4 minutes" rule; the blocking wait is the accepted exception for queued jobs only.
- The global rules say never `--force`. A rebased PR branch cannot be pushed without it, so this design makes one scoped exception: `--force-with-lease=<head>:<sha>` on the PR's own head branch, only after confirming the PR is still OPEN. The guards in the table above limit it to your own same-repo PR branches. A queued `claude -p` run still cannot push or force-push at all; the merge script is the only force-push path, and an agent reaches it only by queueing a merge job.

## Entry point

```bash
later --run merge-pr --repo <owner/name> --pr <number> [--at HH:MM] [--depends-on <job>]
later --run merge-pr --repo <owner/name> --branch <name> [--at HH:MM] [--depends-on <job>]
later --run push-prs --only <repo>/<slug> [--at HH:MM] [--from <who>]
```

`--run` accepts only names from a short registry inside `bin/later` (`merge-pr`, `push-prs`), the way `--cwd` is pinned to `~/dev/worktrees`.
A merge job body is `<laterq>/bin/agent-queue-merge-pr --repo <owner/name> (--pr <n> | --branch <name>)`.
`--repo` must match `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`; `--pr` must be digits; `--branch` is looked up at run time (`gh pr list --head --state open`) and the job stops if there is not exactly one open PR.
To merge several PRs, queue one job each and chain them with `--depends-on` in dependency order; the runner then merges them one after another.

## Runner: per-repo concurrency

Today `bin/agent-queue-run` is one serial loop across every repo, so a merge waiting on CI would hold up all of them.
The runner changes to run jobs for different repos in parallel and keep jobs for one repo strictly in order.

- Each job gets a key. `later --run` writes a `# repo: <owner/name>` header and that is the key; a job without one (the `claude -p` prompt tasks) uses the key `_default`, so those still run one at a time, as they do now.
- A tick launches every due, unblocked job in the background, but never a job whose key already has a job in `running/`.
- A background wrapper runs the job, writes `running/<name>.pid`, then moves the job to `done/` or `failed/` and raises the failure notification, exactly as the loop does today.
- A job left in `running/` by a crash or reboot has a dead pid: the next tick treats that as failed and frees the key, so one crash cannot block a repo forever.
- A global cap of 3 parallel jobs (my default) bounds load and spend.
- `depends-on` keeps its meaning. Within one key, jobs are claimed in timestamp order.
- The launchd plist gains `AbandonProcessGroup`, otherwise launchd kills the background jobs when the 60-second runner exits.

This runner key and the repo lock below are different: the key orders queued jobs, the repo lock also stops interactive sessions and the push script.

## Activity log

All queue and agent actions append to one file, `~/.agent-queue/activity.jsonl`, one JSON object per line.
It is the source of truth: the daily report and any "what happened" question read it, never the `done/` and `failed/` folders or the per-job logs alone.

- Writers: the runner (claim, start, finish, fail, stale-pid recovery), `later` (queued, with `--from`), `agent-queue-merge-pr` (each procedure step and its outcome), `agent-queue-push-prs`, and the repo-lock helper (taken, waited, released, stale replaced).
- Fields: `ts`, `job`, `repo`, `from`, `event`, `detail`, plus `sha` or `pr` where relevant.
- Appends are single `printf '%s\n' >>` writes of one line, which stay whole for lines this small, so parallel jobs cannot interleave a line. Secrets and prompt bodies are never logged.
- **Monthly cleanup, after approval only.** On the first tick of a month the runner raises a macOS notification and files a request in `inbox/` ("archive activity entries older than 31 days: N lines"). Nothing is deleted or moved until you approve it in `/inbox`; approval moves the old lines to `~/.agent-queue/archive/activity-<YYYY-MM>.jsonl` rather than deleting them. Until approved, the log just keeps growing.

## Daily report

One email a day summarising the queue's work, sent when the day's work is finished.

- **When:** at a fixed 20:00 and 23:30 local time, two reports a day. Each report covers the jobs that reached `done/` or `failed/` since the previous report; the 20:00 one covers since 23:30 the night before. If nothing finished in the window, no email is sent. A job still running at report time appears in the next report, not as a partial one.
- **Content:** a bullet list, one bullet per task completed or failed. Each bullet names the job, says done or failed, and carries at least one sentence of at least 6 words saying what happened, for a failure also why. More words are welcome but each bullet should stay short, about two sentences at most. A header line gives counts: N done, M failed.
- **How it is built:** a `claude -p` job whose only allowed tools are `ToolSearch` and the Gmail send tool (`bin/agent-queue-report` puts the bullets in the prompt, so the job reads no file), with the recipient fixed to your own address and a budget cap. A plain shell job cannot send mail: the only sanctioned path is the Gmail connector (`mcp__claude_ai_Gmail__send_message`), and local `mail`, `mailx` and `sendmail` are banned because they silently fail. It follows the `email-me` skill format: HTML body with inline CSS plus a plain-text twin, PRs as full URLs, no secrets.
- **Failure of the report itself:** if the email cannot be sent (for example the Gmail connector is not logged in under launchd), the job fails with a macOS notification and writes the report to `~/.agent-queue/reports/<date>.md` so nothing is lost.

## Per-repo lock

Anything that merges, rebases or pushes in a repo takes the repo lock first: `agent-queue-merge-pr`, and `agent-queue-push-prs` once it adopts the same helper.

- Lock is a directory `~/.agent-queue/locks/<owner>__<repo>.lock`, created with `mkdir` (atomic on macOS, no `flock` needed).
- It holds a file `owner` with the pid, the job name and the start time.
- A lock whose pid is no longer alive is stale: the next taker logs it and replaces it.
- A taker that finds a live lock polls every 30 seconds for up to the same timeout as the CI wait, then fails with a notification, so a hung job cannot wedge a repo forever.
- The lock is released in an `EXIT` trap, so a failure or `SIGTERM` still frees it.

The runner's serial execution already prevents two queued jobs from colliding.
The lock is for the other writers: an interactive Claude, Codex or Cursor session rebasing or pushing the same repo while a merge job runs.
Such a session only honours the lock if it calls the helper, so a later step is a `block-risky-bash.js` rule that refuses `git push` or `gh pr merge` in a repo whose lock is held by another pid.

## CI timeout learned from history

The wait for CI must outlast a normal run but not hang on a stuck one, and runtimes differ a lot between repos.

- **First merge in a repo:** query the last 45 days of completed workflow runs (`gh run list --json headSha,startedAt,updatedAt,conclusion,createdAt --created '>=<today-45d>' --limit 200`), group them by `headSha`, and take each commit's wall-clock as latest `updatedAt` minus earliest `startedAt` across its runs (a commit's workflows run in parallel, so one workflow's duration understates it). Average over commits whose runs all concluded `success`.
- **Where it is stored:** `~/.agent-queue/ci-stats/<owner>__<repo>.json`. JSON, because `jq` is installed, the file is tiny and one repo is one file.

  ```json
  {"repo": "owner/name", "avgSeconds": 412, "samples": 38, "windowDays": 45, "computedAt": "2026-12-02T18:40:00+02:00"}
  ```

- **Later merges in the same repo:** read the file and reuse `avgSeconds`; no query. If `computedAt` is more than 45 days old, recompute and overwrite it first.
- **Timeout value:** `max(avgSeconds * 2, 600)` seconds. The factor of 2 and the 10-minute floor are my choice, since "use the average" alone would time out roughly half of all healthy runs. Adjust in the open questions below.
- **No usable history** (fewer than 5 samples, or no Actions): use a fixed 20-minute timeout and do not write the file.
- The same timeout covers the second wait, for CI on the base branch after the merge.

## Procedure

Every step that fails stops the job, files it under `failed/`, raises a macOS notification and releases the lock. Nothing is retried silently.

1. **Validate, lock, announce.** Check arguments, take the repo lock, load or compute the CI timeout, then send the start alert, a macOS notification naming the repo, PR number and `--from` label, and log a `start` event.
2. **Read the PR, fresh.** `gh pr view <n> --repo <r> --json state,isDraft,baseRefName,headRefName,headRefOid,mergeStateStatus,mergeable`, fetched individually (bulk `mergeable` returns `UNKNOWN`). Require `state == OPEN`, not a draft, `author.login == RonenMars`, and `isCrossRepository == false`. Refuse if the head branch equals the base branch.
3. **Hours rule.** `gh repo view --json visibility`: PRIVATE or INTERNAL, or a repo in the policy's `push_anytime` list, has no hours. A public repo, or one whose visibility cannot be read, is held Sun–Thu 09:00–18:29 and the job fails with "held" rather than waiting. Merging and the rebase push both count.
4. **Find the worktree.** A worktree of the repo under `~/dev/worktrees/<repo>/` whose branch equals `headRefName`. If none exists, fail; the script never creates one and never touches the main checkout. Every git command is `git -C <worktree>`. A dirty tree fails.
5. **Bring the branch up to date.** If `mergeStateStatus` is `BEHIND` (or the base moved):
   1. `git fetch origin`, then `git rebase origin/<base>`.
   2. On any conflict: `git rebase --abort`, fail. The script never resolves conflicts.
   3. Re-read the PR state, then `git push --force-with-lease=<head>:<oldsha> origin <head>`. A rejected lease fails the job.
   4. If a ruleset requires signed commits, the rebased commits are unsigned and the PR would sit `blocked`; detect `mergeStateStatus == BLOCKED` once CI is green and fail instead of merging; a required check still running also reads as `BLOCKED`, so the check waits for CI (changed 2026-12-15, after it failed a chain of ten merges). (`docs/claude-code/signed-commit-branches.md`.)
6. **Wait for CI on the new head.** Poll `gh pr checks <n>` every 30 seconds until every check is `pass`, up to the timeout. The check list must be non-empty and its commit must equal the pushed sha: one green `security/snyk` alone is not a passing suite. Any `fail` stops at once; a timeout fails.
7. **Re-check freshness.** If the PR is `BEHIND` again (the base moved while waiting), go back to step 5, at most twice, then fail.
8. **Merge.** `gh pr merge <n> --squash --match-head-commit <sha>`. Not `--auto`, not `--admin`; `--match-head-commit` refuses the merge if the head changed since CI went green.
9. **Verify the merge.** `gh pr view <n> --json state,mergedAt,mergeCommit`: require `MERGED`, and record the merge commit sha.
10. **Verify main.** Poll the workflow runs on the base branch for that merge commit (`gh run list --branch <base> --commit <sha>`) until they all conclude, up to the timeout. Require `success`. A failure here is reported loudly and left for you: the script never reverts. Repos using semantic-release also create a `chore(release)` commit after a `feat:` or `fix:` merge; only the squash commit's own runs are checked.
11. **Record and release.** Log the PR, shas, durations and result to `~/.agent-queue/logs/<job>.log`; release the lock.

## Incident 2026-12-09: every merge job stopped at the PR lookup

All real `merge-pr` jobs logged `STOP: no open PR for branch ...` although the PRs existed, and none had ever succeeded (0 in `done/`, 6 in `failed/`).
The cause was the wrapper `gh() { "$GH" "$@"; }` with `GH` defaulting to `gh`: bash resolves the expanded name `gh` to the function again, recurses until it crashes with a segmentation fault (exit 139), and `2>/dev/null` hid the crash, so the empty result read as "no open PR".
The suite always sets `GH` to the fake's absolute path, so it never exercised the default; that is the real-`gh` gap this document already lists under the verification plan.

- `GH` now defaults to `/opt/homebrew/bin/gh`, as `GIT` already does, and a suite case fails if the default goes back to a bare `gh`.
- The lookup keeps gh's exit code and stderr and puts them in the STOP line, so a transient API or auth failure can no longer pass as "no open PR".
- Other jobs that call `gh` as a plain command are unaffected; only this script defines the wrapper.

## Not in scope

- Resolving rebase conflicts, retrying a failed CI run, or reverting a bad merge.
- Redating commits. A rebase gives the commits a new committer date (now), and a commit already on a remote is never redated by policy, so the evening redate does not apply to a merge job.
- Merging several PRs in one job. Chain jobs instead.
- A `codex exec` driver.

## Verification plan

Per the specced-work rule: failing tests first, then implement, then break each non-trivial line once and confirm a test fails.

- A fake `gh` on `PATH` returns canned JSON for each call, and a throwaway repo with a local bare remote carries real `git` behaviour (rebase, conflict, lease rejection).
- Cases: not OPEN; draft; public repo inside the held window; no matching worktree; dirty tree; already up to date; BEHIND with a clean rebase; BEHIND with a conflict (rebase aborted, nothing pushed); lease rejected; empty check list; one failing check; CI timeout; BEHIND again after waiting; head moved before merge; merged but main CI red; live lock held by another pid; stale lock replaced; first run writes the stats file, second run reads it without querying.
- Not verifiable in a sandbox: real `gh` against GitHub, commit signing under launchd (the same gap `docs/tools/agent-queue.md` lists for the redate), and a real ruleset that blocks on signatures.

## Open questions

1. Timeout formula: `max(2 × average, 10 minutes)` is my default. Say if you want 1.5× or a different floor or cap.
2. Resolved: recompute once the file is older than 45 days.
3. Resolved: the `block-risky-bash.js` lock rule is built together with the script.
4. Resolved: a macOS notification at start; no per-merge email; the activity log plus a daily email report instead.
5. Resolved: build order is the runner change first as its own change, then the merge script and the lock helper, then the hook rule, then the activity log writers and the daily report.
6. Resolved: a fixed time, twice a day, 20:00 and 23:30.
7. Resolved 2026-12-02: a one-off launchd job ran `claude -p` with only `ToolSearch` and `mcp__claude_ai_Gmail__send_message` allowed and sent an email in 11 seconds (message id `1a237d4f960564af`); the mail arrived at 19:37. Not tested: after a reboot, a long sleep or token expiry, which is what the macOS-notification-plus-saved-report fallback covers.
