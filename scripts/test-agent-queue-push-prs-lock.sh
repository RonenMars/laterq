#!/usr/bin/env bash
# Tests that agent-queue-push-prs pushes only under the repo lock and releases it afterwards.
# Real git (bare origin at .../o/r.git), real gh (fails on a non-GitHub remote, after the push).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PUSH=${PUSH:-$HERE/../bin/agent-queue-push-prs}
LOCKBIN=$(cd "$HERE/../bin" && pwd)/agent-queue-lock
G=/opt/homebrew/bin/git
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# wrapper: log each call, then delegate (a dead pid's lock is stale, so only the log proves a release)
printf '#!/bin/sh\necho "$1 $2" >> "%s/calls"\nexec "%s" "$@"\n' "$T" "$LOCKBIN" > "$T/lockwrap"; chmod +x "$T/lockwrap"
export AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_VISIBILITY="PRIVATE o/r" AQ_LOCK_BIN=$T/lockwrap AQ_LOCK_TIMEOUT=1 AGENT_QUEUE_LOCK_POLL=1 AQ_SSH_INIT=
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

mkdir -p "$T/o" "$T/root/r"
$G init -q --bare -b main "$T/o/r.git"
$G clone -q "$T/o/r.git" "$T/seed" 2>/dev/null
$G -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
$G -C "$T/seed" worktree add -q -b feat/x "$T/root/r/x"
$G -C "$T/root/r/x" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "feat: x"
remote_has() { $G -C "$T/o/r.git" rev-parse -q --verify refs/heads/feat/x >/dev/null; }

# held by a live process: nothing is pushed
sleep 60 & HOLDER=$!
"$LOCKBIN" take o/r --pid $HOLDER --job merge-pr-1 >/dev/null
out=$("$PUSH" --apply 2>&1)
check "held lock: branch is skipped" 'echo "$out" | grep -q "SKIP r/feat/x: the lock for o/r is held"'
check "held lock: nothing pushed" '! remote_has'
check "held lock: owner untouched" '"$LOCKBIN" status o/r | grep -q "pid=$HOLDER"'
kill $HOLDER; wait $HOLDER 2>/dev/null

# free: the push lands, and the lock is gone afterwards
out=$("$PUSH" --apply 2>&1)
check "free lock: branch pushed" 'remote_has'
check "free lock: lock released" '! "$LOCKBIN" status o/r >/dev/null'
check "free lock: take then release, in that order" '[ "$(tail -2 $T/calls | tr "\n" ,)" = "take o/r,release o/r," ]'
check "the push is logged" 'jq -s -e "map(select(.event == \"pushed\" and .repo == \"o/r\" and (.detail | test(\"feat/x\")))) | length == 1" $T/q/activity.jsonl >/dev/null'
check "dry run takes no lock and pushes nothing" '$G -C "$T/o/r.git" branch -D feat/x >/dev/null; "$PUSH" >/dev/null 2>&1; ! remote_has && ! "$LOCKBIN" status o/r >/dev/null'

# Two jobs on the same repo: a live merge-pr lock and a scoped push, then a second push after release.
$G -C "$T/root/r/x" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "feat: x2"
sleep 60 & HOLDER2=$!
"$LOCKBIN" take o/r --pid $HOLDER2 --job merge-pr-99 >/dev/null
out=$("$PUSH" --apply --only r/x 2>&1)
check "scoped push skips while a merge job holds the lock" 'echo "$out" | grep -q "the lock for o/r is held" && ! remote_has'
kill $HOLDER2; wait $HOLDER2 2>/dev/null
out=$("$PUSH" --apply --only r/x 2>&1)
check "scoped push runs after the merge job releases" 'remote_has'

echo "push-prs lock: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
