# laterq

<p align="center"><img src="assets/laterq.png" alt="laterq" width="640"></p>

A launchd queue that runs Claude Code jobs on a Mac at a set time, plus an MCP door so a remote Claude can queue them through Cloudflare Access.

- `bin/later` queues, lists, moves and cancels jobs, and is the only producer.
- `bin/agent-queue-run` runs due jobs every 60 seconds.
- `bin/agent-queue-door.mjs` is the MCP door.
- `later intake` turns the door's requests into jobs, under the rules in your policy file.
- `node bin/agent-queue-web.mjs` serves the queue web app on `http://127.0.0.1:8796` (build `web/` first). `scripts/install.sh` keeps it up as a LaunchAgent; `npm --prefix web run dev` is Vite for local development.


Install with `scripts/install.sh`, then edit `~/.config/laterq/policy.json`.
It links the `later` skill for Codex, Cursor and Copilot; Claude Code gets it as a plugin: `/plugin marketplace add RonenMars/claude-marketplace`, then `/plugin install laterq@ronenmars`.
Everything else is in `docs/tools/agent-queue.md`.
Tests: `for t in scripts/test-*.sh; do bash "$t"; done`.

Built for one machine and one owner, so read the scripts before use:
- The push and merge scripts carry that owner's push-hours rules.
- `AQ_SSH_INIT` defaults to `~/dotfiles/shell/ssh-agent-init.sh`, sourced before a push only if it exists; point it at your own script, or set it empty.
- A job's sandbox may read `~/dotfiles/git`, where the owner's git config includes live; add your own include directory in `bin/later` if yours lives elsewhere.

MIT licensed, see `LICENSE`.
