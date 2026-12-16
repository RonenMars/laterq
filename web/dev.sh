#!/bin/sh
# Serves the API on 8796 (or AQ_WEB_PORT) and Vite on 5173; Ctrl+C stops both.
set -e
cd "$(dirname "$0")"
export PATH="$HOME/.local/bin:$PATH"
export AQ_WEB_ORIGINS="${AQ_WEB_ORIGINS:-http://127.0.0.1:5173,http://localhost:5173}"
node ../bin/agent-queue-web.mjs & api=$!
trap 'kill $api 2>/dev/null' EXIT INT TERM
npx vite --port 5173 --host 127.0.0.1
