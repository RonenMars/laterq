#!/usr/bin/env bash
# Tests bin/agent-queue-chrome-gate: the hook that keeps a Chrome-kind job in its own browser and on its hosts.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
GATE=${GATE:-$HERE/../bin/agent-queue-chrome-gate}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
DEV=dev-1
P=mcp__claude-in-chrome__
# gate <event> <tool> <tool_input json> -> runs the gate with the job's arguments, returns its exit code
gate() { jq -nc --arg e "$1" --arg t "$2" --argjson i "$3" '{hook_event_name: $e, tool_name: $t, tool_input: $i}' | "$GATE" "$S" "$DEV" localhost 127.0.0.1 2>"$T/err"; }
pre() { gate PreToolUse "$P$1" "${2:-{\}}"; }
nav() { pre navigate "$(jq -nc --arg u "$1" '{url: $u}')"; }
allowed() { "$@"; [ $? = 0 ]; }
refused() { "$@"; [ $? = 2 ]; }
fresh() { S=$(mktemp -d "$T/s.XXXXXX"); }
select_ok() { gate PostToolUse "${P}select_browser" "{\"deviceId\":\"$DEV\"}"; }

fresh
check "listing browsers needs no selection" 'allowed pre list_connected_browsers'
check "a page tool before selection is refused" 'refused pre navigate "{\"url\":\"http://localhost:3000\"}"'
check "the refusal names the browser to select" 'grep -q "select_browser" $T/err && grep -q "$DEV" $T/err'
check "reading tabs before selection is refused" 'refused pre tabs_context_mcp'
check "selecting another browser is refused" 'refused pre select_browser "{\"deviceId\":\"other\"}"'
check "selecting with no id is refused" 'refused pre select_browser'
check "selecting the job browser is allowed" 'allowed pre select_browser "{\"deviceId\":\"$DEV\"}"'
check "asking to select does not count as selected" 'refused pre tabs_context_mcp'
gate PostToolUseFailure "${P}select_browser" "{\"deviceId\":\"$DEV\"}"
check "a failed selection does not count" 'refused pre tabs_context_mcp'
gate PostToolUse "${P}select_browser" '{"deviceId":"other"}'
check "another browser's selection does not count" 'refused pre tabs_context_mcp'
gate PostToolUse "${P}navigate" "{\"deviceId\":\"$DEV\"}"
check "another tool's result does not count" 'refused pre tabs_context_mcp'
check "a successful selection is accepted" 'allowed select_ok'
check "page tools work after selection" 'allowed pre tabs_context_mcp && allowed pre computer "{\"action\":\"left_click\"}"'
check "switch_browser stays refused after selection" 'refused pre switch_browser'
check "browser_batch stays refused after selection" 'refused pre browser_batch'
check "another browser stays refused after selection" 'refused pre select_browser "{\"deviceId\":\"other\"}"'
check "a tool outside Chrome is refused" 'refused gate PreToolUse Bash "{\"command\":\"ls\"}"'
check "an unknown hook event is refused" 'refused gate Stop "${P}navigate" "{}"'

check "localhost with a port opens" 'allowed nav http://localhost:3000/items?x=1#top'
check "localhost without a port opens" 'allowed nav https://localhost'
check "127.0.0.1 opens" 'allowed nav http://127.0.0.1:8080/'
check "back and forward are allowed" 'allowed nav back && allowed nav forward'
check "another host is refused" 'refused nav https://example.com/'
check "the refusal names the allowed hosts" 'grep -q "localhost" $T/err'
check "a URL without a scheme is refused" 'refused nav localhost:3000'
check "a host that only starts like localhost is refused" 'refused nav http://localhost.example.com/'
check "userinfo before another host is refused" 'refused nav http://localhost@example.com/'
check "userinfo with a port-like password is refused" 'refused nav http://localhost:80@example.com/'
check "a non-numeric port is refused" 'refused nav http://localhost:80a/'
check "a backslash trick is refused" 'refused nav "http://localhost\\@example.com/"'
check "another scheme is refused" 'refused nav file:///etc/hosts && refused nav javascript:alert\(1\) && refused nav ftp://localhost/'
check "an upper-case scheme is refused" 'refused nav HTTP://localhost/'
check "navigate with no url is refused" 'refused pre navigate'
check "a non-string url is refused" 'refused pre navigate "{\"url\":[\"http://localhost\"]}"'

fresh
select_ok
S2=$S; fresh
check "one job's selection does not open another job's gate" 'refused pre tabs_context_mcp'
S=$S2
jq -nc --arg t "${P}list_connected_browsers" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: {}}' > "$T/in.json"
check "input that is not JSON is refused" 'refused eval "echo nope | \"$GATE\" \"$S\" \"$DEV\" localhost 2>/dev/null"'
check "empty input is refused" 'refused eval "\"$GATE\" \"$S\" \"$DEV\" localhost </dev/null 2>/dev/null"'
check "a missing state directory is refused" 'refused eval "\"$GATE\" \"$T/none\" \"$DEV\" localhost <\"$T/in.json\" 2>/dev/null"'
check "no hosts is refused" 'refused eval "jq -nc \"{hook_event_name:\\\"PreToolUse\\\",tool_name:\\\"${P}list_connected_browsers\\\",tool_input:{}}\" | \"$GATE\" \"$S\" \"$DEV\" 2>/dev/null"'
mkdir -p "$T/nojq"; printf '#!/bin/bash\nexit 1\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"
check "a failing jq refuses instead of allowing" 'refused eval "PATH=\"$T/nojq:$PATH\" \"$GATE\" \"$S\" \"$DEV\" localhost <\"$T/in.json\" 2>/dev/null"'
ro=$(mktemp -d "$T/ro.XXXXXX"); chmod 555 "$ro"; S=$ro
check "a selection that cannot be recorded is refused" 'refused select_ok'
chmod 755 "$ro"

echo "chrome-gate: $PASS passed, $FAIL failed"
[ $FAIL = 0 ]
