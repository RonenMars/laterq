#!/usr/bin/env bash
# Tests agent-queue-fork-pr against local bare repos (URLs parse as owner/name) and a stub gh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
FORK=${FORK:-$HERE/../bin/agent-queue-fork-pr}
G=/opt/homebrew/bin/git
T=$(mktemp -d); T=$(cd "$T" && pwd -P); trap 'rm -rf "$T"' EXIT
printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n' >"$T/gitconfig"
export GIT_CONFIG_GLOBAL=$T/gitconfig AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_LOCK_TIMEOUT=1 AGENT_QUEUE_LOCK_POLL=1 AQ_SSH_INIT= AQ_POLICY=/nonexistent
export GH=$T/gh GHLOG=$T/gh.log T
export AQ_VISIBILITY="PUBLIC up/r"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

# The stub does what `gh repo fork --remote` documents: origin becomes upstream, the fork becomes origin.
cat >"$T/gh" <<'EOF'
#!/bin/bash
echo "$*" >>"$GHLOG"
G=/opt/homebrew/bin/git
case "$1 $2" in
  "api user") echo me ;;
  "repo fork")
    [[ -z "${FORK_FAILS:-}" ]] || exit 1
    [[ -d "$T/me/r.git" ]] || $G clone -q --bare "$T/up/r.git" "$T/me/r.git" || exit 1
    $G remote rename origin upstream && $G remote add -f origin "$T/me/r.git" >/dev/null 2>&1 ;;
  "repo view") [[ "$3" == up/r ]] && echo "PUBLIC up/r" || echo "PRIVATE me/r" ;;
  "pr view") [[ -n "${PR_STATE:-}" ]] && echo "$PR_STATE" || exit 1 ;;
  "pr create") [[ -z "${PR_FAILS:-}" ]] || exit 1 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/gh"

# reset: a fresh upstream repo, a clone of it, and one commit on feat/x in a worktree
reset() {
  rm -rf "$T/up" "$T/me" "$T/seed" "$T/root" "$T/q" "$GHLOG"
  mkdir -p "$T/up" "$T/me" "$T/root/r"; : >"$GHLOG"
  $G init -q --bare -b main "$T/up/r.git"
  $G clone -q "$T/up/r.git" "$T/seed" 2>/dev/null
  $G -C "$T/seed" commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
  $G -C "$T/seed" worktree add -q -b feat/x "$T/root/r/x" origin/main >/dev/null 2>&1
  echo x >"$T/root/r/x/f" && $G -C "$T/root/r/x" add f && $G -C "$T/root/r/x" commit -q -m "feat: x" -m "why x"
}
fork_has() { $G -C "$T/me/r.git" rev-parse -q --verify "refs/heads/$1" >/dev/null 2>&1; }
up_has() { $G -C "$T/up/r.git" rev-parse -q --verify "refs/heads/$1" >/dev/null 2>&1; }
at() { date -j -f '%Y-%m-%d %H:%M' "2026-12-08 $1" +%s; }   # a Tuesday

reset
"$FORK" >/dev/null 2>&1
check "no worktree is refused" '[ $? = 2 ]'
"$FORK" --only r/x --only r/x >/dev/null 2>&1
check "two worktrees are refused" '[ $? = 2 ]'

out=$(AQ_NOW=$(at 08:00) "$FORK" --only r/x 2>&1); rc=$?
check "dry run succeeds" '[ $rc = 0 ] && echo "$out" | grep -q "WOULD r/feat/x"'
check "dry run does not fork or push" '! grep -q "repo fork" $GHLOG && ! fork_has feat/x'

out=$(AQ_NOW=$(at 10:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "the hold fails the job" '[ $rc = 1 ] && echo "$out" | grep -q "HELD r/feat/x"'
check "the hold does not fork" '! grep -q "repo fork" $GHLOG'

out=$(AQ_NOW=$(at 08:00) "$FORK" --apply --worktree "$T/root/r/x" 2>&1); rc=$?
check "apply succeeds" '[ $rc = 0 ]'
check "forks once" '[ $(grep -c "^repo fork --remote" $GHLOG) = 1 ]'
check "pushes to the fork, not upstream" 'fork_has feat/x && ! up_has feat/x'
check "opens the PR on upstream from owner:branch" 'grep -q "^pr create --repo up/r --head me:feat/x --title feat: x --body why x" $GHLOG'

$G -C "$T/root/r/x" commit -q --allow-empty -m "feat: x2"
out=$(PR_STATE=OPEN AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "an existing fork is not forked again" '[ $rc = 0 ] && [ $(grep -c "^repo fork" $GHLOG) = 1 ]'
check "an open PR gets the push and no second PR" '[ $(grep -c "^pr create" $GHLOG) = 1 ] && $G -C "$T/me/r.git" log --format=%s feat/x | grep -qx "feat: x2"'

reset
out=$(AQ_NOW=$(at 20:00) "$FORK" --apply --only r/x 2>&1); rc=$?
d=$($G -C "$T/me/r.git" log -1 --format=%cd --date=format:'%Y-%m-%d %H' feat/x)
check "redates after 18:30" '[ $rc = 0 ] && [ "$d" = "2026-12-08 19" ]'

reset
$G -C "$T/root/r/x" push -q origin HEAD:refs/heads/other
out=$(AQ_NOW=$(at 20:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "a commit already on a remote is never redated" '[ $rc = 1 ] && echo "$out" | grep -q "SKIP r/feat/x.*already on a remote"'

reset
out=$(FORK_FAILS=1 AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "a failed fork fails the job and pushes nothing" '[ $rc = 1 ] && ! up_has feat/x'

reset
out=$(PR_FAILS=1 AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "a failed PR fails the job" '[ $rc = 1 ] && echo "$out" | grep -q "gh pr create failed"'

reset
out=$(PR_STATE=MERGED AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "a merged PR is not pushed to" '[ $rc = 1 ] && ! grep -q "repo fork" $GHLOG'

reset
$G -C "$T/seed" remote set-url origin "$T/me/r.git"
out=$(AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x 2>&1); rc=$?
check "your own origin with no upstream is refused" '[ $rc = 2 ] && ! grep -q "repo fork" $GHLOG'

# A fork that already exists, its main one commit behind the original's.
reset
$G clone -q --bare "$T/up/r.git" "$T/me/r.git"
$G -C "$T/seed" commit -q --allow-empty -m "upstream moved" && $G -C "$T/seed" push -q origin main
$G -C "$T/root/r/x" remote rename origin upstream && $G -C "$T/root/r/x" remote add origin "$T/me/r.git"
$G -C "$T/root/r/x" fetch -q origin && $G -C "$T/root/r/x" fetch -q upstream
$G -C "$T/root/r/x" rebase -q upstream/main 2>/dev/null
$G -C "$T/root/r/x" branch -q --unset-upstream
echo y >>"$T/root/r/x/f" && $G -C "$T/root/r/x" add f && $G -C "$T/root/r/x" commit -q -m "feat: x2"
out=$(AQ_VISIBILITY= AQ_NOW=$(at 10:00) "$FORK" --only r/x 2>&1)
check "the hold follows the original repo, counting from its main" 'echo "$out" | grep -q "HELD r/feat/x: 2 commit"'
AQ_NOW=$(at 08:00) "$FORK" --apply --only r/x >/dev/null 2>&1
check "the PR is titled from the first commit" 'grep -q "^pr create .* --title feat: x --body why x" $GHLOG'

echo "fork-pr: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
