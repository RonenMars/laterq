#!/usr/bin/env bash
# Tests agent-queue-log: one valid JSON line per event, safe escaping, parallel appends, old/archive.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LOG=${LOG:-$HERE/../bin/agent-queue-log}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q
A=$T/q/activity.jsonl
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

"$LOG" queued --job a.job --repo o/r --from codex --detail "merge PR 7"; rc=$?
check "append succeeds and creates the file" '[ $rc = 0 ] && [ -f $A ]'
check "one line" '[ "$(wc -l < $A | tr -d " ")" = 1 ]'
check "line is valid JSON" 'jq -e . $A >/dev/null'
check "fields are set" '[ "$(jq -r "[.event,.job,.repo,.from,.detail]|join(\"|\")" $A)" = "queued|a.job|o/r|codex|merge PR 7" ]'
check "ts is a local ISO time" 'jq -r .ts $A | grep -Eq "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$"'
check "sha and pr are kept" '"$LOG" merged --pr 7 --sha abc123; jq -s -e ".[1].pr == \"7\" and .[1].sha == \"abc123\"" $A >/dev/null'
check "unset fields are absent" 'jq -s -e ".[1] | has(\"job\") | not" $A >/dev/null'

"$LOG" failed --detail $'quote " backslash \\ newline\nsecond line' 
check "hostile detail stays one valid line" '[ "$(wc -l < $A | tr -d " ")" = 3 ] && jq -s -e ".[2].detail | contains(\"quote\")" $A >/dev/null'

check "missing event is a usage error" '"$LOG" >/dev/null 2>&1; [ $? = 2 ]'
check "unknown flag is a usage error" '"$LOG" x --bogus 1 >/dev/null 2>&1; [ $? = 2 ]'
check "unwritable queue dir does not fail the caller" 'AGENT_QUEUE_DIR=/dev/null/x "$LOG" x >/dev/null 2>&1'

rm -f $A
for i in $(seq 1 40); do "$LOG" tick --job j$i --detail "parallel $i" & done; wait
check "40 parallel appends give 40 whole lines" '[ "$(wc -l < $A | tr -d " ")" = 40 ] && jq -s -e "length == 40" $A >/dev/null'

# old / archive: lines older than 31 days move to archive/activity-<their month>.jsonl
rm -f $A
old1=$(date -v-60d +%Y-%m-%dT10:00:00); old2=$(date -v-40d +%Y-%m-%dT10:00:00); new=$(date -v-5d +%Y-%m-%dT10:00:00)
printf '%s\n' "{\"ts\":\"$old1\",\"event\":\"done\",\"job\":\"o1\"}" "{\"ts\":\"$old2\",\"event\":\"done\",\"job\":\"o2\"}" "{\"ts\":\"$new\",\"event\":\"done\",\"job\":\"n1\"}" > $A
check "old counts lines older than 31 days" '[ "$("$LOG" old)" = 2 ]'
"$LOG" archive >/dev/null; rc=$?
check "archive succeeds" '[ $rc = 0 ]'
check "recent line stays" '[ "$(wc -l < $A | tr -d " ")" = 1 ] && grep -q n1 $A'
check "old lines land in their month files" '[ -f $T/q/archive/activity-${old1:0:7}.jsonl ] && grep -q o1 $T/q/archive/activity-${old1:0:7}.jsonl && grep -q o2 $T/q/archive/activity-${old2:0:7}.jsonl'
check "nothing is lost" 'n=$(cat $T/q/archive/*.jsonl $A | wc -l | tr -d " "); [ $n = 3 ]'
check "old is 0 afterwards" '[ "$("$LOG" old)" = 0 ]'
"$LOG" archive >/dev/null
check "archive twice does not duplicate" '[ "$(cat $T/q/archive/*.jsonl $A | wc -l | tr -d " ")" = 3 ]'
printf '%s\n' "{\"ts\":\"$old1\",\"event\":\"done\",\"job\":\"o3\"}" >> $A
"$LOG" archive >/dev/null
check "archive appends to an existing month file" '[ "$(grep -c . $T/q/archive/activity-${old1:0:7}.jsonl)" -ge 2 ]'
check "old on a missing log is 0" 'rm -rf $T/q; [ "$("$LOG" old)" = 0 ]'

echo "agent-queue-log: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
