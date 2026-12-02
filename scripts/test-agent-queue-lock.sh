#!/usr/bin/env bash
# Tests bin/agent-queue-lock: take, release, status, stale recovery, timeout.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LOCK=${LOCK:-$HERE/../bin/agent-queue-lock}
T=$(mktemp -d); trap 'rm -rf "$T"; kill $SLEEPER 2>/dev/null' EXIT
export AGENT_QUEUE_DIR=$T/q AGENT_QUEUE_LOCK_POLL=0.05
D=$T/q/locks/o__r.lock
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
sleep 60 & SLEEPER=$!          # a live pid that owns a lock
sleep 0.1; sleep 0 & DEAD=$!; wait $DEAD   # a pid that has exited

"$LOCK" take o/r --pid $SLEEPER --job j1
check "take creates the lock directory" '[ -d $D ]'
check "owner file has pid and job" 'grep -q "^pid=$SLEEPER$" $D/owner && grep -q "^job=j1$" $D/owner && grep -q "^start=" $D/owner'
"$LOCK" status o/r >/dev/null; check "status is 0 while held by a live pid" '[ $? = 0 ]'
"$LOCK" take o/r --pid $$ --timeout 0 2>/dev/null
check "a second taker times out while the owner is alive" '[ $? = 1 ]'
check "the timed-out taker leaves the lock alone" 'grep -q "^pid=$SLEEPER$" $D/owner'
"$LOCK" take o/r --pid $SLEEPER --job j1b --timeout 1 2>/dev/null
check "the same pid taking again is allowed" '[ $? = 0 ] && grep -q "^job=j1b$" $D/owner'
"$LOCK" release o/r --pid $$ 2>/dev/null
check "release by another pid is refused" '[ $? = 1 ] && [ -d $D ]'
"$LOCK" release o/r --pid $SLEEPER
check "release by the owner removes the lock" '[ ! -e $D ]'

mkdir -p $D; printf 'pid=%s\njob=old\nstart=x\n' $DEAD > $D/owner
"$LOCK" status o/r >/dev/null; check "status is 1 for a dead owner" '[ $? = 1 ]'
out=$("$LOCK" take o/r --pid $SLEEPER --job new 2>&1)
check "a stale lock is replaced" 'grep -q "^pid=$SLEEPER$" $D/owner && grep -q "^job=new$" $D/owner'
check "replacing a stale lock says so" 'echo "$out" | grep -q stale'
"$LOCK" release o/r --pid $SLEEPER

"$LOCK" release o/r --pid $$
check "release with no lock is not an error" '[ $? = 0 ]'
"$LOCK" take 'o w/r' --pid $$ 2>/dev/null; check "bad repo name is refused" '[ $? = 2 ]'
"$LOCK" take o/r --pid abc 2>/dev/null; check "non-numeric pid is refused" '[ $? = 2 ]'
"$LOCK" take o/r --timeout 1.5 2>/dev/null; check "non-integer timeout is refused" '[ $? = 2 ]'
"$LOCK" take o/r --pid $$ & W=$!; wait $W
check "take defaults to the caller pid when given --pid" '[ -d $D ]'
"$LOCK" release o/r --pid $$
"$LOCK" take o/r --pid $SLEEPER; "$LOCK" take o/r2 --pid $$
check "locks are per repo" '[ -d $T/q/locks/o__r.lock ] && [ -d $T/q/locks/o__r2.lock ]'

AL=$T/q/activity.jsonl
evs() { jq -r '[.event, .repo, (.job // "-")] | join("|")' $AL; }
check "take is logged" 'evs | grep -qx "lock-taken|o/r|j1"'
check "release is logged" 'evs | grep -q "^lock-released|o/r|"'
check "stale replacement is logged" 'rm -rf $T/q $D; "$LOCK" take o/r --pid $SLEEPER --job a >/dev/null; kill -0 $DEAD 2>/dev/null; printf "pid=%s\njob=x\nstart=y\n" $DEAD > $D/owner; "$LOCK" take o/r --pid $SLEEPER --job b 2>/dev/null; evs | grep -qx "lock-stale|o/r|b"'

echo "agent-queue-lock: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
