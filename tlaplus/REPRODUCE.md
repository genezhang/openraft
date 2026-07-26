# Reproducing the TLA+ results

This document gives the pinned toolchain, exact commands, per-model bounds, and
expected outcomes so a reviewer can independently reproduce every result —
answering the reproducibility request in
[databendlabs/openraft#1869](https://github.com/databendlabs/openraft/discussions/1869).

**A green run validates only the modeled behaviors under the bounds below — it
is not a proof of the whole Rust implementation.** See
[`TRACEABILITY.md`](./TRACEABILITY.md) for exactly what is and isn't modeled.

---

## Toolchain (pinned)

| Component | Version used | Notes |
|---|---|---|
| TLC (`tla2tools.jar`) | `2026.07.18.145032` (rev `30cc360`) | [releases](https://github.com/tlaplus/tlaplus/releases) |
| Java | OpenJDK 21 | any JRE ≥ 11 works |
| JVM flags | `-XX:+UseParallelGC` | throughput GC for large state spaces |

Other TLC/Java versions should reproduce the same **PASS/FAIL verdicts**; exact
state counts may drift slightly between TLC releases and are not a
correctness signal.

---

## One command

```bash
export TLA_TOOLS=/path/to/tla2tools.jar   # or drop it in this dir as tla2tools.jar

./run.sh fast      # bounded gate — all models on small bounds (~1-2 min)
./run.sh full      # full README bounds (minutes to ~1 hr; see table)
./run.sh negative  # just the planted-defect test (must be violated)
./run.sh MCElectionAdv   # a single named model
```

`run.sh` exits non-zero if any positive model reports a violation, **or** if an
expected-violation model (the negative test, or std-mode vote ordering) fails to
produce its violation. It is a drop-in CI gate.

---

## Per-model bounds and expected outcomes

### Positive models — must complete with NO violation

| Model | Constants | Distinct states (full) | Runtime (full) |
|---|---|---|---|
| `MCVoteOrderingAdv` | Nodes=3, Terms={1,2}, Adv=TRUE | ~15k | seconds |
| `MCElectionAdv` | Nodes=3, MaxTerm=4, Adv=TRUE | 5,669 | seconds |
| `MCElectionStd` | Nodes=3, MaxTerm=4, Adv=FALSE | 4,799 | seconds |
| `MCMembership` | Nodes=4, MaxSteps=4 | 164,739 | seconds |
| `MCMembershipOrdered` | Nodes=4, MaxSteps=4 | 164,739 | seconds |
| `MCLogReplication` | Nodes=3, MaxTerm=3, MaxIndex=3, Adv=TRUE | 2,152,744 | minutes |
| `MCLogReplicationAE` | Nodes=3, MaxTerm=3, MaxIndex=3, Adv=TRUE | 2,158,585 | ~tens of min |

Fast-lane variants (`MCLogReplicationFast`, `MCLogReplicationAEFast`) drop to
MaxTerm=MaxIndex=2 for a sub-minute per-PR gate; they check the identical four
invariants on a smaller space.

Std/adv full-bound log-replication counts recorded during development:
`MCLogReplication` adv 3/3 = 19,297,899 states / 2,152,744 distinct; std 3/3 =
7,272,130 / 822,820. `MCLogReplicationAE` adv 3/3 = 18,766,357 / 2,158,585.

### Expected-violation models — must report their specific violation

| Model | Invariant that MUST fail | Distinct states | Why this is expected |
|---|---|---|---|
| `MCLogReplicationBroken` | `Inv_LogLidMonotonic` | 8,091 | Planted-defect negative test — proves the checker catches the log-monotonicity failure class. See [`INVARIANTS.md`](./INVARIANTS.md#negative-test). |
| `MCVoteOrderingStd` | `NoIncomparableCommittedVotes` | ~214 | Documented result: vote ordering **alone** (no quorum) cannot prevent incomparable committed votes in std mode; `MCElectionStd` (with quorums) then shows it holds. |

If either of these ever runs *clean*, that is a **failure** — the model or
invariant has lost its discriminating power.

---

## Three-part review split

Per the review suggestion, the change is separable into three independent
concerns a reviewer can evaluate in isolation:

1. **Model / spec** — the `.tla` files (protocol logic) and `.cfg` files
   (bounds). This is the substance to scrutinize.
2. **Generated artifacts** — TLC's `states/`, `*_TTrace_*`, `*.dot`, `*.out`.
   These are **not checked in** (see `.gitignore`); they are reproduced by
   running `run.sh`. Nothing to review.
3. **Documentation** — `README.md`, `TRACEABILITY.md`, `INVARIANTS.md`, this
   file, and CI config.

---

## Maintenance (the honest cost)

These specs are **hand-maintained** and do **not** auto-track the Rust code. If
a protocol handler changes (`vote_handler`, `following_handler`, the commit
path, `find_coherent`, the election restriction), the corresponding TLA+ action
must be updated by hand, or the model silently drifts out of correspondence with
the implementation and a green run becomes meaningless.

To bound that risk:

- [`TRACEABILITY.md`](./TRACEABILITY.md) pins each action to a specific function
  (grep-able anchors), so a reviewer or maintainer can check correspondence.
- CI runs the fast lane only on PRs that touch the mapped protocol files (see
  `.github/workflows/`), keeping the maintenance prompt localized to changes
  that could actually invalidate the model.
- The negative test guards against the *checker* silently going blind, which is
  a different failure mode from *model drift* and worth guarding separately.

What CI cannot do is verify the model still *faithfully reflects* the code —
that judgement is human (or, prospectively, an agent-assisted diff review). CI
verifies the model is *internally* sound and the invariants still bite; it does
not verify the map from code to model. That limitation should be stated plainly
in any merge decision.
