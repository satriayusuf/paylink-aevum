// PayLink agent: watches escrowed invoices and releases them when the rules allow.
// This is the "agentic payment primitive" in the demo: a merchant's agent that
// enforces the escrow policy without the merchant babysitting the chain.
//
// What it does, every POLL_MS:
//   - reads a list of invoice ids (INVOICES, comma-separated) from PayLink
//   - if Paid and now > paidAt + CONFIRM_WINDOW (3 days) -> claimAfterTimeout()
//   - if Paid, refund requested, and now > refundRequestedAt + REFUND_WINDOW (2 days)
//     -> nothing: the refund claim belongs to the payer, the agent only logs it
//   - otherwise logs the current state and waits
//
// Usage (local anvil demo):
//   PAYLINK=<addr> INVOICES=<id1,id2> MERCHANT_KEY=<anvil key 0> node demo/agent.mjs
// On Aevum testnet set RPC_URL=https://rpc-test.qday.info and a real test key.
// Never use a mainnet key or a key that holds real funds.
import { ethers } from "ethers";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const __dirname = dirname(fileURLToPath(import.meta.url));
const root = join(__dirname, "..");

const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8545";
const PAYLINK = process.env.PAYLINK;
const INVOICES = (process.env.INVOICES || "").split(",").filter(Boolean);
const MERCHANT_KEY = process.env.MERCHANT_KEY;
const POLL_MS = Number(process.env.POLL_MS || 10_000);

if (!PAYLINK || !INVOICES.length || !MERCHANT_KEY) {
  console.error("usage: PAYLINK=<addr> INVOICES=<id1,id2> MERCHANT_KEY=<key> node demo/agent.mjs");
  process.exit(1);
}

const STATUS = ["None", "Open", "Paid", "Released", "Refunded", "Expired", "Cancelled"];
const provider = new ethers.JsonRpcProvider(RPC_URL);
const merchant = new ethers.NonceManager(new ethers.Wallet(MERCHANT_KEY, provider));
const { abi } = JSON.parse(readFileSync(join(root, "contracts/out/PayLink.sol/PayLink.json"), "utf8"));
const paylink = new ethers.Contract(PAYLINK, abi, merchant);

const CONFIRM_WINDOW = 3 * 24 * 3600;
const REFUND_WINDOW = 2 * 24 * 3600;

async function tick() {
  const now = Math.floor(Date.now() / 1000);
  for (const id of INVOICES) {
    try {
      const inv = await paylink.getInvoice(id);
      const status = STATUS[Number(inv.status)];
      if (status === "Paid") {
        const paidAt = Number(inv.paidAt);
        if (inv.refundRequested) {
          const left = Number(inv.refundRequestedAt) + REFUND_WINDOW - now;
          console.log(`[${new Date().toISOString()}] ${id.slice(0, 10)}… Paid + refund requested — payer may claim in ${Math.max(0, left)}s; agent takes no action (refund belongs to the payer).`);
        } else if (now > paidAt + CONFIRM_WINDOW) {
          console.log(`[${new Date().toISOString()}] ${id.slice(0, 10)}… confirm window passed — claiming escrow for merchant…`);
          const tx = await paylink.claimAfterTimeout(id);
          await tx.wait();
          console.log(`  claimed: ${tx.hash}`);
        } else {
          console.log(`[${new Date().toISOString()}] ${id.slice(0, 10)}… Paid, waiting for payer confirmation (${paidAt + CONFIRM_WINDOW - now}s left before merchant claim).`);
        }
      } else {
        console.log(`[${new Date().toISOString()}] ${id.slice(0, 10)}… status ${status} — nothing to do.`);
      }
    } catch (e) {
      console.log(`[${new Date().toISOString()}] ${id.slice(0, 10)}… error: ${e.shortMessage || e.message}`);
    }
  }
}

console.log(`PayLink agent watching ${INVOICES.length} invoice(s) on ${PAYLINK} as ${await merchant.getAddress()} (poll ${POLL_MS}ms)`);
await tick();
setInterval(tick, POLL_MS);
