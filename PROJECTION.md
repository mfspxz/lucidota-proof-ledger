# RFC 6902 Operational State Projection

Derived, compact, read-optimized projection of the proof ledger
(`ledger.jsonl`). The ledger stays append-only and authoritative; the
projection is the **live-query layer**: point lookups of claim state without
scanning the chain.

## Design

For each ledger record the builder derives one or more **JSON Patch
(RFC 6902)** operations and applies them in record order to a compact state
document. The patch sequence is the complete, auditable description of how
ledger history folds into current state; `--dump-patches` prints it.

### Record → patch derivation

| ledger record | derived ops (applied in order) |
|---|---|
| `claim` | `add /claims/<id>` → claim view `{id, subject, text, actor, first_observed_at, last_observed_at, state: "claimed", assertions: 0, verifications: 0, ...}` |
| `assertion` | `replace /claims/<id>/state`, `replace /claims/<id>/last_evidence`, `replace /claims/<id>/last_observed_at`, `replace /claims/<id>/assertions` (count+1); probe/target recorded when present |
| `verification` | `replace /claims/<id>/last_verification`, `replace /claims/<id>/verifications` (count+1), `replace /claims/<id>/last_observed_at` |

RFC 6902 has no increment op, so counters are derived as `replace` with the
computed value — the ops remain pure functions of the record plus the prior
doc. An assertion/verification naming an unknown claim first derives
`add /claims/<id>` with a `"stub": true` view so the projection is total over
the ledger (defensive; claims precede their assertions in practice).

JSON Pointer escaping per RFC 6901: `~` → `~0`, `/` → `~1`.

### State document

```json
{
  "schema": 1,
  "claims": { "<claim_id>": { ...claim view... } },
  "_meta": {
    "ledger_hash": "<hash of the last ledger record replayed>",
    "ledger_records": 50,
    "built_at": "<UTC ISO>",
    "builder": "projection.py v1"
  }
}
```

### Concurrency

- **Writers** take an exclusive `flock(2)` on `<out>.lock`, write the full doc
  to `<out>.tmp.<pid>`, `fsync`, then `rename(2)` over `<out>`. Last writer
  wins; both writes complete.
- **Readers** never lock. `rename(2)` is atomic on POSIX, so a reader either
  opens the old complete doc or the new complete doc — never a partial one.
  Torn reads are structurally impossible, and the concurrency test proves it
  empirically.

### Staleness

`_meta.ledger_hash` is the hash chain tip the projection was built from.
`check` compares it against the current ledger tip:

- equal → `current` (exit 0)
- differ → `stale` (exit 2), reports both hashes and record counts
- projection missing → exit 3

Readers that need freshness call `check` before trusting the doc.

### CLI (Python reference)

```
python3 projection.py build [--ledger L] [--out O] [--dump-patches P]
python3 projection.py check [--ledger L] [--out O]     # 0 current / 2 stale / 3 missing
```

Defaults: `--ledger ledger.jsonl`, `--out projection.json` (same dir as ledger).

### CLI (Rust port — `pl project`, SPEC-GAP-PL-009 closed 2026-10-09)

The Rust port follows the `pl` binary's house style (k=v flags, hand-rolled
parser — no clap), which deliberately diverges from Python's `--ledger/--out`:

```
pl project op=build [ledger=PATH] [out=PATH] [dump_patches=PATH]
pl project op=check [ledger=PATH] [out=PATH]
```

Defaults: `ledger=ledger.jsonl`, `out=projection.json`.

Exit-code table (pinned; Python's `stale=2` collided with `pl`'s "usage",
so the Rust port does NOT reuse it — the JSON body distinguishes the states):

| command | state | exit |
|---|---|---|
| `op=build` | success | 0 |
| `op=build` | bad JSONL line / missing ledger / write failure | 3 (stderr names file + line) |
| `op=check` | current | 0 |
| `op=check` | stale / missing / corrupt | 3 (JSON `status` field says which) |
| `op=check` | schema not understood | 4 |
| `op=<anything else>` / missing `op=` | usage | 2 |

`check` prints the same JSON report keys as Python (`status`,
`ledger_hash`, `ledger_records`, `projection_hash`, `projection_records`,
plus `projection`/`error` where applicable).

Equivalence: parsed-`Value` equality modulo `_meta.builder`
(`"pl project vX"` vs `"projection.py v1"` — must differ) and
`_meta.built_at`. Byte-identical output is not required and not asserted.

Hardening beyond the Python reference (documented, not a redesign):
- Empty ledger: Rust prints an empty tip (Python matched this behavior wave-38).
- Tail record without `"hash"`: Rust records a null tip and continues
  (Python matched this behavior wave-38 — was a `None[:12]` TypeError).
- A projection doc whose `schema` is not `1` is refused (exit 4).
- On wasm32, `pl project` fails honestly (exit 2): the projection is a
  host-side read layer requiring the filesystem and `flock(2).

## Language choice (documented reason for Python first cut)

Rust-first is the standing order, and the `pl` binary owns the ledger's
write path. This projection is a **derived read layer**: JSON Patch folding,
stdlib file locking, and CLI plumbing. Python is the ledger's reference
implementation language (`pl.py.v0`), so the first cut in Python validates
the derivation rules, state schema, and staleness semantics with the least
moving parts. The Rust port landed 2026-10-09 as a `pl project` subcommand
(`rs/src/projection.rs`, SPEC-GAP-PL-009); the Python reference stays the
spec until the campaign promotes one implementation canonical.

## Honest limits

- Full replay on every build (50 records today; fine). Incremental
  tail-replay is future work when the ledger grows.
- Projection is a cache, not evidence: it cites the ledger tip, it never
  replaces the chain. Any dispute is settled by re-reading `ledger.jsonl`.
- Cross-machine readers need the projection shipped to them; this solves
  local concurrency, not distribution.
