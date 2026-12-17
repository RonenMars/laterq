#!/usr/bin/env bash
# install.sh — install the later queue from this checkout: a policy file to edit, the LaunchAgents and the later skill.
# Re-run after moving the checkout. The MCP door is separate: bin/agent-queue-door up (docker).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONF="$HOME/.config/laterq" LA="$HOME/Library/LaunchAgents"
mkdir -p "$CONF" "$LA"
[ -e "$CONF/policy.json" ] || cp "$ROOT/config/agent-queue/policy.example.json" "$CONF/policy.json"
# the web app the agent-queue-web LaunchAgent serves (web/dist is not in git)
npm --prefix "$ROOT/web" ci --silent && npm --prefix "$ROOT/web" run build --silent
for t in "$ROOT"/LaunchAgents/*.plist.tmpl; do
  name=$(basename "$t" .tmpl) out="$LA/$(basename "$t" .tmpl)"
  launchctl bootout "gui/$(id -u)/${name%.plist}" 2>/dev/null || true
  rm -f "$out"   # an older install linked these, so never write through the link
  sed -e "s|__LATERQ__|$ROOT|g" -e "s|__HOME__|$HOME|g" "$t" >"$out"
  launchctl bootstrap "gui/$(id -u)" "$out"
done
# the `later` skill, for each other agent that has a skills dir; Claude Code gets it from the plugin (/plugin install laterq@ronenmars)
for d in "$HOME"/{.codex,.cursor,.copilot}/skills; do
  if [ -d "$d" ]; then ln -sfn "$ROOT/skills/later" "$d/later"; fi
done
echo "installed from $ROOT; edit $CONF/policy.json"
