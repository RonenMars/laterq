---
title: "Agent Queue"
doc_type: reference
topic: automation
status: active
summary: "A launchd-driven queue of timed shell jobs. later queues, lists, moves, and cancels jobs; --run covers scoped push-prs, fork-pr and merge-pr; --kind web-test runs a prompt with Chrome tools only; --token limits a remote caller by the policy file; the MCP door at later.example.com lets a Cloudflare Access service token, or the owner signed in through Access managed OAuth from claude.ai, reach later through later intake."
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
| `bin/agent-queue-fork-pr` | Forks a repo you cannot push to, then hands one worktree to `push-prs --fork` (see `agent-queue-fork-pr`) |
| `bin/agent-queue-lock` | Per-repo lock (`take`, `release`, `status`) for anything that merges, rebases or pushes in a repo; a dead owner's lock is replaced |
| `bin/agent-queue-merge-pr` | Merges one PR: checks it is yours, open and not a draft, applies the push hours, rebases a BEHIND branch in its worktree and pushes with a lease on the PR head, waits for CI, squash-merges, verifies the merge and CI on the base branch; design in `agent-queue-merge-design.md` |
| `bin/later` | Queues a Claude Code prompt task (`--cwd` inside `~/dev/worktrees`), a registered script (`--run merge-pr` / `--run push-prs` / `--run fork-pr`) a kind task (`--kind web-test`, `--kind web-accounts`, see Job kinds) or a deploy (`--deploy <name>`, see Deploys); `--review` holds a job, prompt or `--run`, in `inbox/` for `/inbox`; `later list`, `later move` and `later cancel [--chain]` are the operator surface; `--token <name>` queues, moves or cancels as a remote caller (see Tokens); the `later` skill (`skills/later/`) teaches Claude Code, Codex and Cursor the command |
| `~/.config/laterq/policy.json` (template: `config/agent-queue/policy.example.json`) | `deploys`: the named deploy commands (see Deploys). `kinds`: the job kinds `later --kind` accepts (per kind, the browser name and `deviceId`, the hosts it may open and the Chrome tools it gets). `tokens`: what each remote caller may queue (see Tokens) |
| `bin/agent-queue-door.mjs` | The MCP door (see MCP door): an MCP server over HTTP that checks the Access JWT and drops each tool call as a request file; `verify` checks one JWT for `later intake` |
| `bin/agent-queue-door` | `up` / `down`: runs the door in a locked-down container on `127.0.0.1:8795` |
| `bin/agent-queue-web.mjs` | The queue web app on `127.0.0.1:8796` (see Web page) |
| `LaunchAgents/com.ronenmars.agent-queue-web.plist.tmpl` | Keeps the web app running (KeepAlive) |
| `LaunchAgents/com.ronenmars.agent-queue-intake.plist.tmpl` | Runs `later intake` when a request file lands, and every 60s |
| `bin/agent-queue-git` | The single git actions (see Git actions) |
| `bin/agent-queue-deploy` | Runs one deploy command the policy lists, in its dir, unless the push hold applies to the dir's repo (see Deploys) |
| `bin/agent-queue-chrome-gate` | Hook of a kind job: refuses every tool until the job has selected the kind's browser, any other browser, and `navigate` to a host outside the kind's list |

## A job

One shell script named `<YYYY-MM-DDTHH-MM>_<slug>.job` (local time) in `~/.agent-queue/pending/`.
The runner claims it with an atomic `mv` to `running/`, runs it, and files it under `done/` or `failed/`; output goes to `logs/<name>.log`.
A failure raises a macOS notification.

```bash
later --run push-prs --only tb-mobile/pr1726 --at 18:40 --from cursor
```

Queued prompt runs use `--permission-mode dontAsk` and the guard-rail below. A worktree needs no trust entry in `~/.claude.json`: on 2026-12-17 (Claude Code 2.1.348) a prompt job in a fresh, untrusted worktree ran `git status`, `log`, `add` and `commit`, and the commit was signed. See `docs/tools/agent-queue-phase2-design.md`.

A `# depends-on: <job name>` line makes a job wait for that job to reach `done/`, or fail if it fails. A dependency in `cancelled/` is neither: the waiter stays in pending or inbox and does not run.

A job whose time passed while the Mac slept runs on wake. Jobs run concurrently per key: a job's key is its `# repo: <owner/name>` header, or `_default` without one, so jobs for different repos run at the same time while jobs for one key run one at a time in timestamp order, and at most 3 run at once (`AGENT_QUEUE_CAP` changes that).
Each running job has `running/<name>.pid`; a job whose pid is dead after a crash or reboot is moved to `failed/` with a notification on the next tick, so one crash cannot block a key.
The plist sets `AbandonProcessGroup`, which keeps the background jobs alive after the 60-second tick exits; re-run `scripts/install.sh` to pick it up.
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

## npm jobs

Added 2026-12-17, for dependency upgrades (a lockfile that `npm install` did not write fails CI's `npm ci`).
`later --cwd <worktree> --npm "<prompt>"` is a prompt job with the guard-rail above, widened in four places and nowhere else:

| Widening | What it allows |
|---|---|
| Allowlist | `npm install` with or without packages, `npm run lint`, `npm run lint:fix`, `npx vitest run [...]`, `npx ncu [...]` |
| `sandbox.network.allowedDomains` | `registry.npmjs.org` |
| `sandbox.filesystem` | Reads `~/.nvm/versions/node` and `~/.cache/laterq-npm`; writes that cache only (`NPM_CONFIG_CACHE`). Not `~/.npm`: a job that could write it could plant code in `~/.npm/_npx` for a later unsandboxed `npx` to run. `~/.npmrc` stays hidden (`NPM_CONFIG_USERCONFIG=/dev/null`), so no registry token is readable and private packages do not install |
| Budget | Up to `NPM_MAX_BUDGET` (20) instead of 5 |

The job puts the newest `~/.nvm/versions/node/v*/bin` first on `PATH` and adds a line to the prompt asking for bare commands: the allowlist approves whole commands, so `npm install | tail` is refused.
`later` writes `npm=` and `hosts=` into the job, so an inherited variable cannot widen a plain job. `--npm` is refused with `--token`, `--kind` and `--run`, and the door has no field for it.

**Known and accepted: the sandbox is the limit, not the allowlist.** `npm run` and `npx vitest` run code the job can edit (package.json scripts, configs), and `npm install` runs packages' install scripts.
All of it runs inside the sandbox above: no other host, no home outside the worktree, the git dir, node and the jobs' cache, and no write outside the worktree and that cache.
What a job leaves behind is its worktree's `node_modules` and the jobs' cache, which only the next npm job reads. Review the diff before the chained push, as for any prompt job.
The fixed lists suit threadbase-website; widen `NPM_TOOLS` or `NPM_HOSTS` in `bin/later` for another repo.
Verified 2026-12-17 on threadbase-website with a real job: `npm install` (through the sandbox proxy, with npm 11 blocking four packages' install scripts), `npm run lint`, `npx vitest run` (341 tests) and `npx ncu` pass; `npm run build` is refused.
`next build` cannot run in the sandbox anyway: Turbopack checks Google Fonts' certificates through `trustd`, which only `sandbox.enableWeakerNetworkIsolation` opens, and with that set the job's Bash calls were refused.

## Job kinds

Added 2026-12-10. A kind is a third job shape beside the prompt job and the script job: a prompt that gets a fixed set of tools instead of a worktree.
The kinds live under `kinds` in `~/.config/laterq/policy.json` (until step 4 of the later-queue MCP design, `config/agent-queue/kinds.json`); `later --kind <name> "<prompt>"` refuses a name that is not in it and lists the ones that are.
Two kinds exist: `web-test`, a prompt that works in one Chrome browser, on local pages only, and `web-accounts` (added 2026-12-11, step 7 of the design), the same shape in a profile signed in to the sites the owner chose (see below).

```bash
later --kind web-test --at 21:15 --from cursor "Open http://localhost:3000/ and check that a note can be added, edited and deleted"
```

A kind takes a prompt only: no `--cwd`, no `--run` and none of its options. `--at`, `--from`, `--depends-on`, `--budget` and `--review` work as for a prompt job.
The job carries a `# kind:` header and no `# repo:`, so kind jobs share the `_default` key with prompt jobs and run one at a time.

### The kinds in the policy file

```json
{ "kinds": { "web-test": {
    "browser": { "name": "Jobs", "deviceId": "00000000-..." },
    "hosts": ["localhost", "127.0.0.1"],
    "tools": ["list_connected_browsers", "select_browser", "navigate", "..."] } },
  "tokens": {} }
```

- `browser.deviceId` is the id of the one browser the job may use, and `browser.name` is what the job and its error messages call it. While the id is empty `later --kind web-test` refuses, so emptying it turns the kind off.
- `hosts` are the only hosts `navigate` may open, on any port, over http or https.
- `review: true` holds every job of the kind in `inbox/`, whoever queued it and whatever its token says; a value that is not a boolean is refused.
- `tools` are Chrome tool names; the job gets these and nothing else. `javascript_tool`, the upload tools, `gif_creator`, `switch_browser` and `browser_batch` are left out on purpose.

`later` copies these values into the job's command line and hook command, so it accepts plain characters only (letters, digits, `.`, `-`, `_`) and refuses the kind otherwise.

### web-accounts

A `web-accounts` job works like a `web-test` job, in its own Chrome profile (`JobsClaudet` on the owner's Mac, chosen 2026-12-11), which is signed in only to the sites these jobs may use. Its policy entry says `review: true`, so every job waits for `/inbox`.
It ships with no hosts: `later --kind web-accounts` refuses ("has no hosts yet") until you list the sites in `hosts`, which turns the kind on.
A job never types a password: a sign-in page stops it, and you sign in to the profile by hand.
The limits below apply as they are, with one difference: a link that leaves the listed hosts lands in a profile that holds only the logins you gave it.

### What a web-test job can do

The job runs the pinned `claude` from `/var/empty` with `--chrome --restricted --strict-mcp-config --tools '' --allowedTools <the kind's Chrome tools> --permission-mode dontAsk`, a budget, and its own settings.
It has no file tools, no shell and no other MCP server; a tool off the list is denied, not prompted.

Those settings hold one hook, `bin/agent-queue-chrome-gate`, on every tool call:

- Before the job has selected the kind's browser, every tool is refused except `list_connected_browsers` and `select_browser` with that `deviceId`.
- `select_browser` with any other id, `switch_browser` and `browser_batch` (a batch can carry a `navigate`) are always refused.
- The selection counts only once the tool has succeeded: asking for it, or a failed call, opens nothing.
- `navigate` is refused unless the URL is http or https on a listed host; a URL with user info, a backslash or a non-numeric port is refused. `back` and `forward` pass.
- A tool that is not a Chrome tool, an event it does not expect, or input it cannot read is refused.

A job that ends without having selected its browser fails, whatever `claude` returned: `claude -p` exits 0 even when every call was refused.

### Limits that are accepted

- **`navigate` is the only URL check.** A link click or a redirect can still leave the listed hosts, and nothing else stops the job there. The design called for a Chrome profile with no logins (`jobs-test`), so that a page the job should not have opened has nothing to act on. On 2026-12-10 the user chose the existing `Jobs` profile instead, which holds logins: a `web-test` job that follows a link off localhost lands in a browser where those sites are signed in. Queue only prompts about your own local pages, hold anything else with `--review`, and move to a no-login profile (below) to get the limit back.
- **The job can list every connected browser** (name and id), since it has to find its own.
- **The browser pick is shared.** `select_browser` writes the chosen browser to `chromeExtension` in `~/.claude.json`, the same key interactive sessions read. Seen on 2026-12-10: after a `web-test` job the key held the job's browser, so the next interactive session that uses Chrome drives the `Jobs` profile until it selects its own browser again (`select_browser`, or "use my main browser"). No flag or setting gives a headless run its own pick.
- **Chrome must be running** with the kind's profile window open and its Claude extension signed in to the same account; otherwise the job fails with "the job never selected the Jobs browser". Chrome tools need a `/login` session, not an API key or a `setup-token`.
- A login page, a CAPTCHA or a JavaScript dialog stops a run. A job never types a password.

### Changing the browser

1. Open a window of the Chrome profile to use; it needs the Claude extension, signed in with the same Claude account. For the no-login limit, add a new profile (`jobs-test`) and sign in to nothing else there.
2. Ask a Claude Code session to list the connected browsers; the id that appears when the window opens is the one. The same id sits in that profile's `Local Extension Settings` folder, which tells two browsers apart.
3. Put it in `browser.deviceId`, and the profile's name in `browser.name`, under `kinds` in `~/.config/laterq/policy.json`.

### Verified and not

`scripts/test-agent-queue-chrome-gate.sh` runs the gate against hand-made hook input; `scripts/test-later-run.sh` queues kind jobs, runs one against a stub `claude` that drives the job's own hook commands, and asserts the flags, the settings and the gate's answers.
A mutant check broke each rule once (72 mutants over `later` and the gate): all were caught, two only after a test was tightened.

A real run (2026-12-10) of a job whose browser was not connected: `tabs_context_mcp` and `navigate` came back with the gate's "first call select_browser" refusal, and the job failed with exit 1.
A rehearsal the same day went through the real queue: a job queued with `later --kind web-test`, its kinds file pointed (through the `AQ_KINDS` test override, now `AQ_POLICY`) at a browser that was already connected, was started by the launchd runner on the next tick and finished in 49 seconds. The test page's server recorded a POST (`alpha`), a PUT (`beta`) and a DELETE, all from the browser.

The real run, also 2026-12-10, used the tracked kinds file and the `Jobs` profile: queued at 11:34:56, started by the launchd runner on the next tick, done by 11:35:53, with the same POST, PUT and DELETE in the server's log, and the tab it opened closed again.

Not verified: whether a browser's `deviceId` survives a Chrome restart or an extension update; a job that starts while the profile's window is closed (expected: it fails with the "never selected" message); and a real job trying another browser or another host, which the model declined to attempt, so those refusals rest on the tests.

## Deploys

Added 2026-12-11 (step 7). A deploy is a command the policy file names, never a prompt and never a model:

```json
{ "deploys": { "site": { "dir": "/Users/you/dev/site", "cmd": ["/opt/homebrew/bin/vercel", "deploy", "--prod"] } } }
```

```bash
later --deploy site --at 21:00 --from cursor
```

- `later --deploy <name>` checks the entry (a plain-word name, an existing absolute `dir`, `cmd` a non-empty list of strings) and copies `dir` and every word of `cmd`, quoted, into the job: `/inbox` shows, and approval runs, exactly that command. Editing the policy later does not change a queued job.
- A deploy always lands in `inbox/`, with or without a token, and a token must list `deploy` in `allow`. The MCP door does not queue deploys.
- The job carries `# run: deploy` and `# repo: <owner/name>` from the dir's origin, so it runs one at a time with that repo's merges and pushes.
- `bin/agent-queue-deploy` reads the dir's repo when the job runs. A PRIVATE or INTERNAL repo, or one in `push_anytime`, has no hours. A public repo, one whose visibility `gh` cannot read, or a dir with no origin, is held 09:00-18:29 Sunday to Thursday: the job stops with exit 1, runs nothing and lands in `failed/` with "held"; queue it again for 18:30 or later.
- The command runs in `dir` with the runner's PATH (`/opt/homebrew/bin`, `~/.local/bin`, the system dirs), so give `cmd[0]` as an absolute path when the tool lives elsewhere (an nvm global, for one). Its exit code is the job's; the activity log gets `deployed` or `failed`.

`scripts/test-agent-queue-deploy.sh` (21 checks) runs it against a fake `gh`: the hold edges (Thursday 18:29 and 18:30, Sunday 08:59 and 09:00, Friday and Saturday), PRIVATE, INTERNAL, an unreadable visibility, no origin, `push_anytime`, the working dir and the exit code. `scripts/test-later-run.sh` checks the queueing (252 checks in all). A mutant check broke each new rule once (23 mutants over `later` and the deploy script): all were caught, two only after a test was added.
Verified live 2026-12-11: a `vercel redeploy <domain> --environment production` entry, with `cmd` naming nvm's `node` and the CLI's `vc.js` by absolute path, ran from `/inbox` approval to an aliased, Ready production deployment in 82 seconds, and logged `deployed`. A redeploy rebuilds the live commit, so it never ships a stale local checkout, which `vercel deploy --prod` would.

## Named commands

`deploys` in the policy file takes any fixed command, not only a deploy (tests, a build, a report script):

1. Add an entry to `~/.config/laterq/policy.json`, under `deploys`: a plain-word name, an absolute `dir`, and `cmd` as a list with one word per item.
2. Queue it with `later --deploy <name> [--at HH:MM]`.
3. Approve it in `/inbox`; it runs at its time, or at once if the time has passed.

```json
"site-tests": { "dir": "/Users/you/dev/site", "cmd": ["/bin/bash", "scripts/test.sh"] }
```

It keeps the deploy rules above: it always waits for `/inbox`, takes no arguments at queue time, is held in the push hours of the dir's repo, cannot be queued through the MCP door, and is logged as `deployed` or `failed`.
No shell is involved, so a pipe or `&&` needs a script file that `cmd` names.
A command that needs arguments on each run needs its own `--run` type: a `bin/agent-queue-<name>` script, a `RUNS` entry and argument checks in `bin/later`, and a test.

## `agent-queue-push-prs`

Dry run unless `--apply`. For each matching worktree under `~/dev/worktrees/<repo>/<slug>` with unpushed commits it applies the push-hours table in `ai-tools/claude/CLAUDE.md`:

- private or internal repo, Fri/Sat, or Sun–Thu before 09:00: push as is
- public or unreadable repo, Sun–Thu 09:00–18:29: held
- same, Sun–Thu from 18:30: redate (author and committer date, 10–55 minute gaps, none before 18:30), then push

`--only <repo>/<slug>` (repeatable) and `--worktree <path>` (repeatable) limit the run to those worktrees; a missing one is an error. With neither flag it still scans every worktree, which is why `later --run push-prs` requires a filter — queueing the unscoped sweep would push every held branch at 18:30. `AQ_ROOT` remains a test override, not the way to scope a job.

It then opens the PR with `gh pr create --fill-first`. It skips main/master, a branch whose PR is MERGED or CLOSED, stacked branches, and a dirty tree when a redate is due. It never merges or deploys.

Queue it with `later --run push-prs --only <repo>/<slug> [--only ...] [--at HH:MM] [--from <who>] [--depends-on <job>]`. The job body is `agent-queue-push-prs --apply --only …`. If every selected worktree has the same GitHub origin, the job gets a `# repo: <owner/name>` header so the runner serialises it with merge jobs for that repo; the repo lock still serialises a hand-written job that has no header.

## `agent-queue-fork-pr`

Opens a PR to a repo you cannot push to, from one worktree of a clone of it.

```bash
later --run fork-pr --only <repo>/<slug> [--at HH:MM] [--from <who>] [--depends-on <job>] [--review]
```

`--worktree <path>` works in place of `--only`; exactly one of the two.
The job does a `push-prs --fork` dry run first and stops with nothing forked if no push is due (held, skipped or nothing unpushed), which fails the job.
If the clone has no `upstream` remote it runs `gh repo fork --remote`, which makes your fork `origin` and renames the original `upstream`, for the whole clone and all its worktrees.
`push-prs --fork` then applies the usual push hours to the original repo's visibility, pushes the branch to your fork and opens `<you>:<branch>` against the original repo, titled from the branch's first commit.
It redates only commits that are on no remote.
An `origin` that is already yours, with no `upstream`, is refused: use `push-prs`.
Through the MCP door it needs a token that allows `fork-pr` (see MCP door, Git scripts).

`scripts/test-agent-queue-fork-pr.sh` (20 checks) runs it against two local bare repos and a fake `gh`. Not verified against GitHub.

## Git actions

`later --run <action>` queues one git action, run by `bin/agent-queue-git`.

| Action | Options | What it does |
|---|---|---|
| `commit` | `--only --message` | Commits what is staged, else every tracked change; never an untracked file |
| `amend` | `--only [--message]` | Amends `HEAD`, only while it is on no remote |
| `revert` | `--only --commit` | Commits the reverse of a commit, titled `revert: <subject>` |
| `cherry-pick` | `--only --commit` | Applies a commit to the branch |
| `sync` | `--only` | Fetches, fast-forwards `main`, rebases the branch's unpushed commits on it |
| `branch` | `--only --branch` | Creates the branch and the worktree `<repo>/<slug>` from the default branch |
| `tag` | `--only --tag` | Tags a `HEAD` that is already pushed and pushes the tag; a tag can start a release in some repos |
| `close-pr` | `--repo --pr` | Closes your own open PR and keeps its branch |
| `delete-branch` | `--repo --branch` | Deletes a remote branch whose exact tip is the head of a merged or closed PR of that repo |
| `edit-pr` | `--repo --pr --message` | Sets your PR's title to the message's first line and, when there is more, its body to the rest |
| `comment-pr` | `--repo --pr --message` | Comments on your PR in a repo you own |
| `draft-pr`, `ready-pr` | `--repo --pr` | Marks your open PR a draft, or ready for review |
| `reopen-pr` | `--repo --pr` | Reopens your closed PR |
| `rerun-ci` | `--repo --pr` | Reruns the failed `pull_request` workflow runs of your open PR's head, never a push or deploy workflow |
| `status` | `[--only]` | Read only: worktrees with unpushed or uncommitted work, as of the last fetch, and your open PRs with their CI, logged and emailed to you |

`--only` is `<repo>/<slug>` under `~/dev/worktrees`; `commit`, `amend`, `revert`, `cherry-pick` and `sync` refuse a branch that is `main`, `master` or the default.
Nothing here removes work that exists nowhere else: there is no force push, reset, worktree removal or local branch or tag deletion.
A conflict aborts and leaves the worktree as it was, and `sync`, `revert` and `cherry-pick` refuse a dirty one.
`delete-branch` also refuses the default branch and a branch that an open PR uses as head or base, and its delete fails if the branch moved after the checks; the job log names the old tip.
`tag`, `delete-branch`, `rerun-ci` and every `-pr` action keep the push hours.
The `status` report is written to the job's log on the Mac (`~/.agent-queue/logs/`), which the door does not serve, and mailed to you through `agent-queue-report --send`.
The mail links each PR without its title.
Repos whose owner is in the policy's `status_mail_skip` stay in the log only, and the mail says how many were left out; an unreadable policy mails nothing.
A token needs the action's name in `allow`.

`scripts/test-agent-queue-git.sh` (67 checks) runs them against local bare repos and a fake `gh`. Not verified against GitHub.

## Install

`scripts/install.sh` copies `config/agent-queue/policy.example.json` to `~/.config/laterq/policy.json` when that file is missing, renders the LaunchAgent plists with this checkout's path, writes them to `~/Library/LaunchAgents` and bootstraps them.
It also links `skills/later`, the skill that teaches an agent the command, into the Claude Code, Codex, Cursor and Copilot skills directories that exist. Re-run it after moving the checkout.

```bash
scripts/install.sh
launchctl print gui/$UID/com.ronenmars.agent-queue | grep -E 'state|run interval'
bin/agent-queue-door up      # the MCP door: docker, --restart unless-stopped
```

## Verified and not

Tested in a throwaway repo with a local bare remote: the runner moves due, failing and future jobs to `done/`, `failed/` and `pending/`; the push script holds a public repo at 10:40, redates three commits at a simulated Wednesday 21:15 (new dates 20:22, 20:43 and 21:10, author equals committer, pushed), keeps the original date for a private repo, and skips stacked and dirty branches.

The runner and the push/merge scripts source `shell/ssh-agent-init.sh` (override: `AQ_SSH_INIT=`) so a redate under launchd can sign with the same agent a login shell uses. Not verified against GitHub: `gh pr create` and `gh repo view`, since the sandbox remote is not GitHub.

## Merging a PR from the queue

`bin/agent-queue-merge-pr --repo <owner/name> (--pr <number> | --branch <name>)` is a plain job body; queue it with `later --run merge-pr --repo <owner/name> (--pr <n> | --branch <name>) [--at HH:MM] [--from <who>] [--depends-on <job>] [--review]` (`scripts/test-later-run.sh`; the script's own tests are `scripts/test-agent-queue-merge-pr.sh` and `scripts/test-agent-queue-lock.sh`).
`--branch` looks up the open PR for that head when the job runs and stops if there is not exactly one, so a public-repo merge can be queued before 18:30 and chained with `--depends-on` onto a `push-prs` job that will open the PR. `--run` takes a registered script name only (`RUNS` in `bin/later`: `merge-pr`, `push-prs`, `fork-pr`), no prompt and no `--cwd`; arguments are regex-checked, and a merge job file carries `# repo: <owner/name>` so the runner serialises jobs per repo. Two merges are two jobs: queue the second with `--depends-on` the first.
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

## List, move and cancel

`later list` prints one JSON object per line for every job in `pending/`, `inbox/`, and `running/` (running is read-only), then for the jobs that landed in `done/` or `failed/` in the last 24 hours. `cancelled/` is not listed. Fields:

- `name`, `pile`, `due` (stamp from the filename), `kind` (`prompt`, a `--run` name or a `--kind` name).
- `waiting_on_cancelled`: the dependency is in `cancelled/`. `waiting_on_dependency`: the job has a dependency that is not in `done/` (still queued, running, failed or cancelled), so the runner will not start it yet.
- When the job file has them: `repo`, `depends_on`, `from` (the `--from` label), `budget_usd` (a number), `cwd` (a prompt job's worktree), `token` (the `--token` it was queued with).
- `finished`, for `done/` and `failed/` only: local `YYYY-MM-DDTHH:MM` when the runner renamed the job into that pile. It is the file's ctime, because a rename keeps the mtime (checked on this Mac's APFS on 2026-12-10); anything that later changes the file's inode, such as a `chmod`, moves it.

`later list --pile pending|inbox|running|done|failed` prints one pile only; `done` and `failed` still mean the last 24 hours. Prompt text never appears in list output.

`later move <job> --at HH:MM|YYYY-MM-DDTHH:MM` gives a pending or inbox job a new due time. The due time is the file name's stamp, so a move is a rename within the same pile (`inbox/` stays held), keeping the slug and the random suffix; `--at` reads the same as when queueing (`HH:MM` already passed today means tomorrow). It refuses a job in `running/` or not queued, a missing or bad `--at`, and a new name that already exists in any pile. Moving to the job's own time changes nothing. Activity event: `moved`, with the new name as `job` and `from <old name>` as `detail`.

A dependent finds its dependency by file name, so after the rename `move` rewrites the `# depends-on:` header line of every pending or inbox job that named the old file (the first such line only, so a prompt that quotes the text is left alone). Each dependent is taken out of its pile while it is rewritten, so `/inbox` or `cancel` cannot catch it half-written; one that `/inbox` or `cancel` takes first is skipped and keeps the old name. Dependents keep their own times, and a dependent due before its dependency's new time waits for it, as before. Finished and cancelled jobs are history and are not rewritten. Added 2026-12-10 (stage 1, step 3 of the later-queue MCP design).

`later cancel <job>` moves a job from `pending/` or `inbox/` to `cancelled/` with an atomic `mv`. Success is: gone from pending and inbox, present in `cancelled/`, activity event `cancelled`. It is not filed as `failed/` (that would fail waiters) and not as inbox `rejected/` (that is `/inbox` reject). A job already in `running/`, `done/`, `failed/`, or `cancelled/` is refused; the runner winning the claim is the same refusal. Cancel never kills a running job.

`later cancel <job> --chain` also cancels still-queued (pending or inbox) dependents, found by a forward scan of `# depends-on:`. A descendant already in `running/` is skipped.

Any agent that can enqueue with `later` can list, move and cancel. `--from` is still a label, not permission. With `--token`, move and cancel take only that token's jobs (see Tokens).

## Web page

`web/` is a Vite + React operator console. `node bin/agent-queue-web.mjs` serves it at `http://127.0.0.1:8796` (`AQ_WEB_PORT` to change it), for the owner on this Mac, after `npm --prefix web ci && npm --prefix web run build`, which `scripts/install.sh` runs. `scripts/install.sh` installs `com.ronenmars.agent-queue-web` so launchd keeps that process up. `npm --prefix web run dev` runs Vite on 5173 with the API on 8796 and is for development, not the agent. Added 2026-12-15; the React app 2026-12-16.

- `GET /api/jobs` is `later list` as `{generated_at, jobs: [...]}`, the shape the MCP door's `list_jobs` returns. A failing `later list` is a 500 with `{error}`.
- `GET /api/log?job=<name>` is the last 64 KiB of `$AGENT_QUEUE_DIR/logs/<name>.log`, what the job printed, with a note when earlier output was cut. A job that never ran has no log (404). The name must be a plain `*.job` name with no slash, so the path cannot leave `logs/` (400 otherwise).
- `GET /api/activity?limit=<n>` is the last n events of `activity.jsonl` (default 500, at most 5000).
- `GET /api/reports` lists `reports/*.md`; `GET /api/reports/<name>` is one file.
- `GET /api/worktrees` lists `<repo>/<slug>` under `~/dev/worktrees` (`AQ_ROOT` to change it).
- `POST /api/jobs` queues through `later`; `POST /api/jobs/<name>/move` and `/cancel` call `later move` and `later cancel`. A POST needs `Origin` of this host (or `AQ_WEB_ORIGINS`, for Vite) and a JSON body. No `--deploy` and no `--token`.
- Any other `GET` is a file of `web/dist` (`AQ_WEB_DIST`), or `index.html` for an app route. Missing `web/dist` is 503.

The board is one column per pile (inbox, pending, running, and done and failed for the last day). Pending jobs are ordered along their `depends_on` chain. A card opens the log, scrolled to its end; open cards stay open across the 10-second refresh. A job page shows the job's fields, its log and its own `activity.jsonl` events. Chains lists every `depends_on` chain in the last-day list, first step on top, and marks where it stopped: its first failed job, or the first that waits on a cancelled one. Activity filters by repo and by caller (`from`). Prompt text never appears, because `later list` does not print it; a log shows only what the job printed.

It listens on `127.0.0.1` only, and it answers only a `Host` of `127.0.0.1` or `localhost` on its port, so another site cannot read the queue through DNS rebinding.

## Tokens

Added 2026-12-10 (stage 1, step 4 of the later-queue MCP design). A token names a remote caller: the MCP door (step 5, see MCP door) authenticates a request and `later intake` passes the caller's name to `later --token <name>`. The name is an identity, not a secret, so it may sit in the tracked policy file. A caller with no `--token` is local and keeps every rule above unchanged.

The `tokens` object of `~/.config/laterq/policy.json` holds one entry per name. Every `--token` the file does not list is refused. Since step 5 it lists one entry, `remote`: prompt jobs only, a $1 cap, held for review.

```json
"tokens": {
  "chat-client": { "allow": ["prompt", "web-test"], "max_budget_usd": 1 },
  "merge-bot": { "allow": ["merge-pr"], "review": false }
}
```

- `allow`: the job types the token may queue, by the name `later list` shows as `kind`: `prompt`, `merge-pr`, `push-prs`, `fork-pr`, or a kind such as `web-test`. A missing or non-list `allow` grants nothing.
- `max_budget_usd`: the token's cap on `--budget`, at most the global $5; without it the global cap applies. It does not apply to `--run` jobs, which spend no model budget. A cap that is not a number or is above $5 refuses the job.
- `access_client_id`: the Client ID of the Cloudflare Access service token that is this caller at the MCP door. An ID no entry names, or that two entries share, is refused.
- `access_email`: the email of a person who signs in through Access (managed OAuth, see Chat clients) and is this caller at the MCP door. Matched exactly, the same refusals as `access_client_id`. An email is matched only against `access_email` and a Client ID only against `access_client_id`.
- `review`: a token's jobs wait in `inbox/` for `/inbox` unless the entry says `review: false` (the boolean). `--review` still holds a job of a `review: false` token.

`later` refuses a token name that is not a plain word (letters, digits, `.`, `_`, `-`), a name the file does not list or lists with a value that is not an object, a job type not in `allow`, and a budget over the cap. A token job carries a `# token: <name>` header line, its `queued` activity event says `token <name>` in `detail`, and `later list` shows the `token` field.

Beside `tokens`, the policy's top-level `push_anytime` lists `owner/name` repos that `push-prs` and `merge-pr` treat as having no push hours, whatever their visibility (default empty; matched exactly).

`later list` ignores tokens: every caller sees the whole queue, which holds no prompt text. `later move <job> ... --token <name>` and `later cancel <job> ... --token <name>` refuse a job that was not queued with that token, and a token taken out of the file can no longer touch its old jobs. A job's token is read from its header lines only, so a prompt line that reads `# token: ...` claims nothing. `cancel --chain --token <name>` skips dependents that are not the token's, along with their own dependents; those stay queued and `list` flags them `waiting_on_cancelled`. A token's `move` still rewrites the `# depends-on:` line of other callers' dependents, as a local move does, so they follow the job to its new name.

Test override: `AQ_POLICY` points `later` at another policy file (it replaced `AQ_KINDS`).

## MCP door

Added 2026-12-11 (stage 1, step 5 of the later-queue MCP design). A remote Claude Code reaches the queue as an MCP server at `https://later.example.com/mcp`. `later` stays the only producer: the door writes request files, and `later intake` turns them into `later` calls.

```
client ──CF-Access-Client-Id/Secret──▶ Cloudflare Access (app "later door (MCP)", service-token policy)
       ──Cf-Access-Jwt-Assertion──▶ tunnel ──▶ 127.0.0.1:8795 door container ──▶ ~/.agent-queue/door/requests/<id>.json
launchd (WatchPaths) ──▶ later intake ──▶ later ... --token <name> ──▶ responses/<id>.json ──▶ door ──▶ client
```

- **Edge.** Access refuses a request without a valid service token or OAuth access token with 401 before it reaches the Mac. The app has two policies: a Service Auth (`non_identity`) rule naming the `later-remote` token, and since step 6 an Allow rule for the owner's email (see Chat clients).
**Git scripts.** `queue_job` takes `run` instead of a prompt: `push-prs` or `fork-pr` with `only` (`<repo>/<slug>`), `merge-pr` with `repo` and `pr` or `branch`, or one of the Git actions with that section's options as fields.
The token's entry decides: `allow` must list that script, and the job waits in `inbox/` unless the entry says `review: false`.
The door queues no other script, so never a deploy.
A script job queued with a token runs with git hooks off (`core.hooksPath=/dev/null`): the same token may queue a prompt job, which can edit a tracked hook that would then run unsandboxed.
Such a push therefore skips the repo's pre-push checks, and an edited hook still runs if you push by hand or queue the push yourself, so read the diff first.
A token that allows one of these can name any worktree under `~/dev/worktrees`, private repos included, so keep its review on unless it should publish unattended.
The only deletion is `delete-branch`, under the rules in Git actions; `merge-pr` pushes a branch it rebased with `--force-with-lease`.

- **Door** (`bin/agent-queue-door.mjs`, Node stdlib only). Serves `POST /mcp` only (other paths 404, other methods 405, no event stream), JSON responses, bodies up to 256 KB. Every request needs a `Cf-Access-Jwt-Assertion` that is RS256, signed by a key in the team's JWKS (`<team>/cdn-cgi/access/certs`, refetched at most once a minute), with the team as `iss`, the app's AUD in `aud`, an unexpired numeric `exp`, and either a `common_name` (the service token's Client ID) or, without one, an `email` holding an `@` (a signed-in person); anything else gets 401. A JWT with a `common_name` is judged by it alone, never by an email beside it. A door started without `AQ_TEAM_DOMAIN` and `AQ_AUD` refuses everything. A verified caller must also be named in the policy: `bin/agent-queue-door up` passes every token's `access_client_id` and `access_email` as `AQ_ALLOW`, and anyone else gets 403 (added 2026-12-11, so widening the Access policies alone exposes nothing; re-run `up` after editing the policy's tokens). Tools: `queue_job` (prompt up to 16 KB, optional `cwd`, `kind`, `at`, `depends_on`, `budget`, `review`, `from`), `list_jobs` (optional `pile`), `show_job`, `move_job`, `cancel_job`. `list_jobs` and `show_job` read `snapshot.json`; the others wait up to 20 s for intake's answer.
- **Container** (`bin/agent-queue-door up`). `gcr.io/distroless/nodejs24-debian13:nonroot` (no shell), read-only root, all capabilities dropped, `no-new-privileges`, 128 MB, 64 pids, published on `127.0.0.1:8795` only. It mounts the script read-only and `~/.agent-queue/door` as `/queue`, and sees nothing else: no queue piles, no policy, no credentials.
- **Intake** (`later intake`, launchd on `WatchPaths` plus every 60s). Claims each request, verifies the JWT again with the team and AUD from the policy's `access` section (a door that was broken into cannot choose a token), maps the caller to exactly one `tokens` entry (a Client ID by `access_client_id`, an email by `access_email`; a Client ID never holds an `@`), and runs `later` with that `--token` last, so a field cannot swap it. Arguments must be strings or booleans; the prompt goes after `--`. A queue request without `budget` gets the token's cap when it is under the $2 default. The answer is `{ok, job, pile}` or `{ok: false, error}` with later's own refusal; a refusal is logged as a `door-refused` activity event. Intake also deletes answers older than a day and rewrites `snapshot.json` (the `later list` output, no prompt text).

The policy's `access` section:

```json
"access": { "team_domain": "https://your-team.cloudflareaccess.com", "aud": "<the Access app's AUD tag>" }
```

### The service token

`later-remote` (Cloudflare Access service token, one-year duration, expires 2027-12-11). Its Client ID and Client Secret are in 1Password, a vault of your choosing, item "later door: Cloudflare Access service token (remote)". The secret was piped from the Cloudflare API straight into that item and has never been printed. Creating a service token needs `Access: Service Tokens: Edit` on the API token; `CF_API_TOKEN v2` got it on 2026-12-11.

A remote Claude Code adds the server with the two headers:

```bash
claude mcp add --transport http later https://later.example.com/mcp \
  --header "CF-Access-Client-Id: <Client ID>" --header "CF-Access-Client-Secret: <Client Secret>"
```

A new caller is a new service token, a new `tokens` entry with its `access_client_id`, and the token added to the Access app's policy. To shut the door: `bin/agent-queue-door down`, or revoke the service token in Zero Trust.

### Chat clients (managed OAuth)

Added 2026-12-11 (stage 1, step 6). claude.ai (web, desktop, mobile) cannot send the service token's two headers, so the Access app also acts as an OAuth authorization server (`oauth_configuration`, a Cloudflare beta). A connector added in claude.ai finds it from the edge's 401 (`resource_metadata`), registers itself (dynamic client registration), and sends the owner to Access's one-time PIN sign-in. The door then gets an ordinary Access JWT with the owner's `email`, which maps to the `chat` token: prompt jobs only, a $1 cap, held in `inbox/`.

| Setting | Value |
|---|---|
| Allow policy | "owner sign-in (chat clients)", include the owner's email; precedence 2, after the service-token rule |
| Dynamic client registration | redirect `https://claude.ai/api/mcp/auth_callback`, plus any on localhost and 127.0.0.1 (Claude Code) |
| Access token lifetime | 15m |
| Sign-in session | 336h (two weeks); Access re-checks the policies at every refresh |

Add it in claude.ai: Settings → Connectors → Add custom connector, URL `https://later.example.com/mcp`, OAuth with automatic registration, then sign in with the one-time PIN. A connector added on the web is meant to show in the mobile apps too (not yet checked). Claude Code can use the same sign-in with `claude mcp add --transport http later https://later.example.com/mcp` and no headers.

With OAuth on, Access answers non-browser clients with 401 instead of a redirect; the service-token callers are unchanged (checked 2026-12-11: `tools/list` with the `later-remote` headers). To shut the chat path only: delete the Allow policy, or set `oauth_configuration.enabled` to false.

### Verified and not

`scripts/test-agent-queue-door.sh` (100 checks) signs JWTs with a test key: forged, expired, other team or AUD, no `exp`, `alg: none` or another algorithm, unknown `kid`, a person's token mapped by `access_email` and refused when unmapped, without an `@`, not a string, beside a service token, or matching only an `access_client_id`, an unmapped or shared Client ID, field and option injection, budget and kind refusals, review holding, move and cancel of own and other tokens' jobs, the door's allow list (a valid token for an unnamed Client ID or email, or a prefix of a named one, gets 403, and an empty list refuses everyone), and the door's HTTP surface. Mutant check: 40 mutants; the six that survived led to three new tests and to deleting three guards that `verify` or `later` already enforce; the allow list added four mutants, three killed, and the survivor deleted an empty-name filter that `verify` makes unreachable. Live on 2026-12-11: the edge answers 401 without the service token; with it, `initialize` and `tools/list` answer through the tunnel, `queue_job` put a job in `inbox/` with `# token: remote` and `# budget-usd: 1`, `cancel_job` moved it to `cancelled/`, and a `cwd` outside a worktree came back as later's own refusal. Step 6 live on 2026-12-11: the edge answers 401 with `resource_metadata`, the protected-resource metadata names `https://later.example.com/mcp`, the authorization-server metadata lists a registration endpoint and S256, and the service token still lists tools. Connector live on 2026-12-11: claude.ai added it as a custom connector with OAuth detected and automatic client registration (DCR), the owner signed in through Access, and a chat's `queue_job` put a job in `inbox/` with `# token: chat` and `# budget-usd: 0.5` (then cancelled). Not yet checked: whether the connector shows in the mobile apps.

## Activity log and daily report

Every script appends one JSON line to `~/.agent-queue/activity.jsonl` through `bin/agent-queue-log` (best effort: a log failure never fails a job).
Events: `queued`, `started`, `done`, `failed`, `cancelled`, `moved`, `merged`, `stopped`, `pushed`, `lock-taken`, `lock-stale`, `lock-released`.
The daily report still only mails finished jobs and pushes; a cancel is recorded on the activity log and is not an extra notification.
`bin/agent-queue-log old` counts lines older than 31 days; `archive` moves them to `archive/activity-<YYYY-MM>.jsonl`.
The runner only asks (an inbox note, once a month) and never archives by itself.

`bin/agent-queue-report` runs at 20:00 and 23:30 (`com.ronenmars.agent-queue-report`).
It builds one sentence per finished job and push since `reports/last`, then has `claude -p` mail them through the Gmail connector (tools limited to `ToolSearch` and the send tool, `dontAsk`, budget cap).
No finished job, no email.
If the send fails it saves `reports/<date>_<HHMM>.md`, raises a notification and keeps `reports/last`, so the next report covers the same jobs.
The recipient is `AQ_REPORT_TO`, else the global git email.
`--send <subject>` mails stdin the same way and leaves `reports/last` alone; `agent-queue-git status` uses it.
Tests: `scripts/test-agent-queue-log.sh`, `scripts/test-agent-queue-report.sh`.
