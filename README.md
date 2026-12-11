# laterq

A launchd queue that runs Claude Code jobs on a Mac at a set time, plus an MCP door so a remote Claude can queue them through Cloudflare Access.

- `bin/later` queues, lists, moves and cancels jobs, and is the only producer.
- `bin/agent-queue-run` runs due jobs every 60 seconds.
- `bin/agent-queue-door.mjs` is the MCP door.
- `later intake` turns the door's requests into jobs, under the rules in your policy file.

Install with `scripts/install.sh`, then edit `~/.config/laterq/policy.json`.
Everything else is in `docs/tools/agent-queue.md`.
Tests: `for t in scripts/test-*.sh; do bash "$t"; done`.

Built for one machine and one owner: the push and merge scripts carry that owner's push-hours rules, so read them before use.
