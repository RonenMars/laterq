# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Stack

delegated: Vite 8 + React 19 + TypeScript + TanStack Query + React Router + Tailwind 4, matching the workflow-ai-ai-captain web apps, without `@port-labs/anchor-ui` (personal public repo). Node stdlib `bin/agent-queue-web.mjs` is the API and the production static server.

## Users

The owner of this Mac. They already run laterq locally and need to see and operate the queue without a terminal.

## Product Purpose

Show the later queue (inbox, pending, running, done, failed), each job's log, activity, and reports, and let the owner queue, move, and cancel jobs the same way `later` does from a shell.

## Positioning

A localhost operator console for one machine's launchd queue. It is not a multi-user SaaS and not the MCP door.

## Operating Context

`http://127.0.0.1:8796` (or Vite on 5173 proxying `/api`). Jobs live under `~/.agent-queue`. The owner also uses `later list|move|cancel` and the tiny page this app replaces.

## Capabilities and Constraints

- Listen on 127.0.0.1 only; Host and POST Origin checks stay.
- Prompt text never appears in `later list`; logs are what the job printed.
- No `--deploy` and no `--token` from the web form.
- laterq changes go through a branch and PR.
- Inferred from the recovered Claude session and the uncommitted API: write actions (queue, move, cancel) are in scope.

## Brand Commitments

Name: laterq. Wordmark and night-city dispatch art in `assets/laterq.png` (magenta, lime, purple). Tagline on the art: schedule → queue → dispatch.

## Evidence on Hand

`assets/laterq.png`. Live queue on this Mac. Existing `bin/agent-queue-web.mjs` API (uncommitted rewrite). Reference layout from workflow-ai-ai-captain port-space web (structure only).

## Product Principles

- The board is the queue, not a dashboard of vanity stats.
- Same words as `later` (`pile`, `job`, `depends-on`, `inbox`).
- Local-only: another site must not read or write the queue through the owner's browser.
- Failures name the problem (`later:` lines, missing logs, unbuilt app).
