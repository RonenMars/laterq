#!/usr/bin/env bash
# Tests bin/agent-queue-deploy: the push hold by the dir's repo, push_anytime, the command run in its dir, the log.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
DEPLOY=${DEPLOY:-$HERE/../bin/agent-queue-deploy}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
GIT=/opt/homebrew/bin/git
export S=$T/S GH=$T/bin/gh AGENT_QUEUE_DIR=$T/q AQ_POLICY=$T/policy.json
mkdir -p "$S" "$T/bin" "$T/q"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; [ -n "${VERBOSE:-}" ] && sed 's/^/    | /' "$T/out"; fi; }
printf '#!/bin/bash\necho "$*" >> "$S/ghargs"\n[ -f "$S/visfail" ] && exit 1\ncat "$S/vis"\n' > "$GH"; chmod +x "$GH"

D=$T/site; mkdir -p "$D"; $GIT -C "$D" init -q; $GIT -C "$D" remote add origin git@github.com:o/site.git
N=$T/noorigin; mkdir -p "$N"; $GIT -C "$N" init -q
echo '{}' > "$AQ_POLICY"
# deploy <vis> <"dow HHMM"> [dir]: runs a command that records its working dir; sets rc and ran
deploy() { echo "$1" > "$S/vis"; rm -f "$T/ran"; DEPLOY_NOW="$2" "$DEPLOY" --name site --dir "${3:-$D}" --from codex -- bash -c 'pwd -P > "$1"' x "$T/ran" > "$T/out" 2>&1; rc=$?; }
ran() { [ -f "$T/ran" ]; }

deploy PRIVATE "2 1000"; check "a private repo deploys inside the hold" '[ $rc = 0 ] && ran'
check "the command runs in the deploy dir" '[ "$(cat $T/ran)" = "$(cd $D && pwd -P)" ]'
check "gh is asked about the dir's repo" 'grep -q "repo view o/site" $S/ghargs'
deploy INTERNAL "2 1000"; check "an internal repo deploys inside the hold" '[ $rc = 0 ] && ran'
deploy PUBLIC "2 1000"; check "a public repo is held Tue 10:00 and nothing runs" '[ $rc = 1 ] && ! ran && grep -q held $T/out'
deploy PUBLIC "5 1000"; check "a public repo deploys on Friday" '[ $rc = 0 ] && ran'
deploy PUBLIC "6 1200"; check "a public repo deploys on Saturday" '[ $rc = 0 ] && ran'
deploy PUBLIC "4 1829"; check "the hold lasts to 18:29" '[ $rc = 1 ] && ! ran'
deploy PUBLIC "4 1830"; check "the hold ends at 18:30" '[ $rc = 0 ] && ran'
deploy PUBLIC "7 0859"; check "the hold starts at 09:00, not before" '[ $rc = 0 ] && ran'
deploy PUBLIC "7 0900"; check "Sunday 09:00 is held" '[ $rc = 1 ] && ! ran'
touch "$S/visfail"; deploy PRIVATE "2 1000"; rm "$S/visfail"
check "an unreadable visibility is held like a public repo" '[ $rc = 1 ] && ! ran'
deploy PRIVATE "2 1000" "$N"; check "a dir with no origin is held" '[ $rc = 1 ] && ! ran'
deploy PRIVATE "5 1000" "$N"; check "a dir with no origin deploys outside the hold" '[ $rc = 0 ] && ran'
echo '{"push_anytime": ["o/site"]}' > "$AQ_POLICY"; deploy PUBLIC "2 1000"
check "a repo in push_anytime has no hours" '[ $rc = 0 ] && ran'
echo '{"push_anytime": ["o/other"]}' > "$AQ_POLICY"; deploy PUBLIC "2 1000"
check "a public repo not in push_anytime is held" '[ $rc = 1 ] && ! ran'
echo '{}' > "$AQ_POLICY"

echo PRIVATE > "$S/vis"; DEPLOY_NOW="2 1000" "$DEPLOY" --name site --dir "$D" --from codex -- bash -c 'exit 7' >"$T/out" 2>&1; rc=$?
check "the command's exit code is the job's" '[ $rc = 7 ]'
check "the log has the held, deployed and failed deploys" 'jq -s -e "(map(select(.event == \"stopped\" and .repo == \"o/site\" and .job == \"deploy-site\")) | length > 0) and (map(select(.event == \"deployed\" and .from == \"codex\")) | length > 0) and (map(select(.event == \"failed\" and (.detail | test(\"7\")))) | length == 1)" $T/q/activity.jsonl >/dev/null'

"$DEPLOY" --name site --dir "$D" --from codex >/dev/null 2>&1; check "no command is a usage error" '[ $? = 2 ]'
"$DEPLOY" --name site --dir . --from codex -- true >/dev/null 2>&1; check "a relative dir is a usage error" '[ $? = 2 ]'
"$DEPLOY" --name "a b" --dir "$D" --from codex -- true >/dev/null 2>&1; check "a name that is not a plain word is a usage error" '[ $? = 2 ]'

echo "agent-queue-deploy: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
