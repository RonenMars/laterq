---
title: "Agent Queue Merge Job Design"
doc_type: plan
topic: automation
status: draft
summary: "Design for a guarded, queued PR merge script (rebase, wait for CI, squash-merge, verify main) with a per-repo lock and a per-repo CI timeout learned from history."
---

# Agent queue: guarded merge job

Status: design only, nothing built. Builds on `docs/tools/agent-queue.md` (runner, `agent-queue-push-prs`) and `docs/tools/agent-queue-phase2-design.md` (`later`).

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
| Lock for interactive sessions | The `block-risky-bash.js` rule is built together with the script, not later. |

Consequences worth knowing:

- `--from` is a label, not authentication, so any agent that can run a shell can queue a merge. The script must therefore take the repo and PR number as literal, regex-validated arguments and log who queued it.
- The runner is serial, so a job that waits 20 minutes for CI delays every other queued job, in every repo, for those 20 minutes. This also exceeds the global "stop and report past ~4 minutes" rule; the blocking wait is the accepted exception for queued jobs only.
- The global rules say never `--force`. A rebased PR branch cannot be pushed without it, so this design makes one scoped exception: `--force-with-lease=<head>:<sha>` on the PR's own head branch, never the base branch, only after confirming the PR is still OPEN.

## Entry point

```bash
later --run merge-pr --repo <owner/name> --pr <number> [--at HH:MM] [--depends-on <job>]
```

`--run` accepts only names from a short registry inside `bin/later` (first entry: `merge-pr`), the way `--cwd` is pinned to `~/dev/worktrees`.
It writes a job whose body is `~/dotfiles/bin/agent-queue-merge-pr --repo <owner/name> --pr <number>`.
`--repo` must match `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$` and `--pr` must be digits.
To merge several PRs, queue one job each and chain them with `--depends-on` in dependency order; the runner then merges them one after another.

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

1. **Validate and lock.** Check arguments, take the repo lock, load or compute the CI timeout.
2. **Read the PR, fresh.** `gh pr view <n> --repo <r> --json state,isDraft,baseRefName,headRefName,headRefOid,mergeStateStatus,mergeable`, fetched individually (bulk `mergeable` returns `UNKNOWN`). Require `state == OPEN` and not a draft.
3. **Hours rule.** `gh repo view --json visibility`: PRIVATE or INTERNAL, or `owner/public-repo`, has no hours. A public repo, or one whose visibility cannot be read, is held Sun–Thu 09:00–18:29 and the job fails with "held" rather than waiting. Merging and the rebase push both count.
4. **Find the worktree.** A worktree of the repo under `~/dev/worktrees/<repo>/` whose branch equals `headRefName`. If none exists, fail; the script never creates one and never touches the main checkout. Every git command is `git -C <worktree>`. A dirty tree fails.
5. **Bring the branch up to date.** If `mergeStateStatus` is `BEHIND` (or the base moved):
   1. `git fetch origin`, then `git rebase origin/<base>`.
   2. On any conflict: `git rebase --abort`, fail. The script never resolves conflicts.
   3. Re-read the PR state, then `git push --force-with-lease=<head>:<oldsha> origin <head>`. A rejected lease fails the job.
   4. If a ruleset requires signed commits, the rebased commits are unsigned and the PR would sit `blocked`; detect `mergeStateStatus == BLOCKED` after the push and fail instead of merging. (`docs/claude-code/signed-commit-branches.md`.)
6. **Wait for CI on the new head.** Poll `gh pr checks <n>` every 30 seconds until every check is `pass`, up to the timeout. The check list must be non-empty and its commit must equal the pushed sha: one green `security/snyk` alone is not a passing suite. Any `fail` stops at once; a timeout fails.
7. **Re-check freshness.** If the PR is `BEHIND` again (the base moved while waiting), go back to step 5, at most twice, then fail.
8. **Merge.** `gh pr merge <n> --squash --match-head-commit <sha>`. Not `--auto`, not `--admin`; `--match-head-commit` refuses the merge if the head changed since CI went green.
9. **Verify the merge.** `gh pr view <n> --json state,mergedAt,mergeCommit`: require `MERGED`, and record the merge commit sha.
10. **Verify main.** Poll the workflow runs on the base branch for that merge commit (`gh run list --branch <base> --commit <sha>`) until they all conclude, up to the timeout. Require `success`. A failure here is reported loudly and left for you: the script never reverts. Repos using semantic-release also create a `chore(release)` commit after a `feat:` or `fix:` merge; only the squash commit's own runs are checked.
11. **Record and release.** Log the PR, shas, durations and result to `~/.agent-queue/logs/<job>.log`; release the lock.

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
4. Because queueing is the approval and `--from` is unauthenticated, do you want the script to log a notification when it starts, so a merge you did not queue is at least visible as it happens?
