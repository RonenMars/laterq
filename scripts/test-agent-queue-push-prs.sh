#!/usr/bin/env bash
# Tests agent-queue-push-prs --only/--worktree scoping against a real local origin.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PUSH=${PUSH:-$HERE/../bin/agent-queue-push-prs}
G=/opt/homebrew/bin/git
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_VISIBILITY="PRIVATE o/r" AQ_LOCK_TIMEOUT=1 AGENT_QUEUE_LOCK_POLL=1 AQ_SSH_INIT= AQ_POLICY=/nonexistent
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

mkdir -p "$T/o" "$T/root/r"
$G init -q --bare -b main "$T/o/r.git"
$G clone -q "$T/o/r.git" "$T/seed" 2>/dev/null
$G -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
$G -C "$T/seed" worktree add -q -b feat/x "$T/root/r/x"
$G -C "$T/seed" worktree add -q -b feat/y "$T/root/r/y"
$G -C "$T/root/r/x" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "feat: x"
$G -C "$T/root/r/y" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "feat: y"
remote_has() { $G -C "$T/o/r.git" rev-parse -q --verify "refs/heads/$1" >/dev/null; }

"$PUSH" --only 'r;x' >/dev/null 2>&1
check "bad --only is refused" '[ $? = 2 ]'
"$PUSH" --only r/missing >/dev/null 2>&1
check "missing --only worktree is refused" '[ $? = 2 ]'
"$PUSH" --worktree /tmp >/dev/null 2>&1
check "--worktree outside the root is refused" '[ $? = 2 ]'

out=$("$PUSH" --only r/x --only r/y)
check "repeatable --only names both" 'echo "$out" | grep -q "r/feat/x" && echo "$out" | grep -q "r/feat/y"'
out=$("$PUSH" --only r/x)
check "dry --only names only that slug" 'echo "$out" | grep -q "r/feat/x" && ! echo "$out" | grep -q "r/feat/y"'
check "dry --only does not push" '! remote_has feat/x && ! remote_has feat/y'

out=$("$PUSH" --apply --only r/x)
check "--only pushes that branch" 'remote_has feat/x'
check "--only leaves the other branch" '! remote_has feat/y'
check "--only apply names the slug" 'echo "$out" | grep -q "PUSH r/feat/x"'

out=$("$PUSH" --apply --worktree "$T/root/r/y")
check "--worktree pushes that branch" 'remote_has feat/y'
check "--worktree apply names the slug" 'echo "$out" | grep -q "PUSH r/feat/y"'

# Repos in the policy's push_anytime have no hours; other public repos are held. AQ_NOW is a Tuesday 10:00, inside the hold.
H=$(date -j -f '%Y-%m-%d %H:%M' '2026-12-08 10:00' +%s)
$G -C "$T/root/r/x" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m "feat: x2"   # x was pushed above
echo '{"push_anytime": ["o/anytime"]}' >"$T/anytime.json"
out=$(AQ_POLICY=$T/anytime.json AQ_NOW=$H AQ_VISIBILITY="PUBLIC o/anytime" "$PUSH" --only r/x 2>&1)
check "a repo in push_anytime is not held" 'echo "$out" | grep -q "WOULD r/feat/x: .*row GO"'
out=$(AQ_POLICY=$T/anytime.json AQ_NOW=$H AQ_VISIBILITY="PUBLIC o/r" "$PUSH" --only r/x 2>&1)
check "a public repo not in push_anytime is held" 'echo "$out" | grep -q "HELD r/feat/x"'

echo "push-prs scope: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
