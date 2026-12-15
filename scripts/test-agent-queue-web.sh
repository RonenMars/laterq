#!/usr/bin/env bash
# Tests the queue web page (bin/agent-queue-web.mjs): /jobs is `later list`, /log is a job's log tail, the page is
# served, and other hosts, methods, paths and job names are refused.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
WEB=${WEB:-$HERE/../bin/agent-queue-web.mjs}
T=$(mktemp -d)
pid=
trap '[[ -n "$pid" ]] && kill "$pid" 2>/dev/null; rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_WEB_PORT=$(( 20000 + RANDOM % 20000 ))
mkdir -p "$T/q/pending" "$T/q/done" "$T/q/logs"
echo 'hello log' >"$T/q/logs/2026-12-15T21-49_first.log"
echo 'not a log' >"$T/q/secret.log"
{ head -c 70000 /dev/zero | tr '\0' x; echo; echo THE-END; } >"$T/q/logs/2026-12-15T21-48_big.log"
printf '# run: merge-pr\n# repo: o/r\n# depends-on: 2026-12-15T21-49_first.job\n' >"$T/q/pending/2026-12-15T21-50_second.job"
printf '# run: merge-pr\n# repo: o/r\n' >"$T/q/done/2026-12-15T21-49_first.job"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
U=http://127.0.0.1:$AQ_WEB_PORT

node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/jobs" && break; sleep 0.1; done

J=$(curl -s "$U/jobs")
check "jobs lists both piles" '[[ $(jq -r "[.jobs[].pile] | sort | join(\",\")" <<<"$J") == done,pending ]]'
check "jobs carries later list fields" '[[ $(jq -r ".jobs[] | select(.pile == \"pending\") | \"\(.kind) \(.repo) \(.depends_on) \(.waiting_on_dependency)\"" <<<"$J") == "merge-pr o/r 2026-12-15T21-49_first.job false" ]]'
check "jobs has generated_at" 'jq -e ".generated_at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$\")" <<<"$J" >/dev/null'
check "page is served" 'curl -s "$U/" | grep -q "<title>Later queue</title>"'
check "localhost host is allowed" '[[ $(curl -s -o /dev/null -w "%{http_code}" -H "Host: localhost:$AQ_WEB_PORT" "$U/jobs") == 200 ]]'
check "other host is refused" '[[ $(curl -s -o /dev/null -w "%{http_code}" -H "Host: evil.example:$AQ_WEB_PORT" "$U/jobs") == 403 ]]'
check "POST is refused" '[[ $(curl -s -o /dev/null -w "%{http_code}" -X POST "$U/jobs") == 405 ]]'
check "unknown path is 404" '[[ $(curl -s -o /dev/null -w "%{http_code}" "$U/nope") == 404 ]]'
code() { curl -s -o /dev/null -w "%{http_code}" "$@"; }
check "a job's log is served" '[[ $(curl -s "$U/log?job=2026-12-15T21-49_first.job") == "hello log" ]]'
check "a job with no log is 404" '[[ $(code "$U/log?job=2026-12-15T21-50_second.job") == 404 ]]'
check "a name with a slash is refused" '[[ $(code "$U/log?job=..%2Fsecret.job") == 400 ]] && ! curl -s "$U/log?job=..%2Fsecret.job" | grep -q "not a log"'
check "a name without .job is refused" '[[ $(code "$U/log?job=x") == 400 && $(code "$U/log") == 400 ]]'
check "a long log is cut to its tail" 'L=$(curl -s "$U/log?job=2026-12-15T21-48_big.job"); [[ $L == "[earlier output cut"* && $L == *THE-END && ${#L} -lt 66000 ]]'
check "log keeps the host check" '[[ $(code -H "Host: evil.example:$AQ_WEB_PORT" "$U/log?job=2026-12-15T21-49_first.job") == 403 ]]'
check "page script parses" 'curl -s "$U/" | sed -n "/<script>/,/<\/script>/p" | sed "1d;\$d" >"$T/page.js" && node --check "$T/page.js"'

kill "$pid"; pid=
LATER=/bin/false node "$WEB" >"$T/out" 2>&1 & pid=$!
for _ in $(seq 50); do curl -s -o /dev/null "$U/" && break; sleep 0.1; done
check "a failing later list is a 500 with an error" '[[ $(curl -s -w " %{http_code}" "$U/jobs") == *"\"error\""*" 500" ]]'

echo "agent-queue-web: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
