// Demo end-to-end PayLink on a local chain (anvil).
// Usage:
//   1. Terminal 1: anvil --hardfork shanghai   (or: bash demo/run-local.sh)
//   2. Terminal 2: node demo/demo.mjs
// Uses anvil's well-known test accounts ONLY. Never use real keys here.
import { ethers } from "ethers";
import { readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const __dirname = dirname(fileURLToPath(import.meta.url));
const root = join(__dirname, "..");

const RPC_URL = process.env.RPC_URL || "http://127.0.0.1:8545";
const provider = new ethers.JsonRpcProvider(RPC_URL);

// anvil default accounts, derived from the well-known test mnemonic (local only)
const MNEMONIC = "test test test test test test test test test test test junk";
const MERCHANT = new ethers.NonceManager(ethers.HDNodeWallet.fromPhrase(MNEMONIC, "", "m/44'/60'/0'/0/0").connect(provider));
const PAYER = new ethers.NonceManager(ethers.HDNodeWallet.fromPhrase(MNEMONIC, "", "m/44'/60'/0'/0/1").connect(provider));
const RELAYER = new ethers.NonceManager(ethers.HDNodeWallet.fromPhrase(MNEMONIC, "", "m/44'/60'/0'/0/2").connect(provider));

const MERCHANT_ADDR = await MERCHANT.getAddress();
const PAYER_ADDR = await PAYER.getAddress();
const RELAYER_ADDR = await RELAYER.getAddress();

function loadArtifact(name) {
  const p = join(root, "contracts/out", `${name}.sol`, `${name}.json`);
  const j = JSON.parse(readFileSync(p, "utf8"));
  return { abi: j.abi, bytecode: j.bytecode.object };
}

const fmt = (v) => ethers.formatUnits(v, 6); // tUSD8 has 6 decimals
const log = (...a) => console.log(...a);
const txLine = (label, tx) => log(`  ${label}: ${tx.hash}`);

async function main() {
  const net = await provider.getNetwork();
  log(`== PayLink demo ==\nchain: ${net.name} (id ${net.chainId})  rpc: ${RPC_URL}`);
  log(`merchant: ${MERCHANT_ADDR}\npayer:    ${PAYER_ADDR}\nrelayer:  ${RELAYER_ADDR}\n`);

  // --- deploy ---
  const mock = loadArtifact("MockUSD8");
  const link = loadArtifact("PayLink");
  const token = await new ethers.ContractFactory(mock.abi, mock.bytecode, MERCHANT).deploy();
  await token.waitForDeployment();
  const tokenAddr = await token.getAddress();
  log(`MockUSD8 deployed: ${tokenAddr}`);

  const paylink = await new ethers.ContractFactory(link.abi, link.bytecode, MERCHANT).deploy(tokenAddr);
  await paylink.waitForDeployment();
  const paylinkAddr = await paylink.getAddress();
  log(`PayLink deployed:  ${paylinkAddr}`);

  // fund the payer with 1,000 tUSD8
  let tx = await token.mint(PAYER_ADDR, 1_000_000_000n);
  await tx.wait();
  log(`minted 1000 tUSD8 to payer (tx ${tx.hash})\n`);

  const summary = { chainId: Number(net.chainId), token: tokenAddr, paylink: paylinkAddr, flows: {} };

  // ---------- FLOW A: standard pay + confirm ----------
  log("--- FLOW A: standard pay, merchant delivers, payer confirms ---");
  const deadlineA = Math.floor(Date.now() / 1000) + 86400;
  tx = await paylink.connect(MERCHANT).createInvoice(MERCHANT_ADDR, 50_000_000n, deadlineA, "Logo design — 50 tUSD8");
  const rcA = await tx.wait();
  const invoiceA = rcA.logs.map((l) => { try { return paylink.interface.parseLog(l); } catch { return null; } }).find((e) => e?.name === "InvoiceCreated").args.invoiceId;
  log(`  invoice A: ${invoiceA}`);
  txLine("create", tx);

  tx = await token.connect(PAYER).approve(paylinkAddr, 50_000_000n);
  await tx.wait();
  tx = await paylink.connect(PAYER).pay(invoiceA);
  await tx.wait();
  txLine("pay (approve + pay)", tx);
  log(`  escrow balance: ${fmt(await token.balanceOf(paylinkAddr))} tUSD8`);

  tx = await paylink.connect(MERCHANT).markDelivered(invoiceA);
  await tx.wait();
  txLine("markDelivered", tx);

  tx = await paylink.connect(PAYER).confirmReceipt(invoiceA);
  await tx.wait();
  txLine("confirmReceipt", tx);
  log(`  merchant balance: ${fmt(await token.balanceOf(MERCHANT_ADDR))} tUSD8 (was 0)`);
  summary.flows.standard = { invoice: invoiceA, amount: "50 tUSD8", result: "Released to merchant" };

  // ---------- FLOW B: gasless pay (EIP-3009) ----------
  log("\n--- FLOW B: gasless pay — payer only signs, relayer submits ---");
  const deadlineB = Math.floor(Date.now() / 1000) + 86400;
  tx = await paylink.connect(MERCHANT).createInvoice(MERCHANT_ADDR, 25_000_000n, deadlineB, "Invoice copywriting — 25 tUSD8");
  const rcB = await tx.wait();
  const invoiceB = rcB.logs.map((l) => { try { return paylink.interface.parseLog(l); } catch { return null; } }).find((e) => e?.name === "InvoiceCreated").args.invoiceId;
  log(`  invoice B: ${invoiceB}`);

  const nonceB = await paylink.authorizationNonce(invoiceB);
  const now = Math.floor(Date.now() / 1000);
  const domain = { name: "tUSD8", version: "2", chainId: net.chainId, verifyingContract: tokenAddr };
  const types = {
    ReceiveWithAuthorization: [
      { name: "from", type: "address" },
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
      { name: "validAfter", type: "uint256" },
      { name: "validBefore", type: "uint256" },
      { name: "nonce", type: "bytes32" },
    ],
  };
  const value = { from: PAYER_ADDR, to: paylinkAddr, value: 25_000_000n, validAfter: 0, validBefore: now + 3600, nonce: nonceB };
  const sig = await PAYER.signTypedData(domain, types, value);
  const { v, r, s } = ethers.Signature.from(sig);
  log(`  payer signed EIP-3009 authorization (no gas spent by payer)`);

  tx = await paylink.connect(RELAYER).payWithAuthorization(invoiceB, PAYER_ADDR, 0, now + 3600, v, r, s);
  await tx.wait();
  txLine("payWithAuthorization (relayer submits)", tx);
  const invB = await paylink.getInvoice(invoiceB);
  log(`  invoice B status: ${["None", "Open", "Paid", "Released", "Refunded", "Expired", "Cancelled"][invB.status]} — escrow holds ${fmt(await token.balanceOf(paylinkAddr))} tUSD8`);
  summary.flows.gasless = { invoice: invoiceB, amount: "25 tUSD8", result: "Paid in escrow via EIP-3009, payer spent 0 gas" };

  // ---------- FLOW C: refund ----------
  log("\n--- FLOW C: payer requests refund, merchant approves ---");
  const deadlineC = Math.floor(Date.now() / 1000) + 86400;
  tx = await paylink.connect(MERCHANT).createInvoice(MERCHANT_ADDR, 10_000_000n, deadlineC, "Consultation — 10 tUSD8");
  const rcC = await tx.wait();
  const invoiceC = rcC.logs.map((l) => { try { return paylink.interface.parseLog(l); } catch { return null; } }).find((e) => e?.name === "InvoiceCreated").args.invoiceId;
  tx = await token.connect(PAYER).approve(paylinkAddr, 10_000_000n);
  await tx.wait();
  tx = await paylink.connect(PAYER).pay(invoiceC);
  await tx.wait();
  const payerBefore = await token.balanceOf(PAYER_ADDR);
  tx = await paylink.connect(PAYER).requestRefund(invoiceC);
  await tx.wait();
  txLine("requestRefund", tx);
  tx = await paylink.connect(MERCHANT).approveRefund(invoiceC);
  await tx.wait();
  txLine("approveRefund", tx);
  log(`  payer refunded: ${fmt((await token.balanceOf(PAYER_ADDR)) - payerBefore)} tUSD8`);
  summary.flows.refund = { invoice: invoiceC, amount: "10 tUSD8", result: "Refunded to payer" };

  log(`\n== DONE ==\nfinal balances — merchant ${fmt(await token.balanceOf(MERCHANT_ADDR))} | payer ${fmt(await token.balanceOf(PAYER_ADDR))} | escrow ${fmt(await token.balanceOf(paylinkAddr))} tUSD8`);
  writeFileSync(join(__dirname, "last-run.json"), JSON.stringify(summary, null, 2));
  log(`summary written to demo/last-run.json`);
}

main().catch((e) => { console.error(e); process.exit(1); });
