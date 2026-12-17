#!/usr/bin/env bash
# Tests the queue web API (bin/agent-queue-web.mjs): /api/jobs is `later list`, /api/log is a job's log tail,
# static files come from web/dist, other hosts and bad names are refused, POST needs Origin.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WEB=${WEB:-$HERE/../bin/agent-queue-web.mjs}
T=$(mktemp -d)
pid=
trap '[[ -n "$pid" ]] && kill "$pid" 2>/dev/null; rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_WEB_PORT=$(( 20000 + RANDOM % 20000 )) AQ_WEB_DIST=$T/dist AQ_ROOT=$T/wt
mkdir -p "$T/q/pending" "$T/q/done" "$T/q/logs" "$T/q/reports" "$T/dist" "$T/wt/laterq/web-app"
echo 'hello log' >"$T/q/logs/2026-12-15T21-49_first.log"
echo 'not a log' >"$T/q/secret.log"
{ head -c 70000 /dev/zero | tr '\0' x; echo; echo THE-END; } >"$T/q/logs/2026-12-15T21-48_big.log"
printf '# run: merge-pr\n# repo: o/r\n# depends-on: 2026-12-15T21-49_first.job\n' >"$T/q/pending/2026-12-15T21-50_second.job"
printf '# run: merge-pr\n# repo: o/r\n' >"$T/q/done/2026-12-15T21-49_first.job"
printf '{"ts":"2026-12-15T21:49:00","event":"queued","job":"2026-12-15T21-49_first.job"}\n' >"$T/q/activity.jsonl"
echo '# report' >"$T/q/reports/status.md"
printf '<!doctype html><title>Later queue</title><div id="root"></div>\n' >"$T/dist/index.html"
echo gitdir: /tmp >"$T/wt/laterq/web-app/.git"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
U=http://127.0.0.1:$AQ_WEB_PORT
code() { curl -s -o /dev/null -w "%{http_code}" "$@"; }

node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/api/jobs" && break; sleep 0.1; done

J=$(curl -s "$U/api/jobs")
check "jobs lists both piles" '[[ $(jq -r "[.jobs[].pile] | sort | join(\",\")" <<<"$J") == done,pending ]]'
check "jobs carries later list fields" '[[ $(jq -r ".jobs[] | select(.pile == \"pending\") | \"\(.kind) \(.repo) \(.depends_on) \(.waiting_on_dependency)\"" <<<"$J") == "merge-pr o/r 2026-12-15T21-49_first.job false" ]]'
check "jobs has generated_at" 'jq -e ".generated_at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$\")" <<<"$J" >/dev/null'
check "page is served from dist" 'curl -s "$U/" | grep -q "<title>Later queue</title>"'
check "localhost host is allowed" '[[ $(curl -s -o /dev/null -w "%{http_code}" -H "Host: localhost:$AQ_WEB_PORT" "$U/api/jobs") == 200 ]]'
check "other host is refused" '[[ $(code -H "Host: evil.example:$AQ_WEB_PORT" "$U/api/jobs") == 403 ]]'
check "POST without origin is refused" '[[ $(code -X POST -H "content-type: application/json" -d "{}" "$U/api/jobs") == 403 ]]'
check "unknown api path is 404" '[[ $(code "$U/api/nope") == 404 ]]'
check "a job's log is served" '[[ $(curl -s "$U/api/log?job=2026-12-15T21-49_first.job") == "hello log" ]]'
check "a job with no log is 404" '[[ $(code "$U/api/log?job=2026-12-15T21-50_second.job") == 404 ]]'
check "a name with a slash is refused" '[[ $(code "$U/api/log?job=..%2Fsecret.job") == 400 ]] && ! curl -s "$U/api/log?job=..%2Fsecret.job" | grep -q "not a log"'
check "a name without .job is refused" '[[ $(code "$U/api/log?job=x") == 400 && $(code "$U/api/log") == 400 ]]'
check "a long log is cut to its tail" 'L=$(curl -s "$U/api/log?job=2026-12-15T21-48_big.job"); [[ $L == "[earlier output cut"* && $L == *THE-END && ${#L} -lt 66000 ]]'
check "log keeps the host check" '[[ $(code -H "Host: evil.example:$AQ_WEB_PORT" "$U/api/log?job=2026-12-15T21-49_first.job") == 403 ]]'
check "activity lists events" '[[ $(curl -s "$U/api/activity" | jq -r ".events[0].event") == queued ]]'
check "reports lists markdown" '[[ $(curl -s "$U/api/reports" | jq -r ".reports[0].name") == status.md ]]'
check "one report is served" '[[ $(curl -s "$U/api/reports/status.md") == "# report" ]]'
check "worktrees lists checkouts" '[[ $(curl -s "$U/api/worktrees" | jq -r ".worktrees[0]") == laterq/web-app ]]'

kill "$pid"; pid=
export AQ_WEB_DIST=$T/missing
node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/api/jobs" && break; sleep 0.1; done
check "unbuilt app is 503" '[[ $(code "$U/") == 503 ]]'

kill "$pid"; pid=
LATER=/bin/false AQ_WEB_DIST=$T/dist node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/" && break; sleep 0.1; done
check "a failing later list is a 500 with an error" '[[ $(curl -s -w " %{http_code}" "$U/api/jobs") == *"\"error\""*" 500" ]]'

kill "$pid"; pid=
printf '%s\n' '#!/bin/sh' "echo $T/q/pending/stub.job" >"$T/later"; chmod +x "$T/later"
LATER=$T/later AQ_WEB_DIST=$T/dist node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/api/jobs" && break; sleep 0.1; done
Q=$(curl -s -X POST -H "content-type: application/json" -H "Origin: http://127.0.0.1:$AQ_WEB_PORT" -d '{"run":"merge-pr","repo":"o/r"}' "$U/api/jobs")
check "POST queue with origin succeeds" '[[ $(jq -r ".ok" <<<"$Q") == true && $(jq -r ".job" <<<"$Q") == stub.job && $(jq -r ".pile" <<<"$Q") == pending ]]'

echo "agent-queue-web: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
