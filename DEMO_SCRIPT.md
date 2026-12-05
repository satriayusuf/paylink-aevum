# PayLink — demo video script (≤3 menit)

Target: juri DoraHacks Aevum Builder Challenge #1. Bahasa: Inggris (subtitle ID opsional).
Rekam layar + narasi. Semua langkah bisa diulang persis seperti di bawah.

## 0:00–0:15 — Masalah (15 dtk)

> "Freelancers who take stablecoin payments have a trust problem. Pay first and the
> seller can vanish. Work first and the buyer can ghost you. PayLink fixes that with
> one link: the buyer pays, the money sits in escrow, and it only releases when the
> buyer confirms delivery — or the timeout does it for them."

Tampilkan: judul + diagram alur (dari README).

## 0:15–0:45 — Buat invoice (30 dtk)

1. Buka `web/index.html`, connect wallet (Aevum testnet, chain 44005).
2. Isi: payee = wallet sendiri, 50 tUSD8, 7 hari, memo "Logo design".
3. Klik **Buat invoice** → tunjukkan invoice ID + link bayar `?invoice=0x…`.
4. Narasi: "One link. Share it anywhere — chat, email, an invoice PDF."

## 0:45–1:30 — Bayar: standar + gasless (45 dtk)

1. Buka link sebagai pembeli. Klik **Approve + Bayar** → tunjukkan escrow 50 tUSD8,
   status Paid.
2. Invoice kedua: klik **Bayar gasless** → wallet minta tanda tangan EIP-3009
   (bukan transaksi) → relayer submit → Paid. Narasi: "The buyer spent zero gas.
   The signature is bound to this invoice, so it can't be replayed anywhere else."
3. Tunjukkan di explorer: 2 tx + event `Paid`.

## 1:30–2:15 — Escrow: deliver, konfirmasi, refund (45 dtk)

1. Merchant klik **Tandai delivered**.
2. Pembeli klik **Konfirmasi terima** → dana lepas ke merchant (saldo +50 tUSD8).
3. Invoice ketiga: bayar → **Minta refund** → merchant **Setujui refund** → dana
   kembali ke pembeli. Narasi: "If the work never arrives, the buyer opens a refund.
   If the merchant goes silent for two days, the buyer claims it. If the buyer goes
   silent for three days, the merchant claims it. Nobody's money ever gets stuck."

## 2:15–2:45 — Agen (30 dtk)

1. Terminal: `node demo/agent.mjs` sedang polling invoice Paid.
2. Tunjukkan log: "Paid, waiting for payer confirmation (259185s left…)".
3. Narasi: "A merchant's agent enforces the escrow policy on its own — this is the
   agentic payment primitive QDay is built for."

## 2:45–3:00 — Penutup (15 dtk)

> "PayLink: one link, escrowed stablecoin payments, gasless for the buyer, on Aevum
> testnet. Contract, UI, demo and docs are all open source — links in the submission."

Tampilkan: repo URL + alamat kontrak Aevum + 3 tx hash.

## Shot list (cek sebelum rekam)

- [ ] Anvil/demo lokal sudah jalan (`bash demo/run-local.sh`) ATAU kontrak sudah di Aevum testnet
- [ ] Faucet tQDAY + tUSD8 sudah diklaim (Discord `/faucet`)
- [ ] `web/index.html` PAYLINK diisi alamat Aevum
- [ ] Rekam 1080p, narasi jelas, jangan lebih dari 3:00
