# laterq

<p align="center"><img src="assets/laterq.png" alt="laterq" width="640"></p>

A launchd queue that runs Claude Code jobs on a Mac at a set time, plus an MCP door so a remote Claude can queue them through Cloudflare Access.

- `bin/later` queues, lists, moves and cancels jobs, and is the only producer.
- `bin/agent-queue-run` runs due jobs every 60 seconds.
- `bin/agent-queue-door.mjs` is the MCP door.
- `later intake` turns the door's requests into jobs, under the rules in your policy file.
- `node bin/agent-queue-web.mjs` serves the queue web app on `http://127.0.0.1:8796` (build `web/` first). `scripts/install.sh` keeps it up as a LaunchAgent; `npm --prefix web run dev` is Vite for local development.


Install with `scripts/install.sh`, then edit `~/.config/laterq/policy.json`.
It links the `later` skill for Codex, Cursor and Copilot; Claude Code gets it as a plugin (below).
Everything else is in `docs/tools/agent-queue.md`.

## Use it from Claude

### Claude Code on this Mac

Install the skill once, then restart Claude Code:

```
/plugin marketplace add RonenMars/claude-marketplace
/plugin install laterq@ronenmars
```

Then ask in plain words, and the `laterq:later` skill turns the request into a `bin/later` call:

- "At 21:15, in ~/dev/worktrees/app/fix-login, fix the failing login test and commit."
- "Later tonight, upgrade the minor dependencies in ~/dev/worktrees/site/deps, run the tests, then push and open the PR."
- "What's in the later queue?" or "Move that job to 23:00" or "Cancel it."

You can also call it by name with `/laterq:later`.
A prompt job runs `claude -p` in its worktree with no conversation, so the request has to say what done means.
The job's worktree must be under `~/dev/worktrees/`, and Claude Code must already trust it, or its git commands are denied.
Results land in `~/.agent-queue/done/` or `failed/`, with the log in `~/.agent-queue/logs/<job>.log` and on the web console at `http://127.0.0.1:8796`.
Update the skill with `claude plugin marketplace update ronenmars`, then `claude plugin update laterq@ronenmars`.

### claude.ai (web, desktop, mobile)

A chat reaches the queue through the MCP door, behind Cloudflare Access.
Start it with `bin/agent-queue-door up`, then in claude.ai go to Settings → Connectors → Add custom connector, give it your door's `https://<your-domain>/mcp`, and sign in with the Access one-time PIN.
The chat then has `queue_job`, `list_jobs`, `show_job`, `move_job` and `cancel_job`.
Its jobs run under the policy token whose `access_email` is the address you signed in with (`chat` in `policy.example.json`, prompt jobs only), and they wait in `inbox/` for your approval on the Mac unless that token says `review: false`.
Setup of the Access app and tunnel is in `docs/tools/agent-queue.md` (MCP door).
Tests: `for t in scripts/test-*.sh; do bash "$t"; done`.

Built for one machine and one owner, so read the scripts before use:
- The push and merge scripts carry that owner's push-hours rules.
- `AQ_SSH_INIT` defaults to `~/dotfiles/shell/ssh-agent-init.sh`, sourced before a push only if it exists; point it at your own script, or set it empty.
- A job's sandbox may read `~/dotfiles/git`, where the owner's git config includes live; add your own include directory in `bin/later` if yours lives elsewhere.

MIT licensed, see `LICENSE`.
