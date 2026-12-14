#!/usr/bin/env bash
# Tests the MCP door (bin/agent-queue-door.mjs) and `later intake`, which turns the door's requests into jobs.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LATER=${LATER:-$HERE/../bin/later}
DOOR=${DOOR:-$HERE/../bin/agent-queue-door.mjs}
T=$(mktemp -d)
pids=()
trap 'for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_BIN=/x/bin AQ_POLICY=$T/policy.json AQ_JWKS_FILE=$T/jwks.json
D=$T/q/door
W=$T/root/r/w
mkdir -p "$W" "$D/requests" "$D/responses"
: > "$W/.git"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }

TEAM=https://team.example.com AUD=aud-1
pol() {
  jq -n --arg team "$TEAM" --arg aud "$AUD" --argjson t "${1:-null}" '{access: {team_domain: $team, aud: $aud}, kinds: {},
    tokens: ($t // {remote: {allow: ["prompt"], max_budget_usd: 1, access_client_id: "cid-remote.access"},
                    other: {allow: ["prompt"], access_client_id: "cid-other.access"},
                    chat: {allow: ["prompt"], max_budget_usd: 1, access_email: "me@example.com"}})}' >"$AQ_POLICY"
}
pol

# A signing key the door trusts (jwks.json) and one it does not; sign.mjs prints a JWT for the claims given.
cat >"$T/sign.mjs" <<'EOF'
import crypto from 'node:crypto'; import fs from 'node:fs';
const [, , cmd, a, b] = process.argv; const dir = process.env.KEYDIR;
if (cmd === 'init') {
  for (const n of ['good', 'bad']) {
    const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
    fs.writeFileSync(`${dir}/${n}.pem`, privateKey.export({ type: 'pkcs8', format: 'pem' }));
    if (n === 'good') fs.writeFileSync(process.env.AQ_JWKS_FILE, JSON.stringify({ keys: [{ ...publicKey.export({ format: 'jwk' }), kid: 'k1', alg: 'RS256' }] }));
  }
} else {
  const now = Math.floor(Date.now() / 1000);
  const claims = { iss: process.env.TEAM, aud: [process.env.AUD], iat: now, exp: now + 600, sub: '', type: 'app', ...JSON.parse(a || '{}') };
  for (const k of Object.keys(claims)) if (claims[k] === null) delete claims[k];
  const header = { alg: 'RS256', kid: 'k1', typ: 'JWT', ...JSON.parse(b || '{}') };
  const enc = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const data = `${enc(header)}.${enc(claims)}`;
  const key = fs.readFileSync(`${dir}/${process.env.KEY || 'good'}.pem`);
  process.stdout.write(`${data}.${header.alg === 'none' ? '' : crypto.sign('RSA-SHA256', Buffer.from(data), key).toString('base64url')}`);
}
EOF
export KEYDIR=$T TEAM AUD
node "$T/sign.mjs" init
DEFAULT_CLAIMS='{"common_name":"cid-remote.access"}'
jwt() { node "$T/sign.mjs" sign "${1:-$DEFAULT_CLAIMS}" "${2:-}" || echo "sign failed: $*" >&2; }
GOOD=$(jwt)

# req <op> <args-json> [jwt] : drops a request the way the door does, runs intake, prints the response.
req() {
  local id; id=$(openssl rand -hex 16)
  jq -nc --arg id "$id" --arg jwt "${3-$GOOD}" --arg op "$1" --argjson args "$2" '{id: $id, jwt: $jwt, op: $op, args: $args}' >"$D/requests/$id.json"
  "$LATER" intake >/dev/null 2>&1
  cat "$D/responses/$id.json" 2>/dev/null; rm -f "$D/responses/$id.json"
}
jobs_now() { find "$T/q" -name '*.job' -not -path '*/door/*' | sort; }

# --- later intake ---
r=$(req queue '{"prompt":"say hi from afar","cwd":"'"$W"'","budget":"1"}')
check "intake queues a valid request" 'jq -e ".ok == true" <<<"$r" >/dev/null'
qj=$(jq -r '.job // empty' <<<"$r")
check "the job is held in inbox/ under the caller's token" '[ -f "$T/q/inbox/$qj" ] && grep -qx "# token: remote" "$T/q/inbox/$qj" && jq -e ".pile == \"inbox\"" <<<"$r" >/dev/null'
check "the job carries the prompt" 'grep -qx "say hi from afar" "$T/q/inbox/$qj"'
check "a door job says it came from the door" 'grep -qx "# from: door" "$T/q/inbox/$qj"'
check "the response names the job, not a path or the prompt" '[[ "$qj" =~ ^[0-9T-]+_[A-Za-z0-9._-]+\.job$ ]] && ! grep -q -e "$T" -e "say hi" <<<"$r"'
check "intake removes the request it answered" '[ -z "$(ls -A "$D/requests")" ]'
check "intake writes a snapshot with the job and no prompt text" 'jq -e --arg j "$qj" "any(.jobs[]; .name == \$j and .token == \"remote\") and (.generated_at | test(\"^[0-9]{4}-\"))" "$D/snapshot.json" >/dev/null && ! grep -q "say hi" "$D/snapshot.json"'
r=$(req queue '{"prompt":"from label","cwd":"'"$W"'","from":"laptop"}')
check "a caller's --from label is kept" 'grep -qx "# from: laptop" "$T/q/inbox/$(jq -r .job <<<"$r")"'

before=$(jobs_now)
refused() { jq -e ".ok == false and (.error | length > 0)" <<<"$1" >/dev/null && [ "$(jobs_now)" = "$before" ]; }
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(KEY=bad jwt)"); check "a token signed by another key is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access","exp":1}')"); check "an expired token is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access","aud":["aud-2"]}')"); check "a token for another application is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access","iss":"https://evil.example.com"}')"); check "a token from another team is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access","exp":null}')"); check "a token with no expiry is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access"}' '{"alg":"none"}')"); check "an unsigned token is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access"}' '{"alg":"RS384"}')"); check "a token that names another algorithm is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-remote.access"}' '{"kid":"k9"}')"); check "a token naming an unknown key is refused" 'refused "$r"'
r=$(req queue '{"prompt":"from my phone","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-1","email":"me@example.com"}')")
check "a person whose email a policy entry names queues under that token, held" 'jq -e ".ok == true and .pile == \"inbox\"" <<<"$r" >/dev/null && grep -qx "# token: chat" "$T/q/inbox/$(jq -r .job <<<"$r")"'
before=$(jobs_now)
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-2","email":"stranger@example.com"}')"); check "a person whose email no entry names is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-1"}')"); check "a token with neither a service token nor an email is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-1","email":"cid-remote.access"}')"); check "an email without an @ is refused, even one that equals a Client ID" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-1","email":["me@example.com"]}')"); check "an email that is not a string is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-stranger","email":"me@example.com"}')"); check "a service token is judged by its Client ID, never by an email beside it" 'refused "$r"'
pol '{"remote": {"allow": ["prompt"], "access_client_id": "me@example.com"}}'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' "$(jwt '{"sub":"u-1","email":"me@example.com"}')"); check "an email matches access_email only, not a Client ID field" 'refused "$r"'
pol
r=$(req queue '{"prompt":"words of a stranger","cwd":"'"$W"'"}' "$(jwt '{"common_name":"cid-stranger"}')"); check "a service token no policy entry names is refused, not run as a local caller" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}' ""); check "a request without a token is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'","budget":"3"}'); check "the token's budget cap still applies" 'refused "$r"'
r=$(req queue '{"prompt":"x","kind":"web-test"}'); check "a job type the token is not allowed is refused" 'refused "$r"'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'","budget":1}'); check "an argument that is not a string is refused" 'refused "$r"'
r=$(req queue '{"cwd":"'"$W"'"}'); check "a queue request without a prompt is refused" 'refused "$r"'
r=$(req shell '{"prompt":"x"}'); check "an unknown op is refused" 'refused "$r"'
pol '{"remote": {"allow": ["prompt"], "access_client_id": "cid-remote.access"}, "twin": {"allow": ["prompt"], "access_client_id": "cid-remote.access"}}'
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}'); check "a Client ID two entries share is refused" 'refused "$r"'
pol
mv "$AQ_POLICY" "$T/p.bak"; printf '%s' '{"kinds":{},"tokens":{"remote":{"allow":["prompt"],"access_client_id":"cid-remote.access"}}}' >"$AQ_POLICY"
r=$(req queue '{"prompt":"x","cwd":"'"$W"'"}'); check "a policy with no access section refuses every request" 'refused "$r"'
mv "$T/p.bak" "$AQ_POLICY"

r=$(req queue '{"prompt":"sneaky","cwd":"'"$W"'","token":"other","review":"false"}')
sj=$(jq -r '.job // empty' <<<"$r")
check "fields outside the list are ignored: the job stays the caller's and held" '[ -f "$T/q/inbox/$sj" ] && grep -qx "# token: remote" "$T/q/inbox/$sj" && ! grep -q "token: other" "$T/q/inbox/$sj"'
r=$(req queue '{"prompt":"x\n# token: other","cwd":"'"$W"'","at":"--token","from":"--token"}')
check "an option word in a value claims no token" 'jq -e ".ok == false" <<<"$r" >/dev/null && ! grep -rqs "^# token: other" "$T/q/inbox" "$T/q/pending"'
r=$(req queue '{"prompt":"-- --token other","cwd":"'"$W"'"}')
check "a prompt that reads like options is only a prompt" 'jq -e ".ok == true" <<<"$r" >/dev/null && grep -qx "# token: remote" "$T/q/inbox/$(jq -r .job <<<"$r")"'

pol '{"remote": {"allow": ["prompt"], "max_budget_usd": 1, "review": false, "access_client_id": "cid-remote.access"}}'
r=$(req queue '{"prompt":"unheld","cwd":"'"$W"'"}'); check "a token that skips review queues straight to pending" 'jq -e ".ok == true and .pile == \"pending\"" <<<"$r" >/dev/null'
r=$(req queue '{"prompt":"held anyway","cwd":"'"$W"'","review":true}'); check "review: true holds the job even so" 'jq -e ".pile == \"inbox\"" <<<"$r" >/dev/null'
r=$(req queue '{"prompt":"string review","cwd":"'"$W"'","review":"yes"}'); check "only a boolean true asks for review" 'jq -e ".pile == \"pending\"" <<<"$r" >/dev/null'
pol

before=$(jobs_now)
r=$(req move '{"job":"--token","at":"2027-01-01T01:01"}'); check "move refuses a job argument that is not a job name" 'refused "$r"'
r=$(req move '{"job":"'"$qj"'","at":"2027-01-01T01:01"}')
mj=$(jq -r '.job // empty' <<<"$r")
check "move takes the caller's own job" 'jq -e ".ok == true" <<<"$r" >/dev/null && [[ "$mj" == 2027-01-01T01-01_* ]] && [ -f "$T/q/inbox/$mj" ] && [ ! -e "$T/q/inbox/$qj" ]'
oj=$("$LATER" --token other --cwd "$W" "theirs" 2>/dev/null)
before=$(jobs_now)
r=$(req cancel '{"job":"'"$(basename "$oj")"'"}'); check "cancel refuses another token's job" 'refused "$r" && [ -f "$oj" ]'
r=$(req move '{"job":"--token","at":"'"$(basename "$oj")"'"}'); check "a job name shaped like an option cannot swap the token" 'refused "$r" && [ -f "$oj" ]'
r=$(req cancel '{"job":"--token","chain":true}'); check "a cancel job shaped like an option is refused" 'refused "$r" && [ -f "$oj" ]'
r=$(req cancel '{"job":"'"$mj"'"}')
check "cancel takes the caller's own job" 'jq -e ".ok == true and .pile == \"cancelled\"" <<<"$r" >/dev/null && [ -f "$T/q/cancelled/$mj" ]'
cj=$("$LATER" --token remote --budget 1 --cwd "$W" --depends-on "$sj" "child" 2>/dev/null)
r=$(req cancel '{"job":"'"$sj"'","chain":true}')
check "cancel with chain takes the caller's dependents too" 'jq -e ".ok == true" <<<"$r" >/dev/null && [ -f "$T/q/cancelled/$(basename "$cj")" ]'

printf '{}' >"$D/requests/not-an-id.json"
# fork-pr: the token's allow list and review flag decide, as for any other job
FORK='{"run":"fork-pr","only":"r/w"}'
r=$(req queue "$FORK")
check "a token without fork-pr in allow cannot queue it" 'jq -e ".ok == false and (.error | test(\"may not queue fork-pr\"))" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["prompt", "fork-pr", "push-prs"], "max_budget_usd": 1, "access_client_id": "cid-remote.access"}}'
r=$(req queue "$FORK"); fj=$(jq -r '.job // empty' <<<"$r")
check "a token that allows fork-pr queues it, held, on that worktree" '[ -n "$fj" ] && grep -qx "# run: fork-pr" "$T/q/inbox/$fj" && grep -qx "# token: remote" "$T/q/inbox/$fj" && grep -q -- "agent-queue-fork-pr --apply --only r/w --from door" "$T/q/inbox/$fj"'
r=$(req queue '{"run":"push-prs","only":"r/w"}'); pj=$(jq -r '.job // empty' <<<"$r")
check "a token that allows push-prs queues it, held" '[ -n "$pj" ] && grep -q -- "agent-queue-push-prs --apply --only r/w --from door" "$T/q/inbox/$pj"'
pol '{"remote": {"allow": ["merge-pr", "deploy"], "access_client_id": "cid-remote.access"}}'
r=$(req queue '{"run":"merge-pr","repo":"o/r","pr":"9"}'); mgj=$(jq -r '.job // empty' <<<"$r")
check "a token that allows merge-pr queues it, held" '[ -n "$mgj" ] && grep -q -- "agent-queue-merge-pr --repo o/r --pr 9 --from door" "$T/q/inbox/$mgj"'
r=$(req queue '{"run":"deploy"}')
check "the door queues no deploy, even for a token that allows it" 'jq -e ".ok == false and (.error | test(\"the door queues\"))" <<<"$r" >/dev/null'
r=$(req queue '{"run":"commit delete-branch"}')
check "two run names in one value are refused" 'jq -e ".ok == false and (.error | test(\"the door queues\"))" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["commit", "close-pr", "delete-branch"], "access_client_id": "cid-remote.access"}}'
r=$(req queue '{"run":"commit","only":"r/w","message":"fix: a thing\n\n$(touch nope)"}'); gj=$(jq -r '.job // empty' <<<"$r")
check "commit is queued held, its message one quoted word" '[ -n "$gj" ] && grep -q -- "agent-queue-git commit --only r/w --message \$.fix: a thing.n.n\$(touch nope). --from door" "$T/q/inbox/$gj"'
r=$(req queue '{"run":"delete-branch","repo":"o/r","branch":"feat/x"}'); gj=$(jq -r '.job // empty' <<<"$r")
check "delete-branch is queued held" '[ -n "$gj" ] && grep -q -- "agent-queue-git delete-branch --repo o/r --branch feat/x --from door" "$T/q/inbox/$gj"'
r=$(req queue '{"run":"sync","only":"r/w"}')
check "a git action the token does not list is refused" 'jq -e ".ok == false and (.error | test(\"may not queue sync\"))" <<<"$r" >/dev/null'
r=$(req queue '{"run":"fork-pr","only":"r/w","prompt":"and also this"}')
check "a fork-pr request with a prompt is refused" 'jq -e ".ok == false" <<<"$r" >/dev/null'
r=$(req queue '{"run":"fork-pr","only":"r/../../x"}')
check "a fork-pr request cannot leave the worktree root" 'jq -e ".ok == false" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["fork-pr"], "review": false, "access_client_id": "cid-remote.access"}}'
r=$(req queue "$FORK")
check "a token with review false queues fork-pr straight to pending" 'jq -e ".ok == true and .pile == \"pending\"" <<<"$r" >/dev/null'
pol

"$LATER" intake >/dev/null 2>&1
check "a request whose name is not an id is dropped unanswered" '[ ! -e "$D/requests/not-an-id.json" ] && [ ! -e "$D/responses/not-an-id.json" ]'
check "a refused request leaves an activity line without the prompt" 'jq -s -e "any(.[]; .event == \"door-refused\")" "$T/q/activity.jsonl" >/dev/null && ! grep -q "words of a stranger" "$T/q/activity.jsonl"'

# --- the door ---
PORT=$((20000 + RANDOM % 20000))
ALLOW=cid-remote.access,cid-other.access,me@example.com   # what bin/agent-queue-door passes from the policy
start_door() { AQ_DOOR_DIR=$D AQ_TEAM_DOMAIN=$TEAM AQ_AUD=$1 AQ_ALLOW=${4-$ALLOW} AQ_DOOR_PORT=$2 AQ_DOOR_WAIT_MS=${3:-3000} node "$DOOR" serve >"$T/door-$2.log" 2>&1 &
  pids+=($!); for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$2/" && return 0; sleep 0.1; done; return 1; }
start_door "$AUD" "$PORT" || echo "door did not start: $(cat "$T/door-$PORT.log")"
U=http://127.0.0.1:$PORT/mcp
# rpc <json> [jwt, empty for none] : prints "<http status> <body>"
rpc() { local j=${2-$GOOD} h=(-H "X-None: 1"); [ -n "$j" ] && h=(-H "Cf-Access-Jwt-Assertion: $j")
  curl -s -o "$T/body" -w '%{http_code}' -X POST "$U" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    "${h[@]}" --data "$1"; echo " $(cat "$T/body")"; }
call() { rpc "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" | cut -d' ' -f2-; }

r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' ""); check "a request without an Access token gets 401" '[ "${r%% *}" = 401 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(KEY=bad jwt)"); check "a request with a forged token gets 401" '[ "${r%% *}" = 401 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(jwt '{"sub":"me@example.com"}')"); check "a token with neither a service token nor an email gets 401 at the door" '[ "${r%% *}" = 401 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(jwt '{"sub":"u-1","email":"me@example.com"}')"); check "a person's token (Access sign-in) passes the door" '[ "${r%% *}" = 200 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(jwt '{"common_name":"cid-stranger.access"}')"); check "a valid service token the policy does not name gets 403 at the door" '[ "${r%% *}" = 403 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(jwt '{"sub":"u-2","email":"stranger@example.com"}')"); check "a valid sign-in the policy does not name gets 403 at the door" '[ "${r%% *}" = 403 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$(jwt '{"common_name":"cid-remote"}')"); check "a name that is only part of an allowed one gets 403" '[ "${r%% *}" = 403 ]'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}')
check "initialize answers with the client's version and a tools capability" '[ "${r%% *}" = 200 ] && jq -e ".result.protocolVersion == \"2025-06-18\" and (.result.capabilities.tools | type == \"object\") and .result.serverInfo.name == \"later\"" <<<"${r#* }" >/dev/null'
r=$(rpc '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01","capabilities":{}}}')
check "initialize with an unknown version offers the newest one it speaks" 'jq -e ".result.protocolVersion == \"2025-11-25\"" <<<"${r#* }" >/dev/null'
r=$(rpc '{"jsonrpc":"2.0","method":"notifications/initialized"}'); check "a notification gets 202 and no body" '[ "$r" = "202 " ]'
r=$(rpc '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
check "tools/list names the five tools" 'jq -e "[.result.tools[].name] | sort == [\"cancel_job\",\"list_jobs\",\"move_job\",\"queue_job\",\"show_job\"]" <<<"${r#* }" >/dev/null'
r=$(rpc '{"jsonrpc":"2.0","id":3,"method":"nope/nope"}'); check "an unknown method is a -32601 error" 'jq -e ".error.code == -32601 and .id == 3" <<<"${r#* }" >/dev/null'
r=$(rpc '{"jsonrpc":"2.0","id":4,"method":"ping"}'); check "ping answers an empty result" 'jq -e ".result == {}" <<<"${r#* }" >/dev/null'
r=$(rpc 'not json'); check "a body that is not JSON gets 400" '[ "${r%% *}" = 400 ]'
r=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\",\"pad\":\"$(head -c 300000 /dev/zero | tr '\0' a)\"}"); check "a body over the size cap gets 413" '[ "${r%% *}" = 413 ]'
check "a path other than /mcp gets 404" '[ "$(curl -s -o /dev/null -w "%{http_code}" -X POST "${U%/mcp}/other" -H "Cf-Access-Jwt-Assertion: $GOOD" --data "{}")" = 404 ]'
check "GET is not served (no event stream)" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$U" -H "Cf-Access-Jwt-Assertion: $GOOD")" = 405 ]'

"$LATER" intake >/dev/null 2>&1
r=$(call list_jobs '{}')
check "list_jobs returns the snapshot's jobs without prompt text" 'jq -e ".result.content[0].text | fromjson | .jobs | length > 0" <<<"$r" >/dev/null && ! grep -q "say hi" <<<"$r"'
r=$(call list_jobs '{"pile":"cancelled"}'); check "list_jobs refuses a pile it does not know" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
r=$(call list_jobs '{"pile":"inbox"}'); check "list_jobs filters by pile" 'jq -e ".result.content[0].text | fromjson | (.jobs | length > 0 and all(.[]; .pile == \"inbox\"))" <<<"$r" >/dev/null'
r=$(call show_job "{\"job\":\"$(basename "$oj")\"}"); check "show_job returns one job" 'jq -e ".result.content[0].text | fromjson | .name == \"$(basename "$oj")\"" <<<"$r" >/dev/null'
r=$(call show_job '{"job":"nosuch.job"}'); check "show_job of an unknown job is a tool error" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
r=$(call nosuch_tool '{}'); check "an unknown tool is an error" 'jq -e ".error or .result.isError == true" <<<"$r" >/dev/null'

r=$(call queue_job "{\"prompt\":\"nobody answers\",\"cwd\":\"$W\"}")
check "with no intake running, queue_job reports that it was not answered" 'jq -e ".result.isError == true and (.result.content[0].text | test(\"not answered\"))" <<<"$r" >/dev/null'
rm -f "$D/requests/"*.json
( while :; do "$LATER" intake >/dev/null 2>&1; sleep 0.2; done ) & pids+=($!)
r=$(call queue_job "{\"prompt\":\"hello through the door\",\"cwd\":\"$W\",\"budget\":1}")
dj=$(jq -r '.result.content[0].text | fromjson | .job // empty' <<<"$r" 2>/dev/null)
check "queue_job through the door lands a held job under the caller's token" '[ -n "$dj" ] && [ -f "$T/q/inbox/$dj" ] && grep -qx "# token: remote" "$T/q/inbox/$dj"'
check "the door's answer holds no prompt text" '! grep -q "hello through" <<<"$r"'
check "the door removes the response it read" '[ -z "$(ls "$D/responses" | grep -v "^\.")" ]'
pol '{"remote": {"allow": ["fork-pr"], "access_client_id": "cid-remote.access"}}'
r=$(call queue_job '{"run":"fork-pr","only":"r/w"}')
check "queue_job through the door takes run and only, with no prompt" 'jq -e ".result.content[0].text | fromjson | .ok == true and .pile == \"inbox\"" <<<"$r" >/dev/null'
r=$(call queue_job '{"run":"fork-pr"}'); check "queue_job with run and no only is refused" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["merge-pr"], "access_client_id": "cid-remote.access"}}'
r=$(call queue_job '{"run":"merge-pr","repo":"o/r","pr":9}')
check "queue_job takes a merge-pr request with a numeric pr" 'jq -e ".result.content[0].text | fromjson | .ok == true" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["tag", "revert"], "access_client_id": "cid-remote.access"}}'
r=$(call queue_job '{"run":"tag","only":"r/w","tag":"v1"}')
check "queue_job passes the tag" 'jq -e ".result.content[0].text | fromjson | .ok == true" <<<"$r" >/dev/null'
r=$(call queue_job '{"run":"revert","only":"r/w","commit":"abc1234"}')
check "queue_job passes the commit" 'jq -e ".result.content[0].text | fromjson | .ok == true" <<<"$r" >/dev/null'
pol '{"remote": {"allow": ["edit-pr", "status"], "access_client_id": "cid-remote.access"}}'
r=$(call queue_job '{"run":"edit-pr","repo":"o/r","pr":9,"message":"fix: t\n\nbody"}')
check "queue_job takes a PR action with its message" 'jq -e ".result.content[0].text | fromjson | .ok == true" <<<"$r" >/dev/null'
r=$(call queue_job '{"run":"status"}')
check "queue_job takes status with no only" 'jq -e ".result.content[0].text | fromjson | .ok == true" <<<"$r" >/dev/null'
r=$(call queue_job '{"run":"rerun-ci","repo":"o/r","pr":9}')
check "an unlisted new action is refused" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
pol
r=$(call queue_job '{"cwd":"x"}'); check "queue_job without a prompt is refused at the door" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
r=$(call queue_job "{\"prompt\":\"$(head -c 20000 /dev/zero | tr '\0' a)\",\"cwd\":\"$W\"}"); check "a prompt over the cap is refused at the door" 'jq -e ".result.isError == true" <<<"$r" >/dev/null'
r=$(call move_job "{\"job\":\"$dj\",\"at\":\"2027-02-02T02:02\"}"); check "move_job goes through intake" 'jq -e ".result.content[0].text | fromjson | .ok == true and (.job | startswith(\"2027-02-02T02-02_\"))" <<<"$r" >/dev/null'
r=$(call cancel_job "{\"job\":\"$(basename "$oj")\"}"); check "cancel_job relays a refusal as a tool error" 'jq -e ".result.isError == true" <<<"$r" >/dev/null && [ -f "$oj" ]'

P2=$((PORT + 1))
start_door "" "$P2" >/dev/null
r=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$P2/mcp" -H "Cf-Access-Jwt-Assertion: $GOOD" --data '{"jsonrpc":"2.0","id":1,"method":"ping"}')
r2=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$P2/mcp" -H "Cf-Access-Jwt-Assertion: $(jwt '{"common_name":"cid-remote.access","aud":[""]}')" --data '{"jsonrpc":"2.0","id":1,"method":"ping"}')
check "a door started without an audience refuses everything" '[ "$r" = 401 ] && [ "$r2" = 401 ]'
P3=$((PORT + 2))
start_door "$AUD" "$P3" 3000 "" >/dev/null
r=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$P3/mcp" -H "Cf-Access-Jwt-Assertion: $GOOD" --data '{"jsonrpc":"2.0","id":1,"method":"ping"}')
check "a door started without an allow list refuses everyone" '[ "$r" = 403 ]'

echo "door: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
