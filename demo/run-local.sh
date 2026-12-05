#!/usr/bin/env bash
# Run the full local demo: starts anvil (Shanghai hardfork, like Aevum),
# runs demo/demo.mjs end-to-end, then stops anvil.
set -e
cd "$(dirname "$0")/.."
export PATH="$PATH:/home/hatch/.foundry/bin"

# Kill any stale anvil on this port first (a previous run's trap may not have fired).
fuser -k 8545/tcp 2>/dev/null || true
sleep 1

setsid nohup anvil --hardfork shanghai --port 8545 > /tmp/paylink-anvil.log 2>&1 < /dev/null &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT

for i in $(seq 1 30); do
  curl -s -m 2 -X POST http://127.0.0.1:8545 -H 'Content-Type: application/json' \
    -d '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' >/dev/null 2>&1 && break
  sleep 0.5
done

node demo/demo.mjs
