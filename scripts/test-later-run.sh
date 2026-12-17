#!/usr/bin/env bash
# Tests `later --run`: registry, argument validation, job file, prompt tasks and their guard-rail, and --kind jobs.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LATER=${LATER:-$HERE/../bin/later}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AGENT_QUEUE_DIR=$T/q AQ_ROOT=$T/root AQ_BIN=/x/bin
mkdir -p "$T/root/r/w"
: > "$T/root/r/w/.git"
PASS=0 FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1"; fi; }
fails() { "$LATER" "$@" >/dev/null 2>&1; [ $? = 2 ]; }

job=$("$LATER" --run merge-pr --repo o/r --pr 7 --from codex --at 21:15); rc=$?
check "valid --run succeeds" '[ $rc = 0 ] && [ -f "$job" ]'
check "job lands in pending/" '[ "$(dirname $job)" = $T/q/pending ]'
check "job name is a runner stamp" '[[ "$(basename $job)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T21-15_.*\.job$ ]]'
check "job carries the repo concurrency key" 'grep -qx "# repo: o/r" $job'
check "job records who queued it" 'grep -qx "# from: codex" $job'
check "job body runs the merge script with literal arguments" 'grep -qx "exec /x/bin/agent-queue-merge-pr --repo o/r --pr 7 --from codex" $job'
check "job is a valid shell script" 'bash -n $job'
job2=$("$LATER" --run merge-pr --repo o/r --pr 8 --depends-on "$(basename $job)")
check "--depends-on is written" 'grep -qx "# depends-on: $(basename $job)" $job2'
check "no depends-on header by default" '! grep -q depends-on $job'

check "unknown --run name is refused" 'fails --run rm --repo o/r --pr 7'
check "bad repo is refused" 'fails --run merge-pr --repo "o/r;x" --pr 7'
check "repo without owner is refused" 'fails --run merge-pr --repo r --pr 7'
check "non-numeric pr is refused" 'fails --run merge-pr --repo o/r --pr 7a'
check "missing pr is refused" 'fails --run merge-pr --repo o/r'
check "missing repo is refused" 'fails --run merge-pr --pr 7'
check "pr and branch together are refused" 'fails --run merge-pr --repo o/r --pr 7 --branch feat'
jobb=$("$LATER" --run merge-pr --repo o/r --branch feat --from codex --at 21:15); rc=$?
check "--branch queues merge-pr" '[ $rc = 0 ] && [ -f "$jobb" ]'
check "job body uses --branch not --pr" 'grep -qx "exec /x/bin/agent-queue-merge-pr --repo o/r --branch feat --from codex" $jobb'
check "--help exits 0" '"$LATER" --help >/dev/null'
check "--help names both --run scripts" '"$LATER" --help | grep -q merge-pr && "$LATER" --help | grep -q push-prs'
check "push-prs without a filter is refused" 'fails --run push-prs'
check "push-prs with --repo is refused" 'fails --run push-prs --repo o/r --only r/w'
jobp=$("$LATER" --run push-prs --only r/w --from codex --at 21:15); rc=$?
check "push-prs --only queues" '[ $rc = 0 ] && [ -f "$jobp" ]'
check "push-prs job is scoped and applies" 'grep -qx "exec /x/bin/agent-queue-push-prs --apply --only r/w --from codex" $jobp'
check "push-prs job has no repo key without an origin" '! grep -q "^# repo:" $jobp'
jobw=$("$LATER" --run push-prs --worktree "$T/root/r/w" --from cursor); rc=$?
check "push-prs --worktree queues" '[ $rc = 0 ] && grep -q -- "--worktree" $jobw && grep -q -- "--apply" $jobw'
check "fork-pr without a worktree is refused" 'fails --run fork-pr'
check "fork-pr with two worktrees is refused" 'fails --run fork-pr --only r/w --worktree "$T/root/r/w"'
check "fork-pr with --repo is refused" 'fails --run fork-pr --repo o/r --only r/w'
jobf=$("$LATER" --run fork-pr --only r/w --from codex --at 21:15); rc=$?
check "fork-pr queues" '[ $rc = 0 ] && [ -f "$jobf" ]'
check "fork-pr job is scoped and applies" 'grep -qx "exec /x/bin/agent-queue-fork-pr --apply --only r/w --from codex" $jobf && grep -qx "# run: fork-pr" $jobf'
rm -f "$jobf"
check "a prompt with --run is refused" 'fails --run merge-pr --repo o/r --pr 7 "do it"'
check "--cwd with --run is refused" 'fails --run merge-pr --repo o/r --pr 7 --cwd $T/root/r/w'
jr=$("$LATER" --run merge-pr --repo o/r --pr 7 --review 2>"$T/err"); rc=$?
check "--review holds a --run job in inbox/" '[ $rc = 0 ] && [ "$(dirname $jr)" = $T/q/inbox ] && grep -qx "# run: merge-pr" $jr'
check "--review on a --run job prints the approval hint" 'grep -q "/inbox" $T/err'
check "a --run job without --review prints no hint" '"$LATER" --run merge-pr --repo o/r --pr 6 2>&1 >/dev/null | grep -c . | grep -qx 0'
check "list shows the held script job with its kind" '"$LATER" list | jq -s -e "map(select(.name == \"$(basename $jr)\" and .pile == \"inbox\" and .kind == \"merge-pr\")) | length == 1" >/dev/null'
check "--help offers --review on --run" '"$LATER" --help | grep -- "--run merge-pr" | grep -q -- "--review"'
check "--repo without --run is refused" 'fails --repo o/r --cwd $T/root/r/w "hello"'
check "bad --from is refused" 'fails --run merge-pr --repo o/r --pr 7 --from "a b"'
check "bad --depends-on is refused" 'fails --run merge-pr --repo o/r --pr 7 --depends-on "../x"'
check "bad --at is refused" 'fails --run merge-pr --repo o/r --pr 7 --at 25:99'

pj=$("$LATER" --cwd "$T/root/r/w" --from codex "say hi"); rc=$?
check "prompt tasks still queue" '[ $rc = 0 ] && grep -q "/claude\" -p" $pj && ! grep -q "# repo:" $pj'
check "prompt tasks still need --cwd" 'fails "say hi"'

AL=$T/q/activity.jsonl
check "--run logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .repo == \"o/r\" and .pr == \"7\" and .from == \"codex\" and .detail == \"merge-pr\")) | length == 1" $AL >/dev/null'
check "--branch logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"merge-pr branch feat\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "push-prs logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and .detail == \"push-prs\" and .from == \"codex\")) | length == 1" $AL >/dev/null'
check "prompt tasks log a queued event without the prompt" 'jq -s -e "map(select(.event == \"queued\" and (.detail | test(\"prompt task\")))) | length >= 1" $AL >/dev/null && ! grep -q "say hi" $AL'
check "a refused --run logs nothing" 'n=$(wc -l < $AL); fails --run rm --repo o/r --pr 7; [ "$(wc -l < $AL)" = "$n" ]'

# list / cancel (operator surface)
ja=$(basename "$job")
jb=$(basename "$job2")
check "cancel mode 1 moves pending to cancelled/" '"$LATER" cancel "$ja"; [ -f "$T/q/cancelled/$ja" ] && [ ! -f "$T/q/pending/$ja" ] && [ ! -f "$T/q/failed/$ja" ]'
check "cancel logs cancelled not notify" 'jq -s -e "map(select(.event == \"cancelled\" and .job == \"$ja\")) | length == 1" $AL >/dev/null'
check "waiter stays pending after mode-1 cancel" '[ -f "$T/q/pending/$jb" ]'
check "cancel of missing job is refused" 'fails cancel nosuch.job'
mkdir -p "$T/q/running"
: > "$T/q/running/running-now.job"
check "cancel of running is refused" 'fails cancel running-now.job && [ -f "$T/q/running/running-now.job" ] && [ ! -f "$T/q/cancelled/running-now.job" ]'
nlog=$(grep -c '"event":"cancelled"' "$AL" || true)
fails cancel running-now.job
check "refused cancel does not log cancelled" '[ "$(grep -c "\"event\":\"cancelled\"" "$AL" || true)" = "$nlog" ]'
check "cancel of already-cancelled is refused" 'fails cancel "$ja"'

check "list is JSON lines" '"$LATER" list | jq -e . >/dev/null'
check "list flags waiter on cancelled" '"$LATER" list | jq -s -e "map(select(.name == \"$jb\" and .waiting_on_cancelled == true and .pile == \"pending\")) | length == 1" >/dev/null'
check "list includes running read-only" '"$LATER" list | jq -s -e "map(select(.name == \"running-now.job\" and .pile == \"running\")) | length == 1" >/dev/null'
check "list does not move running" '[ -f "$T/q/running/running-now.job" ]'

jc=$("$LATER" --run merge-pr --repo o/r --pr 9 --depends-on "$jb" --from codex --at 21:15)
check "list does not flag a waiter on a live job" '"$LATER" list | jq -s -e "map(select(.name == \"$(basename "$jc")\")) | length == 1 and .[0].waiting_on_cancelled == false and .[0].waiting_on_dependency == true" >/dev/null'
jcn=$(basename "$jc")
check "cancel --chain moves named and still-queued descendants" '"$LATER" cancel "$jb" --chain; [ -f "$T/q/cancelled/$jb" ] && [ -f "$T/q/cancelled/$jcn" ]'
check "cancel --chain skips running" '"$LATER" cancel running-now.job --chain; [ -f "$T/q/running/running-now.job" ] && [ ! -f "$T/q/cancelled/running-now.job" ]'
check "--help names list and cancel" '"$LATER" --help | grep -q list && "$LATER" --help | grep -q cancel'

# move / fuller list, in a queue of their own
export AGENT_QUEUE_DIR=$T/m
ML=$T/m/activity.jsonl
ma=$("$LATER" --run merge-pr --repo o/r --pr 1 --at 2027-01-01T09:00)
man=$(basename "$ma")
mb=$("$LATER" --run merge-pr --repo o/r --pr 2 --depends-on "$man" --at 2027-01-01T10:00); mbn=$(basename "$mb")
mi=$("$LATER" --run merge-pr --repo o/r --pr 3 --depends-on "$man" --review 2>/dev/null); min=$(basename "$mi")
mo=$("$LATER" --run merge-pr --repo o/r --pr 4 --depends-on other.job); mon=$(basename "$mo")
mp=$("$LATER" --cwd "$T/root/r/w" --depends-on "$man" "fix it
# depends-on: $man"); mpn=$(basename "$mp")
mq=$("$LATER" --cwd "$T/root/r/w" --depends-on other.job "fix it
# depends-on: $man"); cp "$mq" "$T/mq-before"
mkdir -p "$T/m/done" "$T/m/running"
printf '#!/bin/bash\n# depends-on: %s\n' "$man" > "$T/m/done/2026-01-01T00-00_old-1.job"
cp "$ma" "$T/before"
out=$("$LATER" move "$man" --at 2027-02-03T04:05); rc=$?
new=2027-02-03T04-05_${man#*_}
check "move renames a pending job to the new stamp" '[ $rc = 0 ] && [ "$out" = "$T/m/pending/$new" ] && [ -f "$T/m/pending/$new" ] && [ ! -e "$T/m/pending/$man" ]'
check "move keeps the job file as it was" 'cmp -s "$T/before" "$T/m/pending/$new"'
check "move points a pending dependent at the new name" 'grep -qx "# depends-on: $new" "$mb" && ! grep -q "$man" "$mb"'
check "move points an inbox dependent at the new name" 'grep -qx "# depends-on: $new" "$mi"'
check "move leaves a dependent prompt's text alone" '[ "$(grep -cx "# depends-on: $man" "$mp")" = 1 ] && [ "$(grep -cx "# depends-on: $new" "$mp")" = 1 ] && [ "$(sed -n "2,7p" "$mp" | grep -c "^# depends-on: $new\$")" = 1 ]'
check "dependents keep their own names and piles" '[ -f "$T/m/pending/$mbn" ] && [ -f "$T/m/inbox/$min" ] && [ -f "$T/m/pending/$mpn" ]'
check "a job that depends on another is left alone" 'grep -qx "# depends-on: other.job" "$mo" && cmp -s "$mq" "$T/mq-before"'
check "a finished dependent is left alone" 'grep -qx "# depends-on: $man" "$T/m/done/2026-01-01T00-00_old-1.job"'
check "move leaves no temp files" '[ -z "$(ls -A "$T/m/pending" "$T/m/inbox" | grep "^\.")" ]'
check "move logs a moved event naming both names" 'jq -s -e "map(select(.event == \"moved\" and .job == \"$new\" and (.detail | contains(\"$man\")))) | length == 1" "$ML" >/dev/null'
out=$("$LATER" move "$min" --at 2027-03-01T08:00); rc=$?
check "move keeps an inbox job in inbox" '[ $rc = 0 ] && [ -f "$T/m/inbox/2027-03-01T08-00_${min#*_}" ] && [ ! -e "$T/m/inbox/$min" ]'
min=2027-03-01T08-00_${min#*_}
out=$("$LATER" move "$mbn" --at 06:30); rc=$?
if [[ "$(date +%H-%M)" > 06-30 ]]; then day=$(date -v+1d +%Y-%m-%d); else day=$(date +%Y-%m-%d); fi
check "move takes HH:MM" '[ $rc = 0 ] && [[ "$(basename "$out")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T06-30_ ]]'
check "an HH:MM already passed today means tomorrow" '[[ "$(basename "$out")" == ${day}T06-30_* ]]'
mbn=$(basename "$out")
out=$("$LATER" move "$new" --at 2027-02-03T04:05); rc=$?
check "a move to the same time changes nothing" '[ $rc = 0 ] && [ "$out" = "$T/m/pending/$new" ] && [ -f "$T/m/pending/$new" ]'
: > "$T/m/running/2027-01-01T00-00_busy-1.job"
nlog=$(wc -l < "$ML")
check "move of a running job is refused" 'fails move 2027-01-01T00-00_busy-1.job --at 2027-05-05T05:05 && [ -f "$T/m/running/2027-01-01T00-00_busy-1.job" ] && [ ! -e "$T/m/pending/2027-05-05T05-05_busy-1.job" ]'
check "move of a missing job is refused" 'fails move 2027-01-01T00-00_nosuch-1.job --at 2027-05-05T05:05'
check "move of a missing job to its own time is refused" 'fails move 2027-01-01T00-00_nosuch-1.job --at 2027-01-01T00:00'
check "move refuses an unknown option" 'fails move "$new" --bogus --at 2027-02-03T04:05'
check "move needs --at" 'fails move "$new"'
check "move refuses a bad --at" 'fails move "$new" --at 25:99 && [ -f "$T/m/pending/$new" ]'
check "move refuses a path as the job" 'fails move "../pending/$new" --at 2027-05-05T05:05 && fails move "x/$new" --at 2027-05-05T05:05'
check "move refuses a name with no stamp" 'fails move nostamp.job --at 2027-05-05T05:05'
check "move refuses two job names" 'fails move "$new" "$mon" --at 2027-05-05T05:05'
: > "$T/m/done/2027-05-05T05-05_${new#*_}"
check "move refuses a name that already exists in another pile" 'fails move "$new" --at 2027-05-05T05:05 && [ -f "$T/m/pending/$new" ] && grep -qx "# depends-on: $new" "$T/m/pending/$mbn"'
check "a refused move logs nothing" '[ "$(wc -l < "$ML")" = "$nlog" ]'
rm "$T/m/done/2027-05-05T05-05_${new#*_}"
check "--help names move" '"$LATER" --help | grep -q "later move <job> --at"'

lj() { "$LATER" list | jq -c --arg n "$1" 'select(.name == $n)'; }   # one job's list line
check "list shows from, budget and cwd of a prompt job" 'lj "$mpn" | jq -e --arg w "$(cd $T/root/r/w && pwd -P)" ".from == \"unknown\" and .budget_usd == 2 and .cwd == \$w" >/dev/null'
check "list leaves out budget and cwd a job does not have" 'lj "$new" | jq -e "has(\"budget_usd\") or has(\"cwd\") | not" >/dev/null'
check "list waits on a dependency that has not finished" 'lj "$mbn" | jq -e ".waiting_on_dependency == true and .depends_on == \"$new\"" >/dev/null'
check "list does not wait on a job without a dependency" 'lj "$new" | jq -e ".waiting_on_dependency == false" >/dev/null'
printf '#!/bin/bash\n# from: codex\n# depends-on: 2026-01-01T00-00_old-1.job\n' > "$T/m/pending/2027-06-01T00-00_after-old-1.job"
check "list does not wait on a finished dependency" 'lj 2027-06-01T00-00_after-old-1.job | jq -e ".waiting_on_dependency == false and .from == \"codex\"" >/dev/null'
mkdir -p "$T/m/failed" "$T/m/cancelled"
printf '#!/bin/bash\n# from: cursor\n# run: merge-pr\n' > "$T/m/failed/2026-01-02T00-00_broke-1.job"
: > "$T/m/cancelled/2026-01-03T00-00_gone-1.job"
touch -t 202001010000 "$T/m/done/2026-01-01T00-00_old-1.job"   # an old mtime: only the ctime says when it landed
check "list shows a job that finished in the last day, with when" 'lj 2026-01-01T00-00_old-1.job | jq -e ".pile == \"done\" and (.finished | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}$\"))" >/dev/null'
check "the finish time is when it landed there" '[ "$(lj 2026-01-01T00-00_old-1.job | jq -r .finished)" = "$(date -r "$(stat -f %c "$T/m/done/2026-01-01T00-00_old-1.job")" +%Y-%m-%dT%H:%M)" ]'
check "list shows a recent failed job" 'lj 2026-01-02T00-00_broke-1.job | jq -e ".pile == \"failed\" and .kind == \"merge-pr\" and .from == \"cursor\"" >/dev/null'
check "a queued job has no finish time" 'lj "$new" | jq -e "has(\"finished\") | not" >/dev/null'
check "list leaves out cancelled jobs" '[ -z "$(lj 2026-01-03T00-00_gone-1.job)" ]'
check "list leaves out jobs that finished over a day ago" '[ -z "$(AQ_NOW=$(( $(date +%s) + 90000 )) "$LATER" list | jq -c "select(.pile == \"done\" or .pile == \"failed\")")" ] && [ -n "$(AQ_NOW=$(( $(date +%s) + 80000 )) "$LATER" list | jq -c "select(.pile == \"done\")")" ]'
check "list still shows queued jobs whatever their age" '[ -n "$(AQ_NOW=$(( $(date +%s) + 90000 )) "$LATER" list | jq -c "select(.name == \"$new\")")" ]'
check "--pile pending prints only pending" '"$LATER" list --pile pending | jq -s -e "length > 0 and all(.pile == \"pending\")" >/dev/null'
check "--pile inbox prints only inbox" '"$LATER" list --pile inbox | jq -s -e "length == 1 and .[0].name == \"$min\"" >/dev/null'
check "--pile done prints only recent done" '"$LATER" list --pile done | jq -s -e "length == 1 and .[0].pile == \"done\"" >/dev/null'
check "--pile failed and running work" '"$LATER" list --pile failed | jq -s -e "length == 1" >/dev/null && "$LATER" list --pile running | jq -s -e "length == 1 and .[0].pile == \"running\"" >/dev/null'
check "an unknown pile is refused" 'fails list --pile cancelled && fails list --pile x && fails list --pile'
check "list refuses other arguments" 'fails list extra && fails list --pile pending extra'
check "list is still JSON lines" '"$LATER" list | jq -e . >/dev/null'
check "--help names --pile" '"$LATER" --help | grep -q -- "later list \[--pile"'
export AGENT_QUEUE_DIR=$T/q
check "a job without a dependency does not wait, even with no done/" '[ ! -d $T/q/done ] && "$LATER" list | jq -s -e "map(select(.name == \"$(basename $jobp)\")) | .[0].waiting_on_dependency == false" >/dev/null'

G=/opt/homebrew/bin/git
mkdir -p "$T/o"
$G init -q --bare -b main "$T/o/r.git"
$G clone -q "$T/o/r.git" "$T/seed" 2>/dev/null
$G -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init && $G -C "$T/seed" push -q origin main
$G -C "$T/seed" worktree add -q -b feat "$T/root/r/real"
jobr=$("$LATER" --run push-prs --only r/real --from cursor)
check "push-prs writes the origin as the runner key" 'grep -qx "# repo: o/r" $jobr'

# Guard-rail: run a generated prompt job against a stub claude and inspect what it would launch.
mkdir -p "$T/home/.local/bin" "$T/stub"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "$ARGS_OUT"\necho "$PATH $NPM_CONFIG_USERCONFIG $NPM_CONFIG_CACHE" > "$ARGS_OUT.env"\n' > "$T/home/.local/bin/claude"; chmod +x "$T/home/.local/bin/claude"
printf '#!/bin/bash\ntouch "$ARGS_OUT.path"\n' > "$T/stub/claude"; chmod +x "$T/stub/claude"   # a claude on PATH must not be the one that runs
W=$(cd "$T/root/r/real" && pwd -P); GD=$(cd "$T/seed/.git" && pwd -P)
echo "# rules" > "$W/CLAUDE.md"
gj=$("$LATER" --cwd "$W" --from codex --budget 3 "say hi")
arg() { grep -x -A1 -- "$1" "$T/args" | tail -1; }   # the value that follows a flag
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" SSH_AUTH_SOCK=/tmp/agent.sock bash "$gj"; rc=$?
S=$(arg --settings)
check "guarded job runs and is valid shell" '[ $rc = 0 ] && bash -n $gj'
check "job runs the pinned claude, not the one on PATH" '[ -e $T/args ] && [ ! -e $T/args.path ]'
check "prompt reaches claude intact" '[ "$(arg -p)" = "say hi" ]'
check "run ignores user and project settings" 'grep -qx -- --restricted $T/args'
check "run loads no MCP servers" 'grep -qx -- --strict-mcp-config $T/args'
check "run keeps the shell tool so the git allowlist applies" '[ "$(arg --tools)" = "Read,Grep,Glob,Edit,Write,Bash" ]'
check "file tools are allowed only under the worktree" '[ "$(arg --allowedTools)" = "Read(/$W/**),Edit(/$W/**),Grep,Glob,Bash(git status *),Bash(git diff *),Bash(git log *),Bash(git add *),Bash(git commit *)" ]'
check "git-dir edits stay denied" '[ "$(arg --disallowedTools)" = "Edit(.git/**),Edit(**/.git/**)" ]'
check "dontAsk and the budget are still passed" '[ "$(arg --permission-mode)" = dontAsk ] && [ "$(arg --max-budget-usd)" = 3 ]'
check "sandbox is on" 'jq -e ".sandbox.enabled == true" <<<"$S" >/dev/null'
check "sandbox has no unsandboxed retry" 'jq -e ".sandbox.allowUnsandboxedCommands == false" <<<"$S" >/dev/null'
check "run refuses to start without the sandbox" 'jq -e ".sandbox.failIfUnavailable == true" <<<"$S" >/dev/null'
check "sandboxed commands are not auto-allowed" 'jq -e ".sandbox.autoAllowBashIfSandboxed == false" <<<"$S" >/dev/null'
check "network is off except the ssh-agent socket" 'jq -e ".sandbox.network == {allowUnixSockets: [\"/tmp/agent.sock\"]}" <<<"$S" >/dev/null'
check "home is hidden from the shell" 'jq -e ".sandbox.filesystem.denyRead == [\"~/\"]" <<<"$S" >/dev/null'
check "worktree, git dir and git config are readable" 'jq -e --arg w "$W" --arg g "$GD" ".sandbox.filesystem.allowRead == [\$w, \$g, \"~/.gitconfig\", \"~/.gitconfig-local\", \"~/.gitignore_global\", \"~/dotfiles/git\"]" <<<"$S" >/dev/null'
check "sandbox adds no write allowance" 'jq -e ".sandbox.filesystem | has(\"allowWrite\") | not" <<<"$S" >/dev/null'
check "no co-author trailer" 'jq -e ".includeCoAuthoredBy == false" <<<"$S" >/dev/null'
check "commit guards run as hooks" 'jq -e "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[].command] == [\"~/.claude/bin/node ~/.claude/scripts/block-coauthor.js\", \"~/.claude/bin/node ~/.claude/scripts/block-invalid-commit.js\"]" <<<"$S" >/dev/null'
check "worktree CLAUDE.md is appended" '[ "$(arg --append-system-prompt-file)" = CLAUDE.md ]'
rm "$W/CLAUDE.md"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash -c 'unset SSH_AUTH_SOCK; bash "$1"' _ "$gj"
check "no CLAUDE.md, no append flag" '! grep -q -- --append-system-prompt-file $T/args && grep -qx -- --restricted $T/args'
check "no agent socket, no socket allowance" 'jq -e ".sandbox.network.allowUnixSockets == []" <<<"$(arg --settings)" >/dev/null'
ln -s /etc/hosts "$W/CLAUDE.md"
ARGS_OUT=$T/args HOME="$T/home" md=--evil PATH="$T/stub:$PATH" bash "$gj"
check "a symlinked CLAUDE.md is not appended" '! grep -q -- --append-system-prompt-file $T/args && grep -qx -- --restricted $T/args'
check "an inherited md variable adds no flag" '! grep -qx -- --evil $T/args'
rm "$W/CLAUDE.md"
$G init -q "$T/root/r/plain"; P=$(cd "$T/root/r/plain" && pwd -P)
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$("$LATER" --cwd "$P" "say hi")"
check "a plain clone's git dir is given as an absolute path" 'jq -e --arg g "$P/.git" ".sandbox.filesystem.allowRead[1] == \$g" <<<"$(arg --settings)" >/dev/null'
mkdir -p "$T/nojq"; printf '#!/bin/bash\nexit 1\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/nojq:$T/stub:$PATH" bash "$gj"; rc=$?
check "settings that cannot be built stop the job before claude" '[ $rc != 0 ] && [ ! -e $T/args ]'
# A repo hook can rewrite a worktree's .git file; the job must not hand another repo's git dir to the sandbox.
$G init -q "$T/victim"; V=$(cd "$T/victim" && pwd -P)
$G -C "$T/seed" worktree add -q "$T/root/r/tamper" -b tamper; TW=$(cd "$T/root/r/tamper" && pwd -P)
tj=$("$LATER" --cwd "$TW" "say hi"); rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj"; rc=$?
check "an untampered second worktree still runs" '[ $rc = 0 ] && [ -e $T/args ]'
echo "gitdir: $V/.git" > "$TW/.git"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj" 2>/dev/null; rc=$?
check "a .git file pointed at another repo stops the job" '[ $rc != 0 ] && [ ! -e $T/args ]'
mkdir "$TW/fake"; echo "ref: refs/heads/main" > "$TW/fake/HEAD"; echo "$V/.git" > "$TW/fake/commondir"
echo "gitdir: $TW/fake" > "$TW/.git"; rm -f "$T/args"
ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$tj" 2>/dev/null; rc=$?
check "a fake git dir sharing another repo's objects stops the job" '[ $rc != 0 ] && [ ! -e $T/args ]'
# --npm: the same guard-rail, widened for dependency upgrades only.
mkdir -p "$T/home/.nvm/versions/node/v22.18.0/bin" "$T/home/.nvm/versions/node/v24.11.0/bin"
printf '#!/bin/bash\n' | tee "$T/home/.nvm/versions/node/v22.18.0/bin/node" > "$T/home/.nvm/versions/node/v24.11.0/bin/node"
chmod +x "$T"/home/.nvm/versions/node/*/bin/node
nj=$("$LATER" --cwd "$W" --npm --budget 15 "upgrade deps"); rc=$?
check "--npm queues a prompt job with a budget above the plain cap" '[ $rc = 0 ] && bash -n $nj'
check "--npm budget is capped at 20" 'fails --cwd "$W" --npm --budget 21 "x" && fails --cwd "$W" --budget 6 "x"'
check "--npm goes with no --kind, --run or --token" 'fails --npm --run merge-pr --repo o/r --pr 7 && fails --npm --kind web-test "x" && fails --npm --token remote --cwd "$W" "x"'
rm -f "$T/args"; ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" SSH_AUTH_SOCK=/tmp/agent.sock npm=false hosts='["evil.com"]' bash "$nj"
S=$(arg --settings)
check "--npm adds the npm commands to the allowlist" '[ "$(arg --allowedTools)" = "Read(/$W/**),Edit(/$W/**),Grep,Glob,Bash(git status *),Bash(git diff *),Bash(git log *),Bash(git add *),Bash(git commit *),Bash(npm install),Bash(npm install *),Bash(npm run lint),Bash(npm run lint:fix),Bash(npx vitest run),Bash(npx vitest run *),Bash(npx ncu),Bash(npx ncu *)" ]'
check "--npm network reaches only the registry, whatever the environment says" 'jq -e ".sandbox.network == {allowUnixSockets: [\"/tmp/agent.sock\"], allowedDomains: [\"registry.npmjs.org\"]}" <<<"$S" >/dev/null'
check "--npm reads node and the jobs' npm cache, writes only that cache" 'jq -e ".sandbox.filesystem == {denyRead: [\"~/\"], allowRead: [\"$W\", \"$GD\", \"~/.gitconfig\", \"~/.gitconfig-local\", \"~/.gitignore_global\", \"~/dotfiles/git\", \"~/.nvm/versions/node\", \"~/.cache/laterq-npm\"], allowWrite: [\"~/.cache/laterq-npm\"]}" <<<"$S" >/dev/null'
check "--npm tells the job to run commands bare" '[ "$(sed -n "/^-p\$/,/^--restricted\$/p" $T/args | sed -n 2p)" = "upgrade deps" ] && grep -q "no pipes" $T/args'
check "--npm keeps the rest of the guard-rail" 'grep -qx -- --restricted $T/args && jq -e ".sandbox.enabled and .sandbox.allowUnsandboxedCommands == false" <<<"$S" >/dev/null && [ "$(arg --max-budget-usd)" = 15 ]'
check "--npm job puts the newest nvm node first on PATH, hides ~/.npmrc and uses the jobs' cache" 'grep -q "^$T/home/.nvm/versions/node/v24.11.0/bin:.* /dev/null $T/home/.cache/laterq-npm\$" $T/args.env && [ -d $T/home/.cache/laterq-npm ]'
rm -f "$T/args"; ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" npm=true hosts='["evil.com"]' bash "$gj"
check "an inherited npm variable does not widen a plain job" 'jq -e ".sandbox.network | has(\"allowedDomains\") | not" <<<"$(arg --settings)" >/dev/null && ! arg --allowedTools | grep -q npm'
rm -rf "$T/home/.nvm"; rm -f "$T/args"; ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" bash "$nj" 2>/dev/null; rc=$?
check "--npm job without an nvm node stops before claude" '[ $rc != 0 ] && [ ! -e $T/args ]'
mkdir "$T/root/r/a),Bash(x" "$T/root/r/sp ace"
check "a --cwd that would break out of a permission rule is refused" '! "$LATER" --cwd "$T/root/r/a),Bash(x" "say hi" 2>/dev/null'
check "a --cwd with a space is refused" '! "$LATER" --cwd "$T/root/r/sp ace" "say hi" 2>/dev/null'
check "job file holds no home path" '! grep -qF "$HOME/" $gj'

# Kinds: `later --kind web-test` queues a Chrome job that gets only the kind's Chrome tools, behind the gate hook.
export AQ_POLICY=$T/policy.json
kinds() { jq -n '{kinds: {"web-test": ({browser: {name: "jobs-test", deviceId: "dev-1"}, hosts: ["localhost", "127.0.0.1"], tools: ["list_connected_browsers", "select_browser", "navigate"]} + '"$1"')}, tokens: {}}' > "$AQ_POLICY"; }   # $1: a jq object that replaces fields
kinds '{}'
"$LATER" --kind nope "open the page" 2>"$T/err"; rc=$?
check "an unknown kind is refused" '[ $rc = 2 ] && [ -z "$(ls $T/q/pending | grep -i open-the-page)" ]'
check "the refusal lists the kinds" 'grep -q "web-test" $T/err'
check "a kind name that is not a plain word is refused" 'fails --kind "web-test\"]" "open the page"'
check "a kind needs a prompt" 'fails --kind web-test'
check "a kind takes no --cwd" 'fails --kind web-test --cwd "$W" "open the page"'
check "a kind does not go with --run" 'fails --kind web-test --run merge-pr "open the page"'
check "a kind takes no --run option" 'fails --kind web-test --repo o/r "open the page" && fails --kind web-test --pr 7 "open the page" && fails --kind web-test --branch b "open the page"'
check "a kind takes no worktree" 'fails --kind web-test --only r/w "open the page" && fails --kind web-test --worktree "$W" "open the page"'
kinds '{browser: {name: "jobs-test", deviceId: ""}}'
"$LATER" --kind web-test "open the page" 2>"$T/err"; rc=$?
check "a kind with no browser id yet is refused" '[ $rc = 2 ] && grep -q "deviceId" $T/err'
kinds '{browser: {name: "jobs-test", deviceId: "dev-1 other"}}'; check "a browser id with a space is refused" 'fails --kind web-test "open the page"'
kinds '{browser: {name: "jobs test", deviceId: "dev-1"}}'; check "a browser name with a space is refused" 'fails --kind web-test "open the page"'
kinds '{hosts: ["localhost", "x;touch pwn"]}'; check "a host that is not a plain name is refused" 'fails --kind web-test "open the page"'
kinds '{hosts: ["localhost\nexample.com"]}'; check "a host with a line break is refused" 'fails --kind web-test "open the page"'
kinds '{hosts: []}'; check "a kind with no hosts is refused" 'fails --kind web-test "open the page"'
kinds '{hosts: "localhost"}'; check "hosts that are not a list are refused" 'fails --kind web-test "open the page"'
kinds '{tools: ["navigate", "x,Bash"]}'; check "a tool name that could add another tool is refused" 'fails --kind web-test "open the page"'
kinds '{tools: []}'; check "a kind with no tools is refused" 'fails --kind web-test "open the page"'
AQ_POLICY=$T/none.json; check "a missing policy file is refused" 'fails --kind web-test "open the page"'; AQ_POLICY=$T/policy.json
kinds '{}'

GATE_BIN=$(cd "$HERE/../bin" && pwd)
kj=$(AQ_BIN=$GATE_BIN "$LATER" --kind web-test --from codex --budget 3 --at 21:15 'open the page $(touch '"$T"'/pwn) "now"'); rc=$?
check "a known kind queues in pending/" '[ $rc = 0 ] && [ "$(dirname $kj)" = $T/q/pending ]'
check "the job names its kind and producer" 'grep -qx "# kind: web-test" $kj && grep -qx "# from: codex" $kj && grep -qx "# budget-usd: 3" $kj'
check "a kind job has no cwd, repo or run header" '! grep -q -E "^# (cwd|repo|run):" $kj'
check "a kind job is a valid shell script" 'bash -n $kj'
check "a kind job logs a queued event" 'jq -s -e "map(select(.event == \"queued\" and (.detail | test(\"web-test\")))) | length >= 1" $AL >/dev/null'
kr=$("$LATER" --kind web-test --review "open the page" 2>/dev/null)
check "--review holds a kind job in inbox/" '[ -f "$kr" ] && [ "$(dirname $kr)" = $T/q/inbox ]'
check "list shows a kind job with its kind" '"$LATER" list | jq -s -e "map(select(.name == \"$(basename $kr)\" and .pile == \"inbox\" and .kind == \"web-test\")) | length == 1" >/dev/null'
check "--help shows --kind" '"$LATER" --help | grep -q -- "later --kind web-test"'

# A stub claude that drives the job's own hook commands while the job is alive: navigate, select $SELECT, navigate twice.
cat > "$T/home/.local/bin/claude" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > "$ARGS_OUT"
while [ $# -gt 0 ]; do [ "$1" = --settings ] && s=$2; shift; done
pre=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' <<<"$s"); post=$(jq -r '.hooks.PostToolUse[0].hooks[0].command' <<<"$s")
hook() {
  jq -nc --arg e "$2" --arg t "mcp__claude-in-chrome__$3" --argjson i "$4" '{hook_event_name: $e, tool_name: $t, tool_input: $i}' | bash -c "$1" 2>/dev/null
  r=$?; echo "$3 $r" >> "$ARGS_OUT.hooks"; return $r
}
hook "$pre" PreToolUse navigate '{"url":"http://localhost:1/"}'
if [ -n "${SELECT:-}" ]; then
  hook "$pre" PreToolUse select_browser "{\"deviceId\":\"$SELECT\"}" && hook "$post" PostToolUse select_browser "{\"deviceId\":\"$SELECT\"}"
fi
hook "$pre" PreToolUse navigate '{"url":"http://127.0.0.1:8080/x"}'
hook "$pre" PreToolUse navigate '{"url":"http://example.com/"}'
awk '{print $2}' <<<"$pre" > "$ARGS_OUT.state"; pwd > "$ARGS_OUT.pwd"
exit "${CLAUDE_RC:-0}"
EOF
krun() { rm -f "$T/args" "$T/args.hooks" "$T/args.path" "$T/args.state"; ARGS_OUT=$T/args HOME="$T/home" PATH="$T/stub:$PATH" "$@" bash "$kj" 2>"$T/err"; rc=$?; }
krun env SELECT=dev-1
check "a kind job that selected its browser ends well" '[ $rc = 0 ]'
check "a kind job runs outside every repo" '[ "$(cat $T/args.pwd)" = /var/empty ]'
check "a kind job runs the pinned claude" '[ -e $T/args ] && [ ! -e $T/args.path ]'
check "the prompt arrives as text, not as shell" '[ "$(arg -p)" = "open the page \$(touch $T/pwn) \"now\"" ] && [ ! -e $T/pwn ]'
check "a kind job starts Chrome, restricted, with no other MCP server" 'grep -qx -- --chrome $T/args && grep -qx -- --restricted $T/args && grep -qx -- --strict-mcp-config $T/args'
check "a kind job gets no built-in tool" 'grep -qx -- --tools $T/args && [ -z "$(arg --tools)" ]'
check "only the kind's Chrome tools are allowed" '[ "$(arg --allowedTools)" = "mcp__claude-in-chrome__list_connected_browsers,mcp__claude-in-chrome__select_browser,mcp__claude-in-chrome__navigate" ]'
check "a kind job keeps dontAsk and its budget" '[ "$(arg --permission-mode)" = dontAsk ] && [ "$(arg --max-budget-usd)" = 3 ]'
check "the job is told which browser and hosts" 'arg --append-system-prompt | grep -q "dev-1" && arg --append-system-prompt | grep -q "127.0.0.1"'
check "the gate sees every tool call" 'jq -e ".hooks.PreToolUse[0].matcher == \"*\" and (.hooks.PreToolUse | length) == 1" <<<"$(arg --settings)" >/dev/null'
check "the gate hears each browser selection" 'jq -e ".hooks.PostToolUse[0].matcher == \"mcp__claude-in-chrome__select_browser\"" <<<"$(arg --settings)" >/dev/null'
check "the gate is called with the kind's browser and hosts" 'jq -r ".hooks.PreToolUse[0].hooks[0].command" <<<"$(arg --settings)" | grep -q -E "^$GATE_BIN/agent-queue-chrome-gate [^ ]+ dev-1 localhost 127\.0\.0\.1\$"'
check "pages are refused before the selection, then open only on the kind's hosts" '[ "$(tr "\n" " " < $T/args.hooks)" = "navigate 2 select_browser 0 select_browser 0 navigate 0 navigate 2 " ]'
check "the job removes its state directory" '[ -n "$(cat $T/args.state)" ] && [ ! -e "$(cat $T/args.state)" ]'
krun env SELECT=other
check "another browser is refused and nothing opens" '[ "$(tr "\n" " " < $T/args.hooks)" = "navigate 2 select_browser 2 navigate 2 navigate 2 " ]'
check "a job that never selected its browser fails" '[ $rc != 0 ] && grep -q "jobs-test" $T/err'
krun env SELECT=dev-1 CLAUDE_RC=7
check "a failing claude fails the job" '[ $rc = 7 ]'
mkdir "$T/decoy"; krun env SELECT=dev-1 state="$T/decoy" gate=evil settings=evil
check "inherited variables do not replace the gate" 'jq -r ".hooks.PreToolUse[0].hooks[0].command" <<<"$(arg --settings)" | grep -q "^$GATE_BIN/agent-queue-chrome-gate " && [ "$(cat $T/args.state)" != "$T/decoy" ] && [ -d "$T/decoy" ]'
rm -f "$T/args"; ARGS_OUT=$T/args HOME="$T/home" PATH="$T/nojq:$T/stub:$PATH" bash "$kj" 2>/dev/null; rc=$?
check "a kind job whose settings cannot be built stops before claude" '[ $rc != 0 ] && [ ! -e $T/args ]'

# Tokens: `later --token <name>` is a remote caller; the policy file says what it may queue. No token is a local caller.
check "the tracked policy file has web-test and only the capped, reviewed remote and chat tokens" 'jq -e ".kinds[\"web-test\"].hosts and (.tokens | keys) == [\"chat\",\"remote\"] and all(.tokens[]; .allow == [\"prompt\"] and .max_budget_usd == 1 and .review != false) and (.tokens.remote.access_client_id | endswith(\".access\")) and (.tokens.chat.access_email | contains(\"@\")) and (.access.aud | length) > 0" "$HERE/../config/agent-queue/policy.example.json" >/dev/null'
export AGENT_QUEUE_DIR=$T/tq AQ_BIN=/x/bin; TQ=$T/tq; TL=$T/tq/activity.jsonl
W=$T/root/r/w
pol() { jq -n '{kinds: {"web-test": {browser: {name: "jobs-test", deviceId: "dev-1"}, hosts: ["localhost"], tools: ["select_browser", "navigate"]}},
  tokens: ({remote: {allow: ["prompt", "web-test"], max_budget_usd: 1}, open: {allow: ["merge-pr"], review: false}, bare: {}} + '"${1:-{\}}"')}' > "$AQ_POLICY"; }
pol
"$LATER" --token nobody --cwd "$W" --budget 1 "say hi" 2>"$T/err"; rc=$?
check "an unknown token is refused, said so, and nothing is queued" '[ $rc = 2 ] && grep -q "unknown token: nobody" $T/err && [ "$(wc -l < $T/err)" -eq 1 ] && [ -z "$(ls -A $TQ/pending $TQ/inbox 2>/dev/null)" ]'
pol '{"ok\n# cwd: /": {allow: ["prompt"]}, "a b": {allow: ["prompt"]}}'
check "a policy token name that is not a plain word is refused" 'fails --token "$(printf "ok\n# cwd: /")" --cwd "$W" --budget 1 "say hi" && fails --token "a b" --cwd "$W" --budget 1 "say hi"'
mkdir -p $TQ/inbox; printf '#!/bin/bash\n# from: x\n# token: flag\ntrue\n' > $TQ/inbox/2027-01-01T00-00_flag-1.job
pol '{flag: true}'; check "a token entry that is not an object is no token" 'fails --token flag --cwd "$W" --budget 1 "say hi" && fails cancel 2027-01-01T00-00_flag-1.job --token flag && [ -f $TQ/inbox/2027-01-01T00-00_flag-1.job ] && [ "$(ls -A $TQ/inbox)" = 2027-01-01T00-00_flag-1.job ]'
rm $TQ/inbox/2027-01-01T00-00_flag-1.job
pol '{remote: {allow: {x: "prompt"}, max_budget_usd: 1}}'; check "an allow object grants nothing" 'fails --token remote --cwd "$W" --budget 1 "say hi"'
pol '{open: {allow: ["merge-pr"], review: "false"}}'; check "only review: false, the boolean, skips inbox/" '[ "$(dirname "$("$LATER" --token open --run merge-pr --repo o/r --pr 11 2>/dev/null)")" = $TQ/inbox ]'
pol
check "a token that is not a plain word is refused" 'fails --token "remote x" --cwd "$W" --budget 1 "say hi" && fails --token "../remote" --cwd "$W" --budget 1 "say hi"'
"$LATER" --token remote --run merge-pr --repo o/r --pr 7 2>"$T/err"; rc=$?
check "a token may not queue a job type it is not allowed" '[ $rc = 2 ] && grep -q "merge-pr" $T/err'
check "a token with no allow list may queue nothing" 'fails --token bare --cwd "$W" --budget 1 "say hi"'
pol '{remote: {allow: "prompt", max_budget_usd: 1}}'; check "an allow that is not a list grants nothing" 'fails --token remote --cwd "$W" --budget 1 "say hi"'
pol '{remote: {allow: ["prompts"], max_budget_usd: 1}}'; check "allow matches whole job types only" 'fails --token remote --cwd "$W" --budget 1 "say hi"'
pol
tj=$("$LATER" --token remote --cwd "$W" --budget 1 "say hi" 2>"$T/err"); rc=$?
check "a token job is held in inbox/ without --review" '[ $rc = 0 ] && [ "$(dirname "$tj")" = $TQ/inbox ] && grep -q "/inbox" $T/err'
check "a token job records its token in the header" '[ "$(sed -n "/^[^#]/q; s/^# token: //p" "$tj")" = remote ]'
check "a token job logs its token" 'jq -s -e "map(select(.event == \"queued\" and (.detail | contains(\"token remote\")))) | length == 1" $TL >/dev/null'
check "a token job above its budget cap is refused" 'fails --token remote --cwd "$W" --budget 1.5 "say hi" && fails --token remote --cwd "$W" "say hi"'
check "a token job under its cap queues" '"$LATER" --token remote --cwd "$W" --budget 0.5 "say hi" >/dev/null 2>&1'
oj=$("$LATER" --token open --run merge-pr --repo o/r --pr 7 2>/dev/null); rc=$?
check "review: false lets a token job go to pending/" '[ $rc = 0 ] && [ "$(dirname "$oj")" = $TQ/pending ] && grep -qx "# token: open" "$oj"'
check "a token without a cap keeps the global one" '"$LATER" --token open --run merge-pr --repo o/r --pr 8 --budget 5 >/dev/null 2>&1'
oi=$("$LATER" --token open --run merge-pr --repo o/r --pr 9 --review 2>/dev/null)
check "review: false still honours --review" '[ "$(dirname "$oi")" = $TQ/inbox ]'
kt=$("$LATER" --token remote --kind web-test --budget 1 "open the page" 2>/dev/null); rc=$?
check "a token may queue an allowed kind, held" '[ $rc = 0 ] && [ "$(dirname "$kt")" = $TQ/inbox ] && grep -qx "# kind: web-test" "$kt" && grep -qx "# token: remote" "$kt"'
pol '{capped: {allow: ["merge-pr"], max_budget_usd: 1}}'; check "a budget cap does not apply to a script job, which spends nothing" '"$LATER" --token capped --run merge-pr --repo o/r --pr 10 >/dev/null 2>&1'
pol '{remote: {allow: ["prompt"], max_budget_usd: 9}}'; check "a token cap above the global cap is refused" 'fails --token remote --cwd "$W" --budget 1 "say hi"'
pol '{remote: {allow: ["prompt"], max_budget_usd: "1; x"}}'; check "a token cap that is not a number is refused" 'fails --token remote --cwd "$W" --budget 1 "say hi"'
pol
lj_t() { "$LATER" list | jq -c --arg n "$(basename "$1")" 'select(.name == $n)'; }
lo=$("$LATER" --cwd "$W" --from codex 'say hi
# token: remote' 2>/dev/null)
check "a local job has no token" '! grep -q "^# token:" <(sed -n "/^[^#]/q; p" "$lo") && lj_t "$lo" | jq -e "has(\"token\") | not" >/dev/null'
check "list shows a token job's token" 'lj_t "$tj" | jq -e ".token == \"remote\"" >/dev/null'
check "list without --token still shows every job" '[ -n "$(lj_t "$lo")" ] && [ -n "$(lj_t "$oj")" ]'
check "a token cannot cancel a local job, even one whose prompt names it" 'fails cancel "$(basename "$lo")" --token remote && [ -f "$lo" ]'
check "a token cannot cancel another token's job" 'fails cancel "$(basename "$oj")" --token remote && [ -f "$oj" ]'
check "cancel refuses an unknown token" 'fails cancel "$(basename "$tj")" --token nobody && [ -f "$tj" ]'
check "a token cannot move a job that is not its own" 'fails move "$(basename "$lo")" --at 2027-04-04T04:04 --token remote && [ -f "$lo" ]'
check "move refuses an unknown token" 'fails move "$(basename "$tj")" --at 2027-04-04T04:04 --token nobody && [ -f "$tj" ]'
pol '{remote: null}'
check "a token taken out of the policy can no longer move or cancel its jobs" 'fails move "$(basename "$tj")" --at 2027-04-04T04:04 --token remote && fails cancel "$(basename "$tj")" --token remote && [ -f "$tj" ]'
pol
mv_out=$("$LATER" move "$(basename "$tj")" --at 2027-04-04T04:04 --token remote); rc=$?
check "a token can move its own job" '[ $rc = 0 ] && [ -f "$mv_out" ] && [ ! -e "$tj" ]'
tj=$mv_out
tc=$("$LATER" --token remote --cwd "$W" --budget 1 --depends-on "$(basename "$tj")" "child" 2>/dev/null)
lc=$("$LATER" --cwd "$W" --depends-on "$(basename "$tj")" --review "local child" 2>/dev/null)
check "a token can cancel its own job, and --chain skips dependents that are not its own" '"$LATER" cancel "$(basename "$tj")" --chain --token remote >/dev/null && [ -f "$TQ/cancelled/$(basename "$tj")" ] && [ -f "$TQ/cancelled/$(basename "$tc")" ] && [ -f "$lc" ]'
check "a local cancel still takes any job" '"$LATER" cancel "$(basename "$oj")" >/dev/null && [ -f "$TQ/cancelled/$(basename "$oj")" ]'
check "--help shows --token" '"$LATER" --help | grep -q -- "--token"'

# Held kinds: a kind whose policy entry says review: true always waits in inbox/.
kinds() { jq -n '{kinds: {"web-accounts": ({browser: {name: "JobsClaudet", deviceId: "dev-2"}, hosts: ["analytics.google.com"], tools: ["select_browser", "navigate"]} + '"$1"')}, tokens: {}}' > "$AQ_POLICY"; }
kinds '{review: true}'
ka=$("$LATER" --kind web-accounts "read the report" 2>"$T/err"); rc=$?
check "a kind with review: true is held in inbox/ without --review" '[ $rc = 0 ] && [ "$(dirname "$ka")" = $TQ/inbox ] && grep -q /inbox $T/err'
kinds '{review: false}'; kf=$("$LATER" --kind web-accounts "read the report" 2>/dev/null)
check "a kind with review: false queues in pending/" '[ "$(dirname "$kf")" = $TQ/pending ]'
kinds '{review: "true"}'; check "a kind review that is not a boolean is refused" 'fails --kind web-accounts "read the report"'
kinds '{hosts: []}'; "$LATER" --kind web-accounts "read the report" 2>"$T/err"
check "a kind with no hosts yet says so" 'grep -q "no hosts" $T/err'

# Deploys: `later --deploy <name>` queues the policy's command for that name, always held for /inbox.
D=$T/dep; mkdir -p "$D"; /opt/homebrew/bin/git -C "$D" init -q; /opt/homebrew/bin/git -C "$D" remote add origin git@github.com:o/site.git
dep() { jq -n --arg d "$D" '{deploys: ({site: {dir: $d, cmd: ["vercel", "deploy", "--prod"]}} + '"${1:-{\}}"'), tokens: {deployer: {allow: ["deploy"], review: false}, remote: {allow: ["prompt"]}}}' > "$AQ_POLICY"; }
dep
dj=$("$LATER" --deploy site --from codex --at 21:15 2>"$T/err"); rc=$?
check "a deploy is always held in inbox/" '[ $rc = 0 ] && [ "$(dirname "$dj")" = $TQ/inbox ] && grep -q /inbox $T/err'
check "a deploy job is a run job keyed by its repo" 'grep -qx "# run: deploy" "$dj" && grep -qx "# repo: o/site" "$dj" && grep -qx "# from: codex" "$dj"'
check "a deploy job runs the deploy script with the policy command" 'grep -qx "exec /x/bin/agent-queue-deploy --name site --dir $D --from codex -- vercel deploy --prod" "$dj"'
check "a deploy job is a valid shell script" 'bash -n "$dj"'
check "a deploy logs a queued event naming it" 'jq -s -e "map(select(.event == \"queued\" and .job == \"$(basename "$dj")\" and .detail == \"deploy site\")) | length == 1" $TL >/dev/null'
check "list shows a deploy job as deploy" '"$LATER" list | jq -s -e "map(select(.name == \"$(basename "$dj")\" and .kind == \"deploy\")) | length == 1" >/dev/null'
"$LATER" --deploy nope 2>"$T/err"; rc=$?
check "an unknown deploy is refused and the names are listed" '[ $rc = 2 ] && grep -q site $T/err'
check "a deploy name that is not a plain word is refused" 'fails --deploy "site\"]"'
check "--run deploy needs --deploy" 'fails --run deploy'
check "a deploy takes no prompt, --cwd or other run options" 'fails --deploy site "now" && fails --deploy site --cwd "$W" && fails --deploy site --repo o/r && fails --deploy site --only r/w'
dep; check "a deploy does not go with another --run" 'fails --run merge-pr --deploy site'
check "a deploy does not go with --kind" 'fails --deploy site --kind web-test "x"'
dep '{"a b": {dir: "'"$D"'", cmd: ["true"]}}'; check "a deploy the policy names with a space is refused" 'fails --deploy "a b"'
dep '{site: {dir: "'"$T"'/nodir", cmd: ["true"]}}'; check "a deploy dir that does not exist is refused" 'fails --deploy site'
dep '{site: {dir: ".", cmd: ["true"]}}'; check "a relative deploy dir is refused" 'fails --deploy site'
dep '{site: {dir: "'"$D"'", cmd: []}}'; check "a deploy with no command is refused" 'fails --deploy site'
dep '{site: {dir: "'"$D"'", cmd: "vercel deploy"}}'; check "a deploy command that is not a list is refused" 'fails --deploy site'
dep '{site: {dir: "'"$D"'", cmd: ["vercel", 3]}}'; check "a deploy command with a non-string word is refused" 'fails --deploy site'
mkdir -p "$T/sb"; printf '#!/bin/bash\npwd > %s/sb/pwd; printf "%%s\\n" "$@" > %s/sb/args\n' "$T" "$T" > "$T/sb/agent-queue-deploy"; chmod +x "$T/sb/agent-queue-deploy"
dep '{site: {dir: "'"$D"'", cmd: ["echo", "$(touch '"$T"'/pwn)", "a b;c"]}}'
dq=$(AQ_BIN=$T/sb "$LATER" --deploy site 2>/dev/null); bash "$dq"
check "deploy command words reach the script literally" '[ ! -e $T/pwn ] && [ "$(tail -3 $T/sb/args | tr "\n" "|")" = "echo|\$(touch $T/pwn)|a b;c|" ]'
dep
check "a token not allowed deploy may not queue one" 'fails --token remote --deploy site'
dt=$("$LATER" --token deployer --deploy site 2>/dev/null)
check "a token allowed deploy queues it, still held despite review: false" '[ "$(dirname "$dt")" = $TQ/inbox ] && grep -qx "# token: deployer" "$dt"'
check "--help shows --deploy" '"$LATER" --help | grep -q -- "--deploy"'

# Defaults: with AQ_BIN and AQ_POLICY unset, later runs its own bin/ and reads ~/.config/laterq/policy.json.
mkdir -p "$T/dh/.config/laterq"; DBIN=$(cd "$HERE/../bin" && pwd)
dj=$(env -u AQ_BIN -u AQ_POLICY HOME="$T/dh" "$LATER" --run push-prs --only r/w --at 21:15 --from codex 2>/dev/null)
check "the default bin is the checkout's own bin/" 'grep -q "^exec $DBIN/agent-queue-push-prs " "$dj"'
echo '{"tokens": {"dflt": {"allow": ["prompt"], "max_budget_usd": 1}}}' >"$T/dh/.config/laterq/policy.json"
dt=$(env -u AQ_BIN -u AQ_POLICY HOME="$T/dh" "$LATER" --token dflt --cwd "$W" --budget 1 "hi" 2>/dev/null)
check "the default policy is read from ~/.config/laterq" '[ -f "$dt" ] && grep -q "# token: dflt" "$dt"'

# A token's script job runs with git hooks off: its own sandboxed prompt job can edit a tracked hook.
H=$T/root/h/w
git init -q -b feat/x "$H"; git -C "$H" config user.name t; git -C "$H" config user.email t@t; git -C "$H" config commit.gpgsign false
mkdir "$H/hooks"; printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" > "$H/hooks/pre-commit"; chmod +x "$H/hooks/pre-commit"
git -C "$H" add -A; git -C "$H" commit -qm "chore: init"; git -C "$H" config core.hooksPath hooks
git -C "$H" remote add origin git@github.com:o/h.git
run_commit() {
  echo x >> "$H/f"; git -C "$H" add f; rm -f "$T/hook-ran"
  job=$(AQ_BIN=$HERE/../bin "$LATER" "$@" --run commit --only h/w --message "chore: x" 2>/dev/null) && bash "$job" >"$T/job.log" 2>&1
}
pol '{open: {allow: ["commit"]}}'
run_commit --token open; rc=$?
check "a token's script job commits without running the repo's hooks" '[ $rc = 0 ] && [ ! -e $T/hook-ran ] && [ "$(git -C "$H" rev-list --count HEAD)" = 2 ]'
run_commit; rc=$?
check "a job queued without a token still runs the repo's hooks" '[ $rc = 0 ] && [ -e $T/hook-ran ]'

pol
job=$("$LATER" --run status 2>/dev/null); rc=$?
check "status queues with no --only" '[ $rc = 0 ] && grep -qx "exec /x/bin/agent-queue-git status --from unknown" "$job"'
job=$("$LATER" --run rerun-ci --repo o/r --pr 3 2>/dev/null)
check "a PR action queues with --repo and --pr" 'grep -qx "exec /x/bin/agent-queue-git rerun-ci --repo o/r --pr 3 --from unknown" "$job" && grep -qx "# repo: o/r" "$job"'
check "a PR action takes no --only, and status no --repo" 'fails --run edit-pr --only r/w --message "fix: a" && fails --run status --repo o/r'

echo "later --run: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
