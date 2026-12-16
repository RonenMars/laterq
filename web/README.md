# laterq web

Operator console for the later queue on this Mac.

```bash
npm ci
npm run dev          # API on 127.0.0.1:8796, Vite on 127.0.0.1:5173
npm run build        # then: node ../bin/agent-queue-web.mjs
npm test && npm run typecheck && npm run lint
```

No `@port-labs/anchor-ui`. The Node server in `bin/agent-queue-web.mjs` is the API and, after `build`, the static host.
