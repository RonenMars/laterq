#!/usr/bin/env bash
# Tests bin/agent-queue-merge-pr against a real local git origin, real worktrees and a fake gh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
MERGE=${MERGE:-$HERE/../bin/agent-queue-merge-pr}
T=$(mktemp -d); trap 'rm -rf "$T"; kill $SLEEPER 2>/dev/null' EXIT
GIT=/opt/homebrew/bin/git
S=$T/S
export GIT S AQ_SSH_INIT=
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; [ -n "${VERBOSE:-}" ] && sed 's/^/    | /' "$T/out"; fi; }
sleep 600 & SLEEPER=$!

mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'E'
#!/usr/bin/env bash
# fake gh: state lives in $S; hooks $S/hook.<cmd>.<n> and $S/hook.<cmd>.always run on the nth call
cmd="$1 $2"; k=${cmd// /_}
n=$(( $(cat "$S/n.$k" 2>/dev/null || echo 0) + 1 )); echo $n > "$S/n.$k"
[ -f "$S/hook.$k.$n" ] && bash "$S/hook.$k.$n"
[ -f "$S/hook.$k.always" ] && bash "$S/hook.$k.always"
case "$cmd" in
  "repo view") [ -f "$S/visfail" ] && exit 1; cat "$S/vis" ;;
  "pr list") jq -r '.[].number' "$S/prlist.json" ;;
  "pr view") h=$(jq -r .headRefName "$S/pr.json")
    o=$($GIT -C "$ORIGIN" rev-parse --verify -q "$h")
    jq --arg o "$o" --arg m "$(cat "$S/mss" 2>/dev/null || echo CLEAN)" --arg mc "$(cat "$S/mc" 2>/dev/null)" \
      '.headRefOid=$o | .mergeStateStatus=$m | if $mc!="" then .mergeCommit={oid:$mc} else . end' "$S/pr.json" ;;
  "pr checks") cat "$S/checks.json"; [ -f "$S/checks.pending" ] && exit 8; exit 0 ;;
  "pr merge") echo "$*" >> "$S/margs"
    want=$(sed 's/.*--match-head-commit //' <<<"$*"); have=$($GIT -C "$ORIGIN" rev-parse feat)
    [ "${want%% *}" = "$have" ] || { echo "head mismatch" >&2; exit 1; }
    [ -f "$S/nomerge" ] && exit 0
    jq '.state="MERGED"' "$S/pr.json" > "$S/t" && mv "$S/t" "$S/pr.json"; echo "$have" > "$S/mc" ;;
  "run list") case "$*" in *--created*) echo x >> "$S/statq"; cat "$S/stats.json" ;; *) cat "$S/mainruns.json" ;; esac ;;
esac
exit 0
E
chmod +x "$T/bin/gh"
printf '#!/bin/bash\necho "$1" >> "%s/notes"\n' "$T" > "$T/notify"; chmod +x "$T/notify"

cm() { $GIT -C "$T/work" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
# advance_main <file> <content>: a new commit on origin/main
advance_main() { ( cd "$T/work" && cm checkout -q main && echo "$2" > "$1" && cm add "$1" && cm commit -qm "main $1" && cm push -q origin main ); }

setup() {
  rm -rf "$T"/origin.git "$T"/work "$T"/wt "$S" "$T"/q "$T"/notes "$T"/out; mkdir -p "$S" "$T/wt/r"
  export ORIGIN=$T/origin.git
  $GIT init -q --bare -b main "$ORIGIN"; $GIT clone -q "$ORIGIN" "$T/work" 2>/dev/null
  ( cd "$T/work" && cm checkout -q -b main 2>/dev/null; echo a > f && cm add f && cm commit -qm A && cm push -q origin main
    cm checkout -q -b feat && echo 1 > g && cm add g && cm commit -qm feat && cm push -q origin feat && cm checkout -q main )
  $GIT -C "$T/work" worktree add -q "$T/wt/r/feat" feat
  echo PRIVATE > "$S/vis"
  echo '{"state":"OPEN","isDraft":false,"author":{"login":"RonenMars"},"baseRefName":"main","headRefName":"feat","isCrossRepository":false}' > "$S/pr.json"
  echo '[{"number":7}]' > "$S/prlist.json"
  echo '[{"name":"ci","bucket":"pass"}]' > "$S/checks.json"
  echo '[{"status":"completed","conclusion":"success"}]' > "$S/mainruns.json"
  echo '[]' > "$S/stats.json"
}
pr_set() { jq "$1" "$S/pr.json" > "$S/t" && mv "$S/t" "$S/pr.json"; }
feat_head() { $GIT -C "$ORIGIN" rev-parse feat; }
run_merge() {
  GH=$T/bin/gh AGENT_QUEUE_DIR=$T/q AGENT_QUEUE_WORKTREES=$T/wt AGENT_QUEUE_NOTIFY=$T/notify \
  MERGE_POLL=0.05 MERGE_SETTLE=0 MERGE_TIMEOUT_FLOOR=1 MERGE_TIMEOUT_DEFAULT=2 AGENT_QUEUE_LOCK_POLL=0.05 \
  AQ_SSH_INIT= MERGE_NOW=${NOW:-"1 0300"} "$MERGE" --repo o/r --pr 7 "$@" > "$T/out" 2>&1
}
run_merge_branch() {
  GH=$T/bin/gh AGENT_QUEUE_DIR=$T/q AGENT_QUEUE_WORKTREES=$T/wt AGENT_QUEUE_NOTIFY=$T/notify \
  MERGE_POLL=0.05 MERGE_SETTLE=0 MERGE_TIMEOUT_FLOOR=1 MERGE_TIMEOUT_DEFAULT=2 AGENT_QUEUE_LOCK_POLL=0.05 \
  AQ_SSH_INIT= MERGE_NOW=${NOW:-"1 0300"} "$MERGE" --repo o/r --branch feat "$@" > "$T/out" 2>&1
}
merged() { [ -s "$S/margs" ]; }

# --- arguments
setup
"$MERGE" --repo 'bad repo' --pr 7 >/dev/null 2>&1; check "bad repo is refused" '[ $? = 2 ]'
"$MERGE" --repo o/r --pr 7x >/dev/null 2>&1; check "non-numeric pr is refused" '[ $? = 2 ]'
"$MERGE" --repo o/r >/dev/null 2>&1; check "missing pr is refused" '[ $? = 2 ]'
"$MERGE" --repo o/r --pr 7 --branch feat >/dev/null 2>&1; check "pr and branch together are refused" '[ $? = 2 ]'

# --- happy path, branch already up to date
setup; before=$(feat_head)
run_merge; rc=$?
check "up-to-date PR merges" '[ $rc = 0 ] && merged'
check "merge is a squash pinned to the head sha" 'grep -q -- "--squash --match-head-commit $before" $S/margs'
check "merge does not use --auto or --admin" '! grep -q -e --auto -e --admin $S/margs'
check "nothing is pushed when up to date" '[ "$(feat_head)" = "$before" ]'
check "merge is logged with the merge commit" 'jq -s -e "map(select(.event == \"merged\" and .pr == \"7\" and .repo == \"o/r\" and (.sha | length > 6))) | length == 1" $T/q/activity.jsonl >/dev/null'
check "start alert names the repo and PR" 'grep -q "o/r" $T/notes && grep -q "7" $T/notes'
check "lock is released" '[ ! -e $T/q/locks/o__r.lock ]'

setup; before=$(feat_head)
run_merge_branch; rc=$?
check "--branch looks up the open PR and merges" '[ $rc = 0 ] && merged && grep -q -- "--match-head-commit $before" $S/margs'
setup; echo '[]' > "$S/prlist.json"
run_merge_branch; rc=$?
check "--branch with no open PR stops" '[ $rc = 1 ] && grep -q "no open PR for branch feat" $T/out && ! merged'
setup; echo '[{"number":7},{"number":8}]' > "$S/prlist.json"
run_merge_branch; rc=$?
check "--branch with two open PRs stops" '[ $rc = 1 ] && grep -q "no open PR for branch feat" $T/out && ! merged'

# --- PR gates
for case in 'state:.state="CLOSED"' 'draft:.isDraft=true' 'author:.author.login="someone"' 'fork:.isCrossRepository=true' 'head-is-base:.headRefName="main"'; do
  setup; pr_set "${case#*:}"; run_merge; rc=$?
  check "${case%%:*} is refused" '[ $rc = 1 ] && ! merged'
done
check "a refusal is logged as stopped with its reason" 'jq -s -e "map(select(.event == \"stopped\" and .pr == \"7\" and (.detail | length > 5))) | length == 1" $T/q/activity.jsonl >/dev/null'
check "a refusal is not logged as merged" '! grep -q "\"merged\"" $T/q/activity.jsonl'

# --- hours rule
setup; echo PUBLIC > "$S/vis"; NOW="2 1000" run_merge; rc=$?
check "public repo inside the held window fails with held" '[ $rc = 1 ] && ! merged && grep -q held $T/out'
setup; echo PUBLIC > "$S/vis"; NOW="5 1000" run_merge; rc=$?
check "public repo on Friday is not held" '[ $rc = 0 ] && merged'
setup; echo PUBLIC > "$S/vis"; NOW="2 2000" run_merge; rc=$?
check "public repo after 18:30 is not held" '[ $rc = 0 ] && merged'
setup; echo PUBLIC > "$S/vis"; NOW="2 0830" run_merge; rc=$?
check "public repo before 09:00 is not held" '[ $rc = 0 ] && merged'
setup; touch "$S/visfail"; NOW="2 1000" run_merge; rc=$?
check "unreadable visibility is held inside the window" '[ $rc = 1 ] && ! merged'
setup; echo PRIVATE > "$S/vis"; NOW="2 1000" run_merge; rc=$?
check "private repo has no hours" '[ $rc = 0 ] && merged'
setup; echo INTERNAL > "$S/vis"; NOW="2 1000" run_merge; rc=$?
check "internal repo has no hours" '[ $rc = 0 ] && merged'
setup; echo PUBLIC > "$S/vis"; echo '{"push_anytime": ["o/r"]}' > "$T/anytime.json"; NOW="2 1000" AQ_POLICY=$T/anytime.json run_merge; rc=$?
check "a repo in the policy's push_anytime has no hours" '[ $rc = 0 ] && merged'
setup; echo PUBLIC > "$S/vis"; echo '{"push_anytime": ["o/other"]}' > "$T/anytime.json"; NOW="2 1000" AQ_POLICY=$T/anytime.json run_merge; rc=$?
check "a public repo not in push_anytime is held" '[ $rc = 1 ] && ! merged'

# --- worktree
setup; $GIT -C "$T/work" worktree remove --force "$T/wt/r/feat"; run_merge; rc=$?
check "no worktree for the branch fails" '[ $rc = 1 ] && ! merged && grep -q worktree $T/out'
# a worktree folder named after the checkout, not the repo: found by its origin
setup; mkdir -p "$T/wt/x-r"; $GIT -C "$T/work" worktree move "$T/wt/r/feat" "$T/wt/x-r/feat"; cm config remote.origin.url "git@github.com:o/r.git"; cm config "url.$ORIGIN.insteadOf" "git@github.com:o/r.git"; run_merge; rc=$?
check "a worktree under another folder name is found by its origin" '[ $rc = 0 ] && merged'
setup; mkdir -p "$T/wt/x-r"; $GIT -C "$T/work" worktree move "$T/wt/r/feat" "$T/wt/x-r/feat"; cm config remote.origin.url "git@github.com:o/other-r.git"; cm config "url.$ORIGIN.insteadOf" "git@github.com:o/other-r.git"; run_merge; rc=$?
check "a worktree on the branch of another repo is not used" '[ $rc = 1 ] && ! merged && grep -q worktree $T/out'
setup; echo dirty > "$T/wt/r/feat/g"; run_merge; rc=$?
check "dirty worktree fails" '[ $rc = 1 ] && ! merged'
setup; ( cd "$T/wt/r/feat" && echo l > local && $GIT add local && $GIT -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm local ); run_merge; rc=$?
check "worktree ahead of the PR head fails" '[ $rc = 1 ] && ! merged'

# --- rebase
setup; advance_main h 2; before=$(feat_head); run_merge; rc=$?
check "BEHIND branch is rebased, pushed and merged" '[ $rc = 0 ] && merged && [ "$(feat_head)" != "$before" ] && $GIT -C $ORIGIN merge-base --is-ancestor main feat'
check "merge pins the rebased sha" 'grep -q -- "--match-head-commit $(feat_head)" $S/margs'
check "push touched only the PR branch" '[ "$($GIT -C $ORIGIN rev-parse main)" = "$($GIT -C $T/work rev-parse main)" ]'
setup; ( cd "$T/work" && cm checkout -q main && echo m > g && cm add g && cm commit -qm conflicting && cm push -q origin main ); before=$(feat_head); run_merge; rc=$?
check "rebase conflict fails, pushes nothing, merges nothing" '[ $rc = 1 ] && ! merged && [ "$(feat_head)" = "$before" ]'
check "conflicted rebase is aborted" '! $GIT -C $T/wt/r/feat status | grep -q "rebase in progress" && [ -z "$($GIT -C $T/wt/r/feat status --porcelain)" ]'
setup; advance_main h 2
push_feat_hook() { # <hook file> <file>: another clone pushes a commit to feat
  echo "d=\$(mktemp -d) && git clone -q $ORIGIN \$d/c && cd \$d/c && git checkout -q feat && echo x > $2 && git add $2 && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm other && git push -q origin feat" > "$1"
}
push_feat_hook "$S/hook.pr_view.2" race
run_merge; rc=$?
check "a rejected lease fails the job" '[ $rc = 1 ] && ! merged'
setup; advance_main h 2; echo BLOCKED > "$S/mss"; run_merge; rc=$?
check "BLOCKED that stays with CI green fails" '[ $rc = 1 ] && ! merged'
# a required check still running reads as BLOCKED right after the push; it clears once CI is green
setup; advance_main h 2; echo BLOCKED > "$S/mss"; echo "echo CLEAN > $S/mss" > "$S/hook.pr_view.4"; run_merge; rc=$?
check "BLOCKED while CI runs, then CLEAN, merges" '[ $rc = 0 ] && merged'

# --- CI wait
setup; echo '[]' > "$S/checks.json"; run_merge; rc=$?
check "empty check list times out" '[ $rc = 1 ] && ! merged'
setup; echo '[{"name":"ci","bucket":"pass"},{"name":"lint","bucket":"fail"}]' > "$S/checks.json"; s=$SECONDS; run_merge; rc=$?
check "a failing check stops at once" '[ $rc = 1 ] && ! merged && [ $((SECONDS - s)) -lt 2 ]'
setup; echo '[{"name":"ci","bucket":"pass"},{"name":"lint","bucket":"pending"}]' > "$S/checks.json"; touch "$S/checks.pending"; run_merge; rc=$?
check "a pending check times out" '[ $rc = 1 ] && ! merged && grep -q "timed out" $T/out'
setup; echo '[{"name":"ci","bucket":"pass"},{"name":"x","bucket":"skipping"}]' > "$S/checks.json"; run_merge; rc=$?
check "skipped checks count as passing" '[ $rc = 0 ] && merged'
setup; push_feat_hook "$S/hook.pr_checks.1" more
run_merge; rc=$?
check "head moving during the wait fails" '[ $rc = 1 ] && ! merged && grep -q "head moved" $T/out'
setup; advance_main h 2
echo "( cd $T/work && git checkout -q main && echo 2 > i && git add i && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm i && git push -q origin main )" > "$S/hook.pr_checks.1"
run_merge; rc=$?
check "BEHIND again after the wait rebases again and merges" '[ $rc = 0 ] && merged && $GIT -C $ORIGIN merge-base --is-ancestor main feat'
setup; advance_main h 2
echo "( cd $T/work && git checkout -q main && date +%N > i\$RANDOM && git add . && git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -qm i && git push -q origin main )" > "$S/hook.pr_checks.always"
run_merge; rc=$?
check "a base that keeps moving fails after three rounds" '[ $rc = 1 ] && ! merged && grep -q "keeps moving" $T/out'

# --- merge and verify
setup; touch "$S/nomerge"; run_merge; rc=$?
check "a merge that does not land fails" '[ $rc = 1 ]'
setup; echo '[{"status":"completed","conclusion":"failure"}]' > "$S/mainruns.json"; run_merge; rc=$?
check "red CI on main fails the job after merging" '[ $rc = 1 ] && merged && grep -q "main" $T/out'
setup; echo '[{"status":"in_progress","conclusion":null}]' > "$S/mainruns.json"; run_merge; rc=$?
check "main CI that never finishes times out" '[ $rc = 1 ] && merged && grep -q "timed out" $T/out'
setup; echo '[]' > "$S/mainruns.json"; run_merge; rc=$?
check "no runs on main times out" '[ $rc = 1 ] && merged'

# --- lock
setup; mkdir -p "$T/q/locks/o__r.lock"; printf 'pid=%s\njob=other\nstart=x\n' $SLEEPER > "$T/q/locks/o__r.lock/owner"; run_merge; rc=$?
check "a live lock held by another pid fails the job" '[ $rc = 1 ] && ! merged && [ -d $T/q/locks/o__r.lock ]'
setup; sleep 0 & D=$!; wait $D; mkdir -p "$T/q/locks/o__r.lock"; printf 'pid=%s\njob=old\nstart=x\n' $D > "$T/q/locks/o__r.lock/owner"; run_merge; rc=$?
check "a stale lock is replaced and the merge runs" '[ $rc = 0 ] && merged && [ ! -e $T/q/locks/o__r.lock ]'
setup; echo '[]' > "$S/checks.json"; run_merge
check "the lock is released after a failure" '[ ! -e $T/q/locks/o__r.lock ]'

# --- CI stats
stats6() { jq -nc '[range(0;6)|{headSha:("s\(.)"),startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:01:40Z",conclusion:"success",createdAt:"2026-11-20T10:00:00Z"}]' > "$S/stats.json"; }
setup; stats6; run_merge --print-timeout; rc=$?
check "first run computes the average and prints 2 x avg" '[ $rc = 0 ] && [ "$(tail -1 $T/out)" = 200 ]'
check "first run writes the stats file" '[ "$(jq -r .avgSeconds $T/q/ci-stats/o__r.json)" = 100 ] && [ "$(jq -r .samples $T/q/ci-stats/o__r.json)" = 6 ]'
check "stats file records the window and time" '[ "$(jq -r .windowDays $T/q/ci-stats/o__r.json)" = 45 ] && jq -e ".computedAt|fromdateiso8601" $T/q/ci-stats/o__r.json >/dev/null'
q=$(wc -l < "$S/statq"); run_merge --print-timeout
check "second run reuses the file without querying" '[ "$(tail -1 $T/out)" = 200 ] && [ $(wc -l < $S/statq) = $q ]'
jq '.computedAt="2020-01-01T00:00:00Z"|.avgSeconds=5' "$T/q/ci-stats/o__r.json" > "$S/t" && mv "$S/t" "$T/q/ci-stats/o__r.json"
run_merge --print-timeout
check "a file older than 45 days is recomputed" '[ "$(tail -1 $T/out)" = 200 ] && [ "$(jq -r .avgSeconds $T/q/ci-stats/o__r.json)" = 100 ] && [ $(wc -l < $S/statq) = $((q + 1)) ]'
setup; jq -nc '[range(0;4)|{headSha:("s\(.)"),startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:01:40Z",conclusion:"success",createdAt:"2026-11-20T10:00:00Z"}]' > "$S/stats.json"
run_merge --print-timeout
check "fewer than 5 samples use the default and write nothing" '[ "$(tail -1 $T/out)" = 2 ] && [ ! -e $T/q/ci-stats/o__r.json ]'
setup; jq -nc '[range(0;6)|{headSha:("s\(.)"),startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:01:40Z",conclusion:(if .<2 then "failure" else "success" end),createdAt:"2026-11-20T10:00:00Z"}]' > "$S/stats.json"
run_merge --print-timeout
check "commits with a failed run are not counted" '[ ! -e $T/q/ci-stats/o__r.json ]'
setup; jq -nc '[range(0;6)|{headSha:"same",startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:01:40Z",conclusion:"success",createdAt:"2026-11-20T10:00:00Z"}]' > "$S/stats.json"
run_merge --print-timeout
check "runs of one commit count as one sample" '[ ! -e $T/q/ci-stats/o__r.json ]'
setup; jq -nc '[{headSha:"a",startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:03:00Z",conclusion:"success"},{headSha:"a",startedAt:"2026-11-20T10:01:00Z",updatedAt:"2026-11-20T10:05:00Z",conclusion:"success"}]+[range(1;6)|{headSha:("s\(.)"),startedAt:"2026-11-20T10:00:00Z",updatedAt:"2026-11-20T10:05:00Z",conclusion:"success"}]' > "$S/stats.json"
run_merge --print-timeout
check "a commit lasts from its earliest start to its latest update" '[ "$(jq -r .avgSeconds $T/q/ci-stats/o__r.json)" = 300 ]'

# the gh() wrapper calls "$GH"; a plain default of "gh" would resolve to the wrapper itself and segfault (exit 139)
check "GH defaults to an absolute path, so the gh() wrapper cannot call itself" '[ "$(/bin/bash -c "GH=\${GH:-/opt/homebrew/bin/gh}; gh() { \"\$GH\" \"\$@\"; }; gh --version >/dev/null 2>&1; echo \$?")" = 0 ] && /usr/bin/grep -q "^GH=\${GH:-/" bin/agent-queue-merge-pr'

echo "agent-queue-merge-pr: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
