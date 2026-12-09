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
check "--review with --run is refused" 'fails --run merge-pr --repo o/r --pr 7 --review'
check "--repo without --run is refused" 'fails --repo o/r --cwd $T/root/r/w "hello"'
check "bad --from is refused" 'fails --run merge-pr --repo o/r --pr 7 --from "a b"'
check "bad --depends-on is refused" 'fails --run merge-pr --repo o/r --pr 7 --depends-on "../x"'
check "bad --at is refused" 'fails --run merge-pr --repo o/r --pr 7 --at 25:99'

pj=$("$LATER" --cwd "$T/root/r/w" --from codex "say hi"); rc=$?
check "prompt tasks still queue" '[ $rc = 0 ] && grep -q "claude -p" $pj && ! grep -q "# repo:" $pj'
check "prompt tasks still need --cwd" 'fails "say hi"'

AL=$T/q/activity.jsonl
check "--run logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .repo == \"o/r\" and .pr == \"7\" and .from == \"codex\" and .detail == \"merge-pr\")) | length == 1" $AL >/dev/null'
check "--branch logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"merge-pr branch feat\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "push-prs logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"push-prs\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "prompt tasks log a queued event without the prompt" 'jq -s -e "map(select(.event == \"queued\" and (.detail | test(\"prompt task\")))) | length >= 1" $AL >/dev/null && ! grep -q "say hi" $AL'
check "a refused --run logs nothing" 'n=$(wc -l < $AL); fails --run rm --repo o/r --pr 7; [ "$(wc -l < $AL)" = "$n" ]'

G=/opt/homebrew/bin/git
mkdir -p "$T/o"
$G init -q --bare -b main "$T/o/r.git"
$G clone -q "$T/o/r.git" "$T/seed" 2>/dev/null
$G -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
$G -C "$T/seed" worktree add -q -b feat "$T/root/r/real"
jobr=$("$LATER" --run push-prs --only r/real --from cursor)
check "push-prs writes the origin as the runner key" 'grep -qx "# repo: o/r" $jobr'

echo "later --run: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
