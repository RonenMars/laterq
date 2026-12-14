#!/usr/bin/env bash
# Tests bin/agent-queue-report: window, bullets, the claude -p call, marker, failure fallback.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPORT=${REPORT:-$HERE/../bin/agent-queue-report}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AGENT_QUEUE_NOTIFY=$T/notify AQ_REPORT_TO=me@example.com AQ_CLAUDE=$T/claude
printf '#!/bin/bash\necho "$1" >> "%s/notes"\n' "$T" > "$T/notify"; chmod +x "$T/notify"
# fake claude: records args and prompt, replies per $T/reply (default: SENT m1), exits per $T/rc
cat > "$T/claude" <<'EOS'
#!/bin/bash
T=$(dirname "$0")
n=$(cat "$T/calls" 2>/dev/null || echo 0); echo $((n + 1)) > "$T/calls"
printf '%s\n' "$@" > "$T/args"
cat "$T/reply" 2>/dev/null || echo "SENT m1"
exit "$(cat "$T/rc" 2>/dev/null || echo 0)"
EOS
chmod +x "$T/claude"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
fresh() { rm -rf "$T/q" "$T/calls" "$T/args" "$T/reply" "$T/rc" "$T/notes"; mkdir -p "$T/q/reports"; echo 2019-12-31T00:00:00 > "$T/q/reports/last"; }
ev() { jq -nc --arg ts "$1" --arg event "$2" --arg job "${3:-}" --arg repo "${4:-}" --arg from "${5:-}" --arg detail "${6:-}" --arg pr "${7:-}" --arg sha "${8:-}" \
  '{ts:$ts,event:$event} + ({job:$job,repo:$repo,from:$from,detail:$detail,pr:$pr,sha:$sha} | with_entries(select(.value != "")))' >> "$T/q/activity.jsonl"; }
D=$(date +%Y-%m-%d); T0=$(date +%Y-%m-%dT%H:%M:%S)
prompt() { cat "$T/args"; }

# 1. nothing finished: no email, no error
fresh; ev 2020-01-01T19:00:00 lock-taken "" o/r "" "pid 1"; ev 2020-01-01T19:01:00 started a.job o/r
"$REPORT"; rc=$?
check "nothing finished: exit 0" '[ $rc = 0 ]'
check "nothing finished: claude is not called" '[ ! -e $T/calls ]'
check "nothing finished: the marker still moves" '[ ! "$(cat $T/q/reports/last)" \< "$T0" ]'

# 2. a done and a failed job
fresh
ev 2020-01-01T18:00:00 done 2026-12-02T18-00_old.job o/z codex "ran 1s"
mkdir -p "$T/q/reports"; echo 2020-01-01T18:30:00 > "$T/q/reports/last"
ev 2020-01-01T19:00:00 started 2026-12-02T19-00_merge-pr-o-r-7-11.job o/r codex
ev 2020-01-01T19:00:00 started 2026-12-02T19-00_merge-pr-o-r-7-11.job o/r codex
ev 2020-01-01T19:05:00 merged merge-pr-7 o/r codex "" 7 abcdef1234567
ev 2020-01-01T19:05:01 done 2026-12-02T19-00_merge-pr-o-r-7-11.job o/r codex "ran 301s"
ev 2020-01-01T19:10:00 started 2026-12-02T19-10_merge-pr-o-q-8-12.job o/q codex
ev 2020-01-01T19:10:00 stopped merge-pr-8 o/q codex "CI failed on the PR" 8
ev 2020-01-01T19:10:01 failed 2026-12-02T19-10_merge-pr-o-q-8-12.job o/q codex "exit 1 after 40s"
ev 2020-01-01T18:30:00 done at-boundary.job o/boundary codex "ran 1s"
ev 2099-01-01T00:00:00 done future.job o/future codex "ran 1s"
ev 2020-01-01T19:30:00 started b.job o/r codex
ev 2020-01-01T19:31:00 done b.job o/r codex "ran 5s"
ev 2020-01-01T19:20:00 pushed push-prs o/r "" "feat/x, 2 commit(s)"
"$REPORT"; rc=$?
check "report succeeds" '[ $rc = 0 ]'
check "claude is called once" '[ "$(cat $T/calls)" = 1 ]'
check "only the mail tools are allowed" 'prompt | grep -qx "ToolSearch,mcp__claude_ai_Gmail__send_message" && ! prompt | grep -q -e Bash -e Write -e Edit'
check "permission mode is dontAsk with a budget cap" 'prompt | grep -qx dontAsk && prompt | grep -q -x -e "--max-budget-usd" '
check "recipient comes from AQ_REPORT_TO" 'prompt | grep -q "me@example.com"'
check "header counts done and failed" 'prompt | grep -q "2 done, 1 failed"'
check "done bullet carries the merge" 'prompt | grep -q "merge-pr-o-r-7.*finished successfully.*merged PR 7 as abcdef1"'
check "failed bullet carries the stop reason" 'prompt | grep -q "merge-pr-o-q-8.*failed.*CI failed on the PR"'
check "a push is reported" 'prompt | grep -q "push-prs.*feat/x"'
check "an unrelated job gets no merge sentence" '! prompt | grep "Job b for" | grep -q merged && prompt | grep -q "Job b for"'
check "jobs before the last report are left out" '! prompt | grep -q "_old\|old.job\|o/z"'
check "an event exactly at the last report time is left out" '! prompt | grep -q "o/boundary"'
check "an event after now is left out" '! prompt | grep -q "o/future"'
check "every bullet is a sentence of 6+ words" 'prompt | grep "^- " | awk "NF < 7 { bad = 1 } END { exit bad }"'
check "marker moved to now" '[ ! "$(cat $T/q/reports/last)" \< "$T0" ]'
"$REPORT"
check "a second run with nothing new sends nothing" '[ "$(cat $T/calls)" = 1 ]'

# 3. the send fails
fresh; ev 2020-01-01T19:00:00 done a.job o/r codex "ran 2s"; echo 1 > "$T/rc"
"$REPORT"; rc=$?
check "failed send: exit 1" '[ $rc = 1 ]'
check "failed send: notification" 'grep -q "report" $T/notes'
check "failed send: marker does not move" '[ "$(cat $T/q/reports/last)" = 2019-12-31T00:00:00 ]'
check "failed send: report saved to a file" 'ls $T/q/reports/*.md >/dev/null 2>&1 && grep -q "Job a for" $T/q/reports/*.md'
fresh; ev 2020-01-01T19:00:00 done a.job o/r codex "ran 2s"; echo "I could not find the tool" > "$T/reply"
"$REPORT"; rc=$?
check "exit 0 without SENT counts as a failure" '[ $rc = 1 ] && [ "$(cat $T/q/reports/last)" = 2019-12-31T00:00:00 ]'
echo "SENT m2" > "$T/reply"; rm -f "$T/rc"
"$REPORT"
check "the retry reports the same job" '[ ! "$(cat $T/q/reports/last)" \< "$T0" ] && prompt | grep -q "Job a for"'

# --send: one report from stdin, the marker stays
fresh
echo "- r/x on feat/x: 1 unpushed" | "$REPORT" --send "Agent queue status"; rc=$?
check "--send mails stdin under its subject and leaves the marker" '[ $rc = 0 ] && prompt | grep -qx "Subject: Agent queue status" && prompt | grep -qx -- "- r/x on feat/x: 1 unpushed" && prompt | grep -qx "To: me@example.com" && [ "$(cat $T/q/reports/last)" = 2019-12-31T00:00:00 ]'
echo FAILED > "$T/reply"
echo "- a" | "$REPORT" --send "S"; rc=$?
check "--send that was not sent exits 1 and saves the body" '[ $rc = 1 ] && grep -qx -- "- a" $T/q/reports/*.md && [ -s $T/notes ]'

echo "agent-queue-report: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
