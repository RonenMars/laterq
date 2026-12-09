#!/usr/bin/env bash
# Tests bin/agent-queue-run against a throwaway queue dir: per-repo concurrency, cap, stale pids.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
RUN=${RUN:-$HERE/../bin/agent-queue-run}
T=$(mktemp -d); trap 'pkill -f "$T/q/running" 2>/dev/null; rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AGENT_QUEUE_NOTIFY=$T/notify AQ_SSH_INIT=
printf '#!/bin/bash\necho "$1" >> "%s/notes"\n' "$T" > "$T/notify"; chmod +x "$T/notify"
PASS=0 FAIL=0
ok()   { PASS=$((PASS + 1)); }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL: $*"; }
check() { if eval "$2"; then ok; else bad "$1"; fi; }
fresh() { rm -rf "$T/q" "$T/notes" "$T"/gate.* "$T"/ran.*; mkdir -p "$T/q/pending"; unset AGENT_QUEUE_CAP; }
# job <stamp-slug> <repo|-> <body...>: a job file; the body waits for gate.<slug> unless it starts with exit
job() {
  local n=$1.job r=$2; shift 2
  { echo '#!/bin/bash'; [ "$r" != - ] && echo "# repo: $r"; for h in "${HDR[@]:-}"; do [ -n "$h" ] && echo "$h"; done
    echo "$*"; } > "$T/q/pending/$n"
}
gated() { echo "touch '$T/ran.$1'; while [ ! -e '$T/gate.$1' ]; do sleep 0.05; done"; }
wait_for() { local i; for i in $(seq 100); do eval "$1" && return 0; sleep 0.1; done; return 1; }
tick() { "$RUN"; }
HDR=()
PAST=2000-01-01T00-00

# 1. different repos run at the same time
fresh
job ${PAST}_a o/a "$(gated a)"; job ${PAST}_b o/b "$(gated b)"
tick
check "two repos run in parallel" 'wait_for "[ -e $T/ran.a ] && [ -e $T/ran.b ]"'
check "both are in running/" '[ -e $T/q/running/${PAST}_a.job ] && [ -e $T/q/running/${PAST}_b.job ]'
touch "$T/gate.a" "$T/gate.b"
check "both finish into done/" 'wait_for "[ -e $T/q/done/${PAST}_a.job ] && [ -e $T/q/done/${PAST}_b.job ]"'
check "pid files are removed" '[ -z "$(ls $T/q/running)" ]'

# 2. one repo runs one at a time, in timestamp order
fresh
job 2000-01-01T00-01_a o/a "$(gated a)"; job 2000-01-01T00-02_b o/a "$(gated b)"
tick
check "first job of the repo starts" 'wait_for "[ -e $T/ran.a ]"'
tick
check "second job of the same repo waits" '[ ! -e $T/ran.b ] && [ -e $T/q/pending/2000-01-01T00-02_b.job ]'
touch "$T/gate.a"; wait_for "[ -e $T/q/done/2000-01-01T00-01_a.job ]"
tick
check "second job starts once the first is done" 'wait_for "[ -e $T/ran.b ]"'
touch "$T/gate.b"

# 3. jobs without a repo share the _default key
fresh
job ${PAST}_a - "$(gated a)"; job ${PAST}_b - "$(gated b)"
tick; wait_for "[ -e $T/ran.a ]"; tick
check "headerless jobs run serially" '[ ! -e $T/ran.b ]'
touch "$T/gate.a" "$T/gate.b"; wait_for "[ -e $T/q/done/${PAST}_a.job ]"

# 4. the global cap
fresh
for r in a b c d; do job ${PAST}_$r o/$r "$(gated $r)"; done
tick; wait_for "[ -e $T/ran.a ] && [ -e $T/ran.b ] && [ -e $T/ran.c ]"; tick
check "default cap is 3" '[ $(ls $T/q/running/*.job | wc -l) -eq 3 ] && [ -e $T/q/pending/${PAST}_d.job ]'
touch "$T"/gate.*; wait_for "[ -e $T/q/done/${PAST}_a.job ]"
AGENT_QUEUE_CAP=1 fresh 2>/dev/null; export AGENT_QUEUE_CAP=1
for r in a b; do job ${PAST}_$r o/$r "$(gated $r)"; done
tick; wait_for "[ -e $T/ran.a ]"; tick
check "AGENT_QUEUE_CAP is honoured" '[ ! -e $T/ran.b ]'
touch "$T"/gate.*; wait_for "[ -e $T/q/done/${PAST}_a.job ]"; unset AGENT_QUEUE_CAP

# 5. success, failure, notification
fresh
job ${PAST}_ok o/x "true"; job ${PAST}_bad o/y "exit 3"
tick
check "success goes to done/" 'wait_for "[ -e $T/q/done/${PAST}_ok.job ]"'
check "failure goes to failed/" 'wait_for "[ -e $T/q/failed/${PAST}_bad.job ]"'
check "failure notifies" 'wait_for "grep -q ${PAST}_bad $T/notes"'
check "success does not notify" '! grep -q ${PAST}_ok $T/notes'

# 6. a job that is not due yet stays
fresh
job 2999-01-01T00-00_later o/z "true"
tick; sleep 0.3
check "future job is not run" '[ -e $T/q/pending/2999-01-01T00-00_later.job ]'

# 7. depends-on
fresh
HDR=("# depends-on: ${PAST}_first.job")
job ${PAST}_second o/x "true"
HDR=()
tick; sleep 0.3
check "job waits for its dependency" '[ -e $T/q/pending/${PAST}_second.job ]'
mkdir -p "$T/q/failed"; : > "$T/q/failed/${PAST}_first.job"
tick
check "job fails when its dependency failed" '[ -e $T/q/failed/${PAST}_second.job ]'
fresh
HDR=("# depends-on: ${PAST}_first.job")
job ${PAST}_second o/x "true"
HDR=()
mkdir -p "$T/q/done"; : > "$T/q/done/${PAST}_first.job"
tick
check "job runs once its dependency is done" 'wait_for "[ -e $T/q/done/${PAST}_second.job ]"'
fresh
HDR=("# depends-on: ${PAST}_first.job")
job ${PAST}_second o/x "true"
HDR=()
mkdir -p "$T/q/cancelled"; : > "$T/q/cancelled/${PAST}_first.job"
tick; sleep 0.3
check "job waits when its dependency is cancelled" '[ -e $T/q/pending/${PAST}_second.job ] && [ ! -e $T/q/failed/${PAST}_second.job ] && [ ! -e $T/q/done/${PAST}_second.job ]'

# 8. a dead pid is failed and frees the key; a live one holds it
fresh
mkdir -p "$T/q/running"
printf '#!/bin/bash\n# repo: o/s\ntrue\n' > "$T/q/running/${PAST}_dead.job"; echo 999999 > "$T/q/running/${PAST}_dead.job.pid"
job ${PAST}_next o/s "true"
tick
check "dead pid is failed" '[ -e $T/q/failed/${PAST}_dead.job ] && grep -q "${PAST}_dead" $T/notes'
check "its key is freed" 'wait_for "[ -e $T/q/done/${PAST}_next.job ]"'
fresh
mkdir -p "$T/q/running"
printf '#!/bin/bash\n# repo: o/s\ntrue\n' > "$T/q/running/${PAST}_live.job"; sleep 30 & LIVE=$!; echo $LIVE > "$T/q/running/${PAST}_live.job.pid"
job ${PAST}_next o/s "true"
tick; sleep 0.3
check "live pid holds its key" '[ -e $T/q/running/${PAST}_live.job ] && [ -e $T/q/pending/${PAST}_next.job ]'
kill $LIVE 2>/dev/null
fresh
mkdir -p "$T/q/running"; echo 1 > "$T/q/running/${PAST}_gone.job.pid"
tick
check "orphan pid file is removed" '[ ! -e $T/q/running/${PAST}_gone.job.pid ]'


# 10. activity log
logq() { jq -r "select(.job == \"$1\") | [.event, (.repo // \"-\"), (.from // \"-\"), (.detail // \"-\")] | join(\"|\")" "$T/q/activity.jsonl" 2>/dev/null; }
fresh; HDR=("# from: codex")
job ${PAST}_ok o/l "true"; job ${PAST}_bad o/m "exit 3"
tick; wait_for "[ -e $T/q/done/${PAST}_ok.job ] && [ -e $T/q/failed/${PAST}_bad.job ]"; HDR=()
check "started is logged with repo and from" 'logq ${PAST}_ok.job | grep -qx "started|o/l|codex|-"'
check "done is logged" 'logq ${PAST}_ok.job | grep -q "^done|o/l|codex|"'
check "failure is logged with its exit status" 'logq ${PAST}_bad.job | grep -q "^failed|o/m|codex|exit 3"'
check "a job without a repo logs no repo" 'fresh; job ${PAST}_nr - true; tick; wait_for "[ -e $T/q/done/${PAST}_nr.job ]"; logq ${PAST}_nr.job | grep -q "^done|-|"'
fresh
mkdir -p "$T/q/running"; printf '#!/bin/bash\n# repo: o/d\ntrue\n' > "$T/q/running/${PAST}_dead.job"; echo 1 > "$T/q/running/${PAST}_dead.job.pid"
tick
check "a dead runner is logged" 'logq ${PAST}_dead.job | grep -q "^failed|o/d|-|runner died"'
fresh
mkdir -p "$T/q/failed"; : > "$T/q/failed/${PAST}_dep.job"
HDR=("# depends-on: ${PAST}_dep.job"); job ${PAST}_child o/c true; HDR=()
tick
check "a failed dependency is logged" 'logq ${PAST}_child.job | grep -q "^failed|o/c|-|dependency"'

# 11. monthly archive request: asked once a month, only when old lines exist, approval is the job file
fresh; mkdir -p "$T/q"
old=$(date -v-60d +%Y-%m-%dT10:00:00)
printf '%s\n' "{\"ts\":\"$old\",\"event\":\"done\",\"job\":\"o\"}" > "$T/q/activity.jsonl"
tick
check "old entries file one request in inbox/" '[ $(ls $T/q/inbox/*archive-activity*.job 2>/dev/null | wc -l) -eq 1 ]'
check "the request notifies with the count" 'grep -q "archive activity.*1 line" $T/notes'
tick
check "asked only once per month" '[ $(ls $T/q/inbox/*archive-activity*.job | wc -l) -eq 1 ]'
check "nothing is archived before approval" 'grep -q "\"job\":\"o\"" $T/q/activity.jsonl && [ ! -d $T/q/archive ]'
check "running the approved job archives" 'bash $T/q/inbox/*archive-activity*.job >/dev/null 2>&1; [ -f $T/q/archive/activity-${old:0:7}.jsonl ]'
fresh; mkdir -p "$T/q"; printf '%s\n' "{\"ts\":\"$(date +%Y-%m-%dT%H:%M:%S)\",\"event\":\"done\",\"job\":\"n\"}" > "$T/q/activity.jsonl"
tick
check "no old entries, no request" '[ -z "$(ls $T/q/inbox 2>/dev/null)" ]'
fresh; echo "$(date +%Y-%m)" > "$T/q/archive-asked"; mkdir -p "$T/q"
printf '%s\n' "{\"ts\":\"$old\",\"event\":\"done\",\"job\":\"o\"}" > "$T/q/activity.jsonl"
tick
check "already asked this month, no request" '[ -z "$(ls $T/q/inbox 2>/dev/null)" ]'

echo "agent-queue-run: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
