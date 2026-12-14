#!/usr/bin/env bash
# Tests agent-queue-git against local bare repos (URLs parse as owner/name) and a stub gh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ACT=${ACT:-$HERE/../bin/agent-queue-git}
G=/opt/homebrew/bin/git
T=$(mktemp -d); T=$(cd "$T" && pwd -P); trap 'rm -rf "$T"' EXIT
printf '[user]\n\tname = t\n\temail = t@t\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' >"$T/gitconfig"
export GIT_CONFIG_GLOBAL=$T/gitconfig AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_MAIN_ROOT=$T/mains AQ_LOCK_TIMEOUT=1 AGENT_QUEUE_LOCK_POLL=1 AQ_SSH_INIT= AQ_POLICY=/nonexistent
export GH=$T/gh GHLOG=$T/gh.log AQ_REMOTE_BASE=$T/ T
export AQ_VISIBILITY=PRIVATE
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

# gh stub: PR_LIST is the JSON of `pr list`, PR_AUTHOR the author of `pr view`, BASE_PRS the open PRs on a base.
cat >"$T/gh" <<'EOF'
#!/bin/bash
echo "$*" >>"$GHLOG"
case "$1 $2" in
  "api user") echo me ;;
  "pr view") echo "${PR_VIEW:-me OPEN}" ;;
  "pr close") ;;
  "pr list") if [[ "$*" == *--base* ]]; then echo "${BASE_PRS:-0}"; else echo "${PR_LIST:-[]}"; fi ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/gh"

# reset: upstream o/r, its main checkout, and a worktree r/x on feat/x with one commit
reset() {
  rm -rf "$T/o" "$T/mains" "$T/root" "$T/q" "$GHLOG"
  mkdir -p "$T/o" "$T/mains" "$T/root/r"; : >"$GHLOG"
  $G init -q --bare "$T/o/r.git"
  $G clone -q "$T/o/r.git" "$T/mains/r" 2>/dev/null
  $G -C "$T/mains/r" commit -q --allow-empty -m "chore: init" && $G -C "$T/mains/r" push -q origin main
  $G -C "$T/mains/r" remote set-head origin main
  $G -C "$T/mains/r" worktree add -q -b feat/x "$T/root/r/x" origin/main >/dev/null 2>&1
  W=$T/root/r/x
  echo x >"$W/f" && $G -C "$W" add f && $G -C "$W" commit -q -m "feat: x"
}
advance_main() {   # a commit on upstream main made elsewhere, writing $1
  rm -rf "$T/other"; $G clone -q "$T/o/r.git" "$T/other"
  echo "$2" >"$T/other/$1" && $G -C "$T/other" add "$1" && $G -C "$T/other" commit -q -m "feat: upstream" && $G -C "$T/other" push -q origin main
}
head_of() { $G -C "$1" rev-parse HEAD; }
subject() { $G -C "$W" log -1 --format=%s; }
remote_has() { $G -C "$T/o/r.git" rev-parse -q --verify "$1" >/dev/null 2>&1; }
run() { out=$("$ACT" "$@" 2>&1); rc=$?; }
at() { date -j -f '%Y-%m-%d %H:%M' "2026-12-08 $1" +%s; }   # a Tuesday

reset
run; check "no action is refused" '[ $rc = 2 ]'
run nuke --only r/x; check "an unknown action is refused" '[ $rc = 2 ]'
run commit --only ../x --message "fix: a"; check "a path escape is refused" '[ $rc = 2 ]'

# commit
echo y >>"$W/f"; echo secret >"$W/untracked"
run commit --only r/x --message "fix: y"
check "commit takes tracked changes" '[ $rc = 0 ] && [ "$(subject)" = "fix: y" ]'
check "commit leaves untracked files alone" '$G -C "$W" status --porcelain | grep -q "?? untracked"'
rm "$W/untracked"
echo a >"$W/a" && $G -C "$W" add a; echo z >>"$W/f"
run commit --only r/x --message "feat: a"
check "with something staged, only that is committed" '[ $rc = 0 ] && $G -C "$W" status --porcelain | grep -q " M f"'
$G -C "$W" checkout -q f
run commit --only r/x --message "fix: nothing"; check "commit with no change fails" '[ $rc = 1 ]'
echo y >>"$W/f"
run commit --only r/x --message "did stuff"; check "commit needs a conventional title" '[ $rc = 2 ]'
$G -C "$W" checkout -q f

# amend
h=$(head_of "$W"); echo b >>"$W/a"
run amend --only r/x
check "amend keeps the message" '[ $rc = 0 ] && [ "$(subject)" = "feat: a" ] && [ "$(head_of "$W")" != "$h" ] && [ -z "$($G -C "$W" status --porcelain)" ]'
run amend --only r/x --message "feat: better"; check "amend can reword" '[ $rc = 0 ] && [ "$(subject)" = "feat: better" ]'
run amend --only r/x; check "amend with nothing to do fails" '[ $rc = 1 ]'
$G -C "$W" push -q -u origin feat/x; h=$(head_of "$W")
run amend --only r/x --message "feat: again"
check "a pushed commit is never amended" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ]'

# revert, cherry-pick
reset
c=$(head_of "$W")
run revert --only r/x --commit "$c"
check "revert undoes the commit with a conventional title" '[ $rc = 0 ] && [ "$(subject)" = "revert: feat: x" ] && [ ! -e "$W/f" ]'
run cherry-pick --only r/x --commit "$c"
check "cherry-pick applies the commit" '[ $rc = 0 ] && [ "$(subject)" = "feat: x" ] && [ -e "$W/f" ]'
run cherry-pick --only r/x --commit HEAD~1; check "a commit is named by sha only" '[ $rc = 2 ]'
echo other >"$W/f" && $G -C "$W" commit -qam "fix: other"; h=$(head_of "$W")
run revert --only r/x --commit "$c"
check "a conflicting revert changes nothing" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ] && [ -z "$($G -C "$W" status --porcelain)" ]'
run cherry-pick --only r/x --commit "$c"
check "a conflicting cherry-pick changes nothing" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ] && [ -z "$($G -C "$W" status --porcelain)" ]'
echo dirty >>"$W/f"
run revert --only r/x --commit "$h"; check "revert refuses a dirty tree" '[ $rc = 1 ] && grep -q dirty "$W/f"'
$G -C "$W" checkout -q f; echo s >"$W/staged" && $G -C "$W" add staged
run revert --only r/x --commit "$h"
check "revert never commits what was already staged" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ]'

# sync
reset
advance_main g one
run sync --only r/x
check "sync rebases the branch on new main" '[ $rc = 0 ] && [ -e "$W/g" ] && [ "$(subject)" = "feat: x" ]'
check "sync fast-forwards local main" '[ -e "$T/mains/r/g" ]'
advance_main f clash; h=$(head_of "$W")
run sync --only r/x
check "a conflicting sync aborts" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ] && [ -z "$($G -C "$W" status --porcelain)" ]'
reset; $G -C "$W" push -q -u origin feat/x; advance_main g one; h=$(head_of "$W")
run sync --only r/x
check "sync never rewrites a pushed commit" '[ $rc = 1 ] && [ "$(head_of "$W")" = "$h" ]'

# branch
reset
run branch --only r/new --branch feat/new
check "branch makes a worktree from main" '[ $rc = 0 ] && [ "$($G -C "$T/root/r/new" symbolic-ref --short HEAD)" = feat/new ]'
run branch --only r/new --branch feat/other; check "an existing worktree is not replaced" '[ $rc = 1 ]'
run branch --only r/two --branch feat/new; check "an existing branch is not moved" '[ $rc = 1 ] && [ ! -e "$T/root/r/two" ]'
run branch --only r/bad --branch -x; check "a branch name cannot be an option" '[ $rc = 2 ]'

# tag
reset
run tag --only r/x --tag v1
check "a commit that is on no remote is not tagged" '[ $rc = 1 ] && ! remote_has refs/tags/v1'
$G -C "$W" push -q -u origin feat/x
AQ_VISIBILITY=PUBLIC AQ_NOW=$(at 10:00) run tag --only r/x --tag v1
check "the hold blocks a tag on a public repo" '[ $rc = 1 ] && ! remote_has refs/tags/v1 && [ -z "$($G -C "$W" tag)" ]'
run tag --only r/x --tag v1
check "tag is created and pushed" '[ $rc = 0 ] && remote_has refs/tags/v1'
echo y >>"$W/f"; $G -C "$W" commit -qam "fix: y"; $G -C "$W" push -q
run tag --only r/x --tag v1
check "an existing tag is not moved" '[ $rc = 1 ] && [ "$($G -C "$T/o/r.git" rev-parse "v1^{commit}")" != "$(head_of "$W")" ]'

# close-pr
reset
run close-pr --repo o/r --pr 4
check "your open PR is closed, its branch kept" '[ $rc = 0 ] && grep -q "^pr close 4 --repo o/r$" "$GHLOG"'
: >"$GHLOG"; PR_VIEW="them OPEN" run close-pr --repo o/r --pr 4
check "another author's PR is not closed" '[ $rc = 1 ] && ! grep -q "pr close" "$GHLOG"'
AQ_VISIBILITY=PUBLIC AQ_NOW=$(at 10:00) run close-pr --repo o/r --pr 4
check "the hold blocks closing on a public repo" '[ $rc = 1 ] && ! grep -q "pr close" "$GHLOG"'

# delete-branch
reset; $G -C "$W" push -q -u origin feat/x; h=$(head_of "$W")
run delete-branch --repo o/r --branch feat/x
check "a branch with no finished PR stays" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
PR_LIST='[{"headRefOid":"0000000","state":"MERGED","isCrossRepository":false}]' run delete-branch --repo o/r --branch feat/x
check "a branch that moved past its PR stays" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
PR_LIST="[{\"headRefOid\":\"$h\",\"state\":\"OPEN\",\"isCrossRepository\":false}]" run delete-branch --repo o/r --branch feat/x
check "a branch with an open PR stays" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
PR_LIST="[{\"headRefOid\":\"$h\",\"state\":\"MERGED\",\"isCrossRepository\":true}]" run delete-branch --repo o/r --branch feat/x
check "a fork PR does not count" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
both="[{\"headRefOid\":\"$h\",\"state\":\"MERGED\",\"isCrossRepository\":false},{\"headRefOid\":\"$h\",\"state\":\"OPEN\",\"isCrossRepository\":false}]"
PR_LIST=$both run delete-branch --repo o/r --branch feat/x
check "a merged PR does not cover an open one" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
done_pr="[{\"headRefOid\":\"$h\",\"state\":\"CLOSED\",\"isCrossRepository\":false}]"
BASE_PRS=1 PR_LIST=$done_pr run delete-branch --repo o/r --branch feat/x
check "a branch that is the base of an open PR stays" '[ $rc = 1 ] && remote_has refs/heads/feat/x'
run delete-branch --repo o/r --branch main; check "the default branch stays" '[ $rc = 1 ] && remote_has refs/heads/main'
PR_LIST=$done_pr run delete-branch --repo o/r --branch feat/x
check "a branch whose tip is in a closed PR is deleted" '[ $rc = 0 ] && ! remote_has refs/heads/feat/x && echo "$out" | grep -q "$h"'
$G -C "$W" push -q origin HEAD:master HEAD:trunk
PR_LIST=$done_pr run delete-branch --repo o/r --branch master; check "master stays, default or not" '[ $rc = 1 ] && remote_has refs/heads/master'
$G -C "$T/o/r.git" symbolic-ref HEAD refs/heads/trunk
PR_LIST=$done_pr run delete-branch --repo o/r --branch trunk; check "a default branch of any name stays" '[ $rc = 1 ] && remote_has refs/heads/trunk'

echo "git actions: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
