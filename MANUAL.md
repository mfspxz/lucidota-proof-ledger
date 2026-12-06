**proof-ledger — Manual**

Version: 1.0.0
Updated: 2026-11-24
Changelog: → 9
Content: CC0 1.0. Code samples: MIT.

This manual covers the proof-ledger system at `~/workspace/proof-ledger`: the `pl` evidence protocol CLI, the `lucidota-receipt/1` envelope, and the Ed25519 work-signing tool (`wsign`). When this manual and the code disagree, the code wins; see → 1.6.

# 1 Overview

The proof ledger records claims about work in three states — implemented, deployed, behaviorally proven — each established by a check, never declared by a worker. A claim is UNKNOWN until each state carries evidence. Doctrine: → 2. Signing: → 5.

## 1.1 What the proof ledger is

An append-only evidence ledger (`ledger.jsonl` in the tree) plus the `pl` CLI (Rust package `pl` 0.1.0 in `rs/`, edition 2024). The CLI opens claims, attaches evidence, re-runs probes, audits the chain, wraps receipt envelopes, creates verifiable proof bundles, and signs work products. The `pl` entry point in the tree root dispatches to the built binary.

## 1.2 What it is not

It is not a status tracker. The CLI's own banner says so: "Evidence protocol, not a status tracker." A green state without a probe or evidence record is not a state the system will certify; see → 2.2.

## 1.3 Layout

| Path | What it is |
|---|---|
| `~/workspace/proof-ledger/pl` | The CLI entry point used by every command in this manual |
| `~/workspace/proof-ledger/rs/` | Rust source: `main.rs`, `ledger.rs`, `model.rs`, `probe.rs`, `envelope.rs`, `bundle.rs`, `wsign.rs`, `canon.rs`, `audit.rs`, `projection.rs`, `organelle.rs`, `time.rs` |
| `~/workspace/proof-ledger/ledger.jsonl` | The append-only proof ledger (104 lines at authoring) |
| `~/workspace/proof-ledger/signatures/manifest.jsonl` | The wsign signature manifest (13,860 lines at authoring) |
| `~/workspace/proof-ledger/WSIG_PUBKEY` | The published wsign public key |
| `~/workspace/proof-ledger/README.md` | The protocol summary this manual expands |
| `~/workspace/proof-ledger/RECEIPT-ENVELOPE.md` | The `lucidota-receipt/1` envelope specification |
| `~/workspace/proof-ledger/KEY-CUSTODY.md` | Key custody record |

## 1.4 Exit codes

`pl` exit codes: 0 success or verified, 1 verification failed, 2 usage, 3 integrity failure, 4 schema or evidence failure, 5 probe execution error. Scripts gate on these codes, not on output text.

## 1.5 The three states

Every claim carries three independent states: `implemented`, `deployed`, and `proven`. "Shipped" means all three are green. Each state is established separately by `pl mark` with evidence (→ 3.2).

## 1.6 Where the truth lives

Precedence: `rs/src/` over this manual, `ledger.jsonl` over recollected claim states, and a fresh `pl verify` run over any stored verdict (→ 3.3).

# 2 Doctrine

Source truth is not runtime truth. The system's whole design follows from keeping those apart.

## 2.1 Evidence, not declaration

No state is declared by a worker; each is established by a check. `pl mark` requires an evidence argument, and the `proven` state should carry a `probe` shell command so any operator (or cron) can re-verify behaviourally.

## 2.2 Probe contracts

The semantics audit requires probe contracts on proven assertions: no verification without assertion, no stale verification, no duplicate claim identity. A proven claim without a re-runnable probe is an audit failure (→ 6.1).

## 2.3 Ternary standing

A state is green, failed, or UNKNOWN. Absence of evidence is UNKNOWN, never a pass. This matches the estate's ternary epistemics: proven, disproven, or unknown.

# 3 Claims

Claims are the unit of the ledger. Open one, mark its states as evidence arrives, verify it whenever standing matters.

## 3.1 Open a claim

`pl claim id=<id> subject=<subject> text=<text>` opens a claim. The id is the claim's stable identity; duplicate claim identity is a semantics violation (→ 2.2).

## 3.2 Mark a state

`pl mark id=<id> state=implemented|deployed|proven evidence=<evidence> [probe=<command>]` attaches evidence to one state. Attach the probe at the same time as the proven mark whenever one exists.

## 3.3 Status and verify

`pl status [id=<id>]` reports trinary standing per state. `pl verify id=<id>` re-runs the proven probe now and appends a PASS or FAIL record. Verification is a new ledger record, not an edit of the old one.

## 3.4 History

`pl history` and `pl inspect` read the claim record back. `pl export` and `pl project` produce the machine-readable views; the projection rules live in `PROJECTION.md` in the tree.

# 4 Probes

A probe is a typed, re-runnable check. There is no default shell: every probe declares its kind.

## 4.1 Probe kinds

`command` (argv, no shell), `http` (method, URL, expected status and body), `shell` (explicitly labelled), `file` (path plus optional sha256 and minimum size), `unixsocket` (connect, send, expect), and `contract` (JSON document dotted-path field assertions).

## 4.2 Probe failure

A probe that cannot execute exits 5 (→ 1.4), distinct from a probe that executes and fails verification (exit 1). The distinction matters: an execution error is an infrastructure fact, not evidence about the claim.

# 5 Work signing (wsign)

Every work product gets Ed25519-signed. Signing is part of done: unsigned work is unfinished work.

## 5.1 Sign

`pl wsign op=sign file=<path> desc=<what>` creates a detached `.sig` beside the file and appends a row to `signatures/manifest.jsonl` (timestamp, key id, sha256 of the artifact, signature, description).

## 5.2 Verify

`pl wsign op=verify file=<path>` verifies the detached signature against the artifact's current bytes. Any edit after signing fails verification; the fix is to re-sign and say so.

## 5.3 Keys

The signing private key lives at `~/workspace/keys/WSIG_KEY` (mode 600; the path is documented, the value never appears in chat, logs, or git). The public key is published at `~/workspace/proof-ledger/WSIG_PUBKEY` so anyone can verify. Long-term custody is the owner's decision, recorded open in `KEY-CUSTODY.md`. The wsign key is separate from the envelope authority key; see → 6.2.

# 6 Envelopes and bundles

Receipts travel in one envelope format and one bundle format. Never invent a second envelope.

## 6.1 Receipt envelopes

`pl envelope op=wrap|verify` handles `lucidota-receipt/1` envelopes (specification: `RECEIPT-ENVELOPE.md`). Every state transition in the estate gets a receipt in this envelope.

## 6.2 Proof bundles

`pl bundle op=create id=<id> out=<path>` creates a reproducible proof bundle (`lucidota-proof-bundle/1`): chain prefix plus manifest plus bundle hash. `pl bundle op=verify file=<path>` re-verifies a bundle from scratch.

## 6.3 Audits

`pl audit --integrity|--semantics|--evidence|--full` runs deterministic audits. Integrity checks the chain; semantics enforces the lifecycle in → 2.2; evidence requires probe contracts on proven assertions; `--full` runs all three.

## 6.4 Repair

`pl repair` amputates a crash-torn tail only. Mid-file corruption is refused. The amputation itself is appended as a `repair` record, so repair is part of the chain, not an edit to it.

## 6.5 Checkpoints

`pl checkpoint` records a chain checkpoint. Checkpoints anchor bundle prefixes (→ 6.2) and audit ranges (→ 6.3).

# 7 Operations

Daily operation is three habits: mark with evidence, verify before reporting, sign before calling anything done.

## 7.1 Verify before recording

Run the actual check, read its output and exit code (→ 1.4), and only then mark, sign, or report. A claim recorded from memory is UNKNOWN wearing a costume (→ 2.3).

## 7.2 Troubleshooting

Exit 3 means chain integrity failed: stop, preserve the file, and use → 6.4 only if the damage is a torn tail. Exit 4 means schema or evidence failure: the record or its evidence does not meet the contract in → 2.2. A wsign verify failure after an edit is expected behaviour, handled in → 5.2.

# 8 Security

The signing key is the trust root for work products, and the envelope authority key is the trust root for receipts. They are different keys with different custody.

## 8.1 Secret freeze

Keys are never rotated independently and never appear in chat, files outside their custody paths, or git. The custody record is `KEY-CUSTODY.md` (→ 1.3).

## 8.2 Separation of keys

wsign (Ed25519, → 5.3) signs work products. The envelope authority key signs receipts (→ 6.1) and is untouched by wsign operations.

# 9 Changelog

## 9.1 1.0.0 — 2026-11-24

First manual. Authored from `README.md`, `RECEIPT-ENVELOPE.md`, the `pl` CLI help, and the `rs/` source layout in → 1.3. Records exit codes, probe kinds, and the signing protocol as built.
