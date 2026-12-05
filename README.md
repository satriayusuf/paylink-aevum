# PayLink — payment links with escrow on Aevum testnet

**Aevum Builder Challenge #1 (QDay) — DoraHacks.** Free, online hackathon, 16 Nov – 11 Dec 2026.
Prize pool $1,500 USDT (1st $800 / 2nd $500 / 3rd $200). Submission closes **11 Dec 2026, 08:00 UTC (15:00 WIB)**.

> Status (5 Des 2026): contracts written, **25/25 Foundry tests pass**, end-to-end demo verified
> locally on an anvil fork-style chain. **Testnet deployment is PENDING** — see
> [Blockers](#blockers) (RPC POST blocked from this build machine + faucet needs a human step).
> The deploy script and UI are ready; deployment takes ~10 minutes once those clear.

## The problem

Freelancers, sellers and creators who take stablecoin payments face a trust gap:

- **Pay first?** The buyer risks the seller disappearing after payment.
- **Work first?** The seller risks the buyer never paying.

Existing crypto checkouts (including the official starter-kit `Checkout`) move money
straight to the merchant. They also let anyone mark *any* order paid with *any* amount,
so a 0.000001-token payment can front-run the real buyer.

## The solution

**PayLink** — a merchant creates a payment link for a fixed tUSD8 amount; the payer
settles it; funds sit in **escrow** in the contract until the payer confirms delivery
(or a timeout passes). Neither side can rug the other, and every paid invoice has a
terminal state reachable by at least one party — funds are never stuck.

```
merchant -- createInvoice(payee, amount, deadline, memo) --> invoiceId (share as link)
payer    -- pay(invoiceId)              [approve + pay]  --> escrow
   ...or payWithAuthorization(...)      [EIP-3009, gasless: payer only signs]
merchant -- markDelivered(invoiceId)   (informational)
payer    -- confirmReceipt(invoiceId)   --> Released: funds to merchant
   ...or requestRefund -> merchant approveRefund  --> Refunded: funds back to payer
   ...or (merchant silent 2 days) claimRefund    --> Refunded
merchant -- (payer silent 3 days) claimAfterTimeout --> Released
anyone   -- expire / cancel unpaid invoices
```

### Why this wins on the judging criteria

| Criterion | How PayLink hits it |
|---|---|
| UX & presentation | One link, one flow; plain-language statuses; gasless pay so a first-time buyer needs no tQDAY |
| Demo, clear & structured | Reproducible 3-flow demo script (`demo/demo.mjs`) with real tx hashes; every state change is an on-chain event |
| Documentation | This README: architecture, flows, reproduction steps, testnet addresses |
| Innovation | Escrow + buyer protection + invoice-bound EIP-3009 signatures; a **watcher agent** (`demo/agent.mjs`) that enforces escrow policy autonomously — an agentic payment primitive |
| Technical quality | Fixed-amount invoices (no underpay front-running), invoice-bound auth nonces (no signature replay), reentrancy guard, checks-effects-interactions, Shanghai EVM, 25 tests incl. gasless + replay + timeout + refund paths |
| Real-world utility | Freelancers/creators/sellers — the exact audience QDay targets for programmable payments; path to mainnet is the same contract + real USDC |
| Safety, trust & controls | Least privilege (fixed amounts, expiry, refund windows), full on-chain audit trail via events |
| Ecosystem contribution | MIT, modular: `PayLink.sol` is a drop-in escrow primitive; `MockUSD8` is a reusable tUSD8 stand-in for local development |

## Architecture

```
web/index.html            static UI (ethers v6 via CDN, no build step)
  ├─ create invoice / pay / gasless pay / confirm / refund / claim
  └─ reads invoice state + events from PayLink
demo/demo.mjs             end-to-end demo: 3 flows on a local chain (ethers v6)
demo/agent.mjs            merchant's watcher agent: polls Paid invoices,
                          claims escrow after the confirm window
demo/run-local.sh         anvil (Shanghai) + demo in one command
contracts/src/PayLink.sol escrow invoice contract (Solidity 0.8.24, Shanghai)
contracts/src/MockUSD8.sol local tUSD8 stand-in: ERC20 (6dp) + EIP-2612 permit
                          + EIP-3009 authorizations (name "tUSD8", version "2")
contracts/test/PayLink.t.sol  25 Foundry tests
contracts/script/Deploy.s.sol deploy script for Aevum testnet
```

### Key design decisions (and the pitfalls they fix)

- **Amount is fixed by the invoice, never by the payer.** `pay()` cannot mark an
  invoice paid with a dust amount — the classic naive-checkout front-running bug.
- **Invoice-bound EIP-3009 nonce.** The signed nonce is
  `keccak256(abi.encode(address(this), invoiceId))`, so a signature cannot be
  replayed onto another invoice, and `receiveWithAuthorization` (not
  `transferWithAuthorization`) means only PayLink can pull the funds — no
  front-running the signature into a plain transfer.
- **No stuck funds.** Paid → Released (payer confirms / merchant claims after
  3 days) or Refunded (merchant approves / payer claims after merchant silent 2 days).
- **Shanghai EVM.** Aevum is Shanghai; no Cancun-only opcodes (no transient storage).
  `foundry.toml` pins `evm_version = "shanghai"`, solc 0.8.24.
- **Legacy transactions** on Aevum (`--legacy` in forge scripts), ~1 gwei gas.

## Network

| | |
|---|---|
| Network | QDay Aevum Testnet |
| Chain ID | `44005` |
| RPC | `https://rpc-test.qday.info` (HTTPS only, no WebSocket) |
| Explorer | https://explorer-test.qday.info |
| Gas token | tQDAY (18 decimals, ~1 gwei) |
| tUSD8 | [`0x456569838f1d43009A91ebA4263147Afd7233483`](https://explorer-test.qday.info/address/0x456569838f1d43009A91ebA4263147Afd7233483), 6 decimals, EIP-2612 + EIP-3009, domain `tUSD8` / `2` |
| EVM | Shanghai |

## Addresses

| Contract | Address | Explorer |
|---|---|---|
| PayLink (Aevum testnet) | **TBD — pending deploy** | — |
| tUSD8 (Aevum testnet) | `0x456569838f1d43009A91ebA4263147Afd7233483` | [explorer](https://explorer-test.qday.info/address/0x456569838f1d43009A91ebA4263147Afd7233483) |
| PayLink (local demo) | `0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512` | anvil, chain 31337 |
| MockUSD8 (local demo) | `0x5FbDB2315678afecb367f032d93F642f64180aa3` | anvil, chain 31337 |

> Note: the explorer's contract verifier is not working yet (per the starter kit docs).
> Until it is back, verification = this repo + the exact deployed commit + tx hashes
> below. `forge verify-contract` command is documented in `contracts/script/Deploy.s.sol`
> for when the verifier returns.

## Verification (local, reproduced 5 Des 2026)

```bash
forge build            # solc 0.8.24, Shanghai — clean
forge test             # 25 passed, 0 failed
bash demo/run-local.sh # anvil + full demo
```

Demo run (local anvil, chain 31337):

| Flow | Result | Tx |
|---|---|---|
| A — standard pay 50 tUSD8, deliver, confirm | Released to merchant, merchant 50.0 | pay `0x0ca931cf…`, confirm `0x20e2c581…` |
| B — gasless pay 25 tUSD8 (EIP-3009, payer spent 0 gas) | Paid in escrow | `0xfd45291a…` |
| C — pay 10 tUSD8, refund requested + approved | Refunded to payer | `0xa08bb9e7…` |
| Final balances | merchant 50.0 · payer 925.0 · escrow 25.0 tUSD8 | — |

Full output: `demo/last-run.json` (regenerated by each demo run).
The agent was also run live against the demo chain: it polls a Paid invoice and reports
the remaining confirm window (`259185s left before merchant claim`), claiming automatically
when the window passes.

## Run it yourself

### 1. Contracts

```bash
forge build
forge test
```

### 2. Local demo (no funds, no network)

```bash
bash demo/run-local.sh
# starts anvil --hardfork shanghai on :8545, deploys MockUSD8 + PayLink,
# runs flows A/B/C and prints tx hashes + balances
```

### 3. Watcher agent (local demo)

```bash
PAYLINK=<addr> INVOICES=<id1,id2> MERCHANT_KEY=<anvil key 0> POLL_MS=8000 node demo/agent.mjs
# polls Paid invoices; claims escrow after the 3-day confirm window
```

### 4. Web UI

Open `web/index.html` (any static host, or `npx serve web`). Set the PayLink address
via `?paylink=0x…` (Aevum) — the page defaults to the Aevum tUSD8 and chain 44005,
with a one-click network add/switch.

### 5. Deploy to Aevum testnet (when the blockers below clear)

```bash
# 1. get test tokens: web faucet faucet.qday.info (5 tQDAY) + Discord /faucet (1 tQDAY + 5 tUSD8)
# 2. import a TEST-ONLY key into a keystore (never a real key):
cast wallet import aevum-deployer --interactive
# 3. deploy (legacy txs on Aevum):
forge script contracts/script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
  --account aevum-deployer --sender <addr> --broadcast --legacy
# 4. put the printed address into web/index.html (PAYLINK) + this README, then
#    run the demo flows against it and record the tx hashes here.
```

## Blockers

1. **RPC POST blocked from this build machine.** `POST https://rpc-test.qday.info`
   returns HTTP 403 from the egress proxy (sentinel policy, rule `POST /`) — verified
   with both `curl` and Node `fetch`. GET works, and POST to other public RPCs
   (e.g. BSC) works, so this is specific to the Aevum RPC endpoint. Fork tests
   (`anvil --fork-url`) and testnet deployment both need that POST. Fix options:
   run the deploy from a machine/network without this proxy rule, or get the
   endpoint allow-listed. The contract is fully verified locally meanwhile.
2. **Faucet needs a human step.** Web faucet (faucet.qday.info) requires wallet
   connect + a bot check, and the recipient must hold ~0.0001 ETH / 1 USDT / 1 USDC
   on Ethereum mainnet. Discord faucet (`/faucet` in QDay Discord) requires
   Discord verification + the command — also human. tUSD8 for the demo payment
   only comes from the Discord faucet. Neither step was automatable from here.
3. **Explorer verification is down** (organizers' own note) — source is linked
   from the README/submission instead.

## Demo script (video, ≤3 min)

See [`DEMO_SCRIPT.md`](DEMO_SCRIPT.md) — shot-by-shot narration for the submission video.

## Submission checklist

- [x] Public GitHub repo (this repo — push before submitting)
- [x] Smart contract + verified source (this repo, exact commit to be recorded at deploy)
- [x] Simple interface (`web/index.html`) + runnable demo (`demo/demo.mjs`)
- [x] Documentation (this README)
- [ ] Live deployment on Aevum testnet + tx hashes (blocked — see above)
- [ ] Demo video ≤3 min (script ready in `DEMO_SCRIPT.md`)
- [ ] Submit on DoraHacks (needs a DoraHacks account — handled at submit time)

## Credits & licenses

- MIT licensed (see `LICENSE`).
- Built for Aevum Builder Challenge #1 (QDay / DoraHacks).
- Concepts (EIP-3009 gasless checkout shape, Aevum network details, Shanghai notes)
  learned from the **Aevum Starter Kit** (MIT, PQA Labs) — **no starter-kit code was
  copied**; `PayLink.sol` and `MockUSD8.sol` are original implementations written for
  this project. The starter kit is kept under `starter-kit/` locally as reference only
  and is excluded from the submission repo via `.gitignore`.
- Third-party deps: forge-std (MIT), ethers v6 (MIT), OpenZeppelin — not used;
  the contracts use hand-written minimal interfaces to stay dependency-free.
