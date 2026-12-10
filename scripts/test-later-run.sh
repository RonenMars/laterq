#!/usr/bin/env bash
# Tests `later --run`: registry, argument validation, job file, and that prompt tasks still work.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LATER=${LATER:-$HERE/../bin/later}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_BIN=/x/bin
mkdir -p "$T/root/r/w"
: > "$T/root/r/w/.git"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
fails() { "$LATER" "$@" >/dev/null 2>&1; [ $? = 2 ]; }

job=$("$LATER" --run merge-pr --repo o/r --pr 7 --from codex --at 21:15); rc=$?
check "valid --run succeeds" '[ $rc = 0 ] && [ -f "$job" ]'
check "job lands in pending/" '[ "$(dirname $job)" = $T/q/pending ]'
check "job name is a runner stamp" '[[ "$(basename $job)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T21-15_.*\.job$ ]]'
check "job carries the repo concurrency key" 'grep -qx "# repo: o/r" $job'
check "job records who queued it" 'grep -qx "# from: codex" $job'
check "job body runs the merge script with literal arguments" 'grep -qx "exec /x/bin/agent-queue-merge-pr --repo o/r --pr 7 --from codex" $job'
check "job is a valid shell script" 'bash -n $job'
job2=$("$LATER" --run merge-pr --repo o/r --pr 8 --depends-on "$(basename $job)")
check "--depends-on is written" 'grep -qx "# depends-on: $(basename $job)" $job2'
check "no depends-on header by default" '! grep -q depends-on $job'

check "unknown --run name is refused" 'fails --run rm --repo o/r --pr 7'
check "bad repo is refused" 'fails --run merge-pr --repo "o/r;x" --pr 7'
check "repo without owner is refused" 'fails --run merge-pr --repo r --pr 7'
check "non-numeric pr is refused" 'fails --run merge-pr --repo o/r --pr 7a'
check "missing pr is refused" 'fails --run merge-pr --repo o/r'
check "missing repo is refused" 'fails --run merge-pr --pr 7'
check "pr and branch together are refused" 'fails --run merge-pr --repo o/r --pr 7 --branch feat'
jobb=$("$LATER" --run merge-pr --repo o/r --branch feat --from codex --at 21:15); rc=$?
check "--branch queues merge-pr" '[ $rc = 0 ] && [ -f "$jobb" ]'
check "job body uses --branch not --pr" 'grep -qx "exec /x/bin/agent-queue-merge-pr --repo o/r --branch feat --from codex" $jobb'
check "--help exits 0" '"$LATER" --help >/dev/null'
check "--help names both --run scripts" '"$LATER" --help | grep -q merge-pr && "$LATER" --help | grep -q push-prs'
check "push-prs without a filter is refused" 'fails --run push-prs'
check "push-prs with --repo is refused" 'fails --run push-prs --repo o/r --only r/w'
jobp=$("$LATER" --run push-prs --only r/w --from codex --at 21:15); rc=$?
check "push-prs --only queues" '[ $rc = 0 ] && [ -f "$jobp" ]'
check "push-prs job is scoped and applies" 'grep -qx "exec /x/bin/agent-queue-push-prs --apply --only r/w --from codex" $jobp'
check "push-prs job has no repo key without an origin" '! grep -q "^# repo:" $jobp'
jobw=$("$LATER" --run push-prs --worktree "$T/root/r/w" --from cursor); rc=$?
check "push-prs --worktree queues" '[ $rc = 0 ] && grep -q -- "--worktree" $jobw && grep -q -- "--apply" $jobw'
check "a prompt with --run is refused" 'fails --run merge-pr --repo o/r --pr 7 "do it"'
check "--cwd with --run is refused" 'fails --run merge-pr --repo o/r --pr 7 --cwd $T/root/r/w'
jr=$("$LATER" --run merge-pr --repo o/r --pr 7 --review 2>"$T/err"); rc=$?
check "--review holds a --run job in inbox/" '[ $rc = 0 ] && [ "$(dirname $jr)" = $T/q/inbox ] && grep -qx "# run: merge-pr" $jr'
check "--review on a --run job prints the approval hint" 'grep -q "/inbox" $T/err'
check "a --run job without --review prints no hint" '"$LATER" --run merge-pr --repo o/r --pr 6 2>&1 >/dev/null | grep -c . | grep -qx 0'
check "list shows the held script job with its kind" '"$LATER" list | jq -s -e "map(select(.name == \"$(basename $jr)\" and .pile == \"inbox\" and .kind == \"merge-pr\")) | length == 1" >/dev/null'
check "--help offers --review on --run" '"$LATER" --help | grep -- "--run merge-pr" | grep -q -- "--review"'
check "--repo without --run is refused" 'fails --repo o/r --cwd $T/root/r/w "hello"'
check "bad --from is refused" 'fails --run merge-pr --repo o/r --pr 7 --from "a b"'
check "bad --depends-on is refused" 'fails --run merge-pr --repo o/r --pr 7 --depends-on "../x"'
check "bad --at is refused" 'fails --run merge-pr --repo o/r --pr 7 --at 25:99'

pj=$("$LATER" --cwd "$T/root/r/w" --from codex "say hi"); rc=$?
check "prompt tasks still queue" '[ $rc = 0 ] && grep -q "/claude\" -p" $pj && ! grep -q "# repo:" $pj'
check "prompt tasks still need --cwd" 'fails "say hi"'

AL=$T/q/activity.jsonl
check "--run logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .repo == \"o/r\" and .pr == \"7\" and .from == \"codex\" and .detail == \"merge-pr\")) | length == 1" $AL >/dev/null'
check "--branch logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"merge-pr branch feat\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "push-prs logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"push-prs\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "prompt tasks log a queued event without the prompt" 'jq -s -e "map(select(.event == \"queued\" and (.detail | test(\"prompt task\")))) | length >= 1" $AL >/dev/null && ! grep -q "say hi" $AL'
check "a refused --run logs nothing" 'n=$(wc -l < $AL); fails --run rm --repo o/r --pr 7; [ "$(wc -l < $AL)" = "$n" ]'

# list / cancel (operator surface)
ja=$(basename "$job")
jb=$(basename "$job2")
check "cancel mode 1 moves pending to cancelled/" '"$LATER" cancel "$ja"; [ -f "$T/q/cancelled/$ja" ] && [ ! -f "$T/q/pending/$ja" ] && [ ! -f "$T/q/failed/$ja" ]'
check "cancel logs cancelled not notify" 'jq -s -e "map(select(.event == \"cancelled\" and .job == \"$ja\")) | length == 1" $AL >/dev/null'
check "waiter stays pending after mode-1 cancel" '[ -f "$T/q/pending/$jb" ]'
check "cancel of missing job is refused" 'fails cancel nosuch.job'
mkdir -p "$T/q/running"
: > "$T/q/running/running-now.job"
check "cancel of running is refused" 'fails cancel running-now.job && [ -f "$T/q/running/running-now.job" ] && [ ! -f "$T/q/cancelled/running-now.job" ]'
nlog=$(grep -c '"event":"cancelled"' "$AL" || true)
fails cancel running-now.job
check "refused cancel does not log cancelled" '[ "$(grep -c "\"event\":\"cancelled\"" "$AL" || true)" = "$nlog" ]'
check "cancel of already-cancelled is refused" 'fails cancel "$ja"'

check "list is JSON lines" '"$LATER" list | jq -e . >/dev/null'
check "list flags waiter on cancelled" '"$LATER" list | jq -s -e "map(select(.name == \"$jb\" and .waiting_on_cancelled == true and .pile == \"pending\")) | length == 1" >/dev/null'
check "list includes running read-only" '"$LATER" list | jq -s -e "map(select(.name == \"running-now.job\" and .pile == \"running\")) | length == 1" >/dev/null'
check "list does not move running" '[ -f "$T/q/running/running-now.job" ]'

jc=$("$LATER" --run merge-pr --repo o/r --pr 9 --depends-on "$jb" --from codex --at 21:15)
jcn=$(basename "$jc")
check "cancel --chain moves named and still-queued descendants" '"$LATER" cancel "$jb" --chain; [ -f "$T/q/cancelled/$jb" ] && [ -f "$T/q/cancelled/$jcn" ]'
check "cancel --chain skips running" '"$LATER" cancel running-now.job --chain; [ -f "$T/q/running/running-now.job" ] && [ ! -f "$T/q/cancelled/running-now.job" ]'
check "--help names list and cancel" '"$LATER" --help | grep -q list && "$LATER" --help | grep -q cancel'

G=/opt/homebrew/bin/git
mkdir -p "$T/o"
$G init -q --bare -b main "$T/o/r.git"
$G clone -q "$T/o/r.git" "$T/seed" 2>/dev/null
$G -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
$G -C "$T/seed" worktree add -q -b feat "$T/root/r/real"
jobr=$("$LATER" --run push-prs --only r/real --from cursor)
check "push-prs writes the origin as the runner key" 'grep -qx "# repo: o/r" $jobr'

# Guard-rail: run a generated prompt job against a stub claude and inspect what it would launch.
mkdir -p "$T/home/.local/bin" "$T/stub"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "$ARGS_OUT"\n' > "$T/home/.local/bin/claude"; chmod +x "$T/home/.local/bin/claude"
printf '#!/bin/bash\ntouch "$ARGS_OUT.path"\n' > "$T/stub/claude"; chmod +x "$T/stub/claude"   # a claude on PATH must not be the one that runs
W=$(cd "$T/root/r/real" && pwd -P); GD=$(cd "$T/seed/.git" && pwd -P)
echo "# rules" > "$W/CLAUDE.md"
gj=$("$LATER" --cwd "$W" --from codex --budget 3 "say hi")
arg() { grep -x -A1 -- "$1" "$T/args" | tail -1; }   # the value that follows a flag
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" SSH_AUTH_SOCK=/tmp/agent.sock bash "$gj"; rc=$?
S=$(arg --settings)
check "guarded job runs and is valid shell" '[ $rc = 0 ] && bash -n $gj'
check "job runs the pinned claude, not the one on PATH" '[ -e $T/args ] && [ ! -e $T/args.path ]'
check "prompt reaches claude intact" '[ "$(arg -p)" = "say hi" ]'
check "run ignores user and project settings" 'grep -qx -- --restricted $T/args'
check "run loads no MCP servers" 'grep -qx -- --strict-mcp-config $T/args'
check "run keeps the shell tool so the git allowlist applies" '[ "$(arg --tools)" = "Read,Grep,Glob,Edit,Write,Bash" ]'
check "file tools are allowed only under the worktree" '[ "$(arg --allowedTools)" = "Read(/$W/**),Edit(/$W/**),Grep,Glob,Bash(git status *),Bash(git diff *),Bash(git log *),Bash(git add *),Bash(git commit *)" ]'
check "git-dir edits stay denied" '[ "$(arg --disallowedTools)" = "Edit(.git/**),Edit(**/.git/**)" ]'
check "dontAsk and the budget are still passed" '[ "$(arg --permission-mode)" = dontAsk ] && [ "$(arg --max-budget-usd)" = 3 ]'
check "sandbox is on" 'jq -e ".sandbox.enabled == true" <<<"$S" >/dev/null'
check "sandbox has no unsandboxed retry" 'jq -e ".sandbox.allowUnsandboxedCommands == false" <<<"$S" >/dev/null'
check "run refuses to start without the sandbox" 'jq -e ".sandbox.failIfUnavailable == true" <<<"$S" >/dev/null'
check "sandboxed commands are not auto-allowed" 'jq -e ".sandbox.autoAllowBashIfSandboxed == false" <<<"$S" >/dev/null'
check "network is off except the ssh-agent socket" 'jq -e ".sandbox.network == {allowUnixSockets: [\"/tmp/agent.sock\"]}" <<<"$S" >/dev/null'
check "home is hidden from the shell" 'jq -e ".sandbox.filesystem.denyRead == [\"~/\"]" <<<"$S" >/dev/null'
check "worktree, git dir and git config are readable" 'jq -e --arg w "$W" --arg g "$GD" ".sandbox.filesystem.allowRead == [\$w, \$g, \"~/.gitconfig\", \"~/.gitconfig-local\", \"~/.gitignore_global\", \"~/dotfiles/git\"]" <<<"$S" >/dev/null'
check "sandbox adds no write allowance" 'jq -e ".sandbox.filesystem | has(\"allowWrite\") | not" <<<"$S" >/dev/null'
check "no co-author trailer" 'jq -e ".includeCoAuthoredBy == false" <<<"$S" >/dev/null'
check "commit guards run as hooks" 'jq -e "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command] == [\"~/.claude/bin/node ~/.claude/scripts/block-coauthor.js\", \"~/.claude/bin/node ~/.claude/scripts/block-invalid-commit.js\"]" <<<"$S" >/dev/null'
check "worktree CLAUDE.md is appended" '[ "$(arg --append-system-prompt-file)" = CLAUDE.md ]'
rm "$W/CLAUDE.md"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash -c 'unset SSH_AUTH_SOCK; bash "$1"' _ "$gj"
check "no CLAUDE.md, no append flag" '! grep -q -- --append-system-prompt-file $T/args && grep -qx -- --restricted $T/args'
check "no agent socket, no socket allowance" 'jq -e ".sandbox.network.allowUnixSockets == []" <<<"$(arg --settings)" >/dev/null'
ln -s /etc/hosts "$W/CLAUDE.md"
ARGS_OUT=$T/args HOME="$T/home" md=--evil PATH="$T/stub:$PATH" bash "$gj"
check "a symlinked CLAUDE.md is not appended" '! grep -q -- --append-system-prompt-file $T/args && grep -qx -- --restricted $T/args'
check "an inherited md variable adds no flag" '! grep -qx -- --evil $T/args'
rm "$W/CLAUDE.md"
$G init -q "$T/root/r/plain"; P=$(cd "$T/root/r/plain" && pwd -P)
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$("$LATER" --cwd "$P" "say hi")"
check "a plain clone's git dir is given as an absolute path" 'jq -e --arg g "$P/.git" ".sandbox.filesystem.allowRead[1] == \$g" <<<"$(arg --settings)" >/dev/null'
mkdir -p "$T/nojq"; printf '#!/bin/bash\nexit 1\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/nojq:$T/stub:$PATH" bash "$gj"; rc=$?
check "settings that cannot be built stop the job before claude" '[ $rc != 0 ] && [ ! -e $T/args ]'
# A repo hook can rewrite a worktree's .git file; the job must not hand another repo's git dir to the sandbox.
$G init -q "$T/victim"; V=$(cd "$T/victim" && pwd -P)
$G -C "$T/seed" worktree add -q "$T/root/r/tamper" -b tamper; TW=$(cd "$T/root/r/tamper" && pwd -P)
tj=$("$LATER" --cwd "$TW" "say hi"); rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj"; rc=$?
check "an untampered second worktree still runs" '[ $rc = 0 ] && [ -e $T/args ]'
echo "gitdir: $V/.git" > "$TW/.git"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj" 2>/dev/null; rc=$?
check "a .git file pointed at another repo stops the job" '[ $rc != 0 ] && [ ! -e $T/args ]'
mkdir "$TW/fake"; echo "ref: refs/heads/main" > "$TW/fake/HEAD"; echo "$V/.git" > "$TW/fake/commondir"
echo "gitdir: $TW/fake" > "$TW/.git"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj" 2>/dev/null; rc=$?
check "a fake git dir sharing another repo's objects stops the job" '[ $rc != 0 ] && [ ! -e $T/args ]'
mkdir "$T/root/r/a),Bash(x" "$T/root/r/sp ace"
check "a --cwd that would break out of a permission rule is refused" '! "$LATER" --cwd "$T/root/r/a),Bash(x" "say hi" 2>/dev/null'
check "a --cwd with a space is refused" '! "$LATER" --cwd "$T/root/r/sp ace" "say hi" 2>/dev/null'
check "job file holds no home path" '! grep -qF "$HOME/" $gj'

echo "later --run: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
