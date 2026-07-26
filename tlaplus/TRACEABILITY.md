# Traceability: TLA+ actions → OpenRaft implementation

This document answers the review question in
[databendlabs/openraft#1869](https://github.com/databendlabs/openraft/discussions/1869):
*which Rust state transitions map to each TLA+ action, and which behaviors are
in scope versus deliberately out of scope.*

All line numbers are against the fork branch these specs were checked on. Treat
them as anchors — grep for the named function if a line has drifted.

---

## 1. What the models abstract

These specs model the **protocol-level state machine**, not the async runtime.
Each TLA+ action is one *logical* transition of the OpenRaft `Engine` — the
deterministic core that decides what to persist and which messages to send. The
`Engine` is intentionally the right abstraction boundary: it is already a pure
state machine in the Rust code (input command → state mutation + output
commands), with the network and storage pushed out to traits.

A TLA+ "action fires" corresponds to: *the Engine received the triggering
input and ran the handler to completion.* Message transport, task scheduling,
and I/O ordering below that line are abstracted away (see §3 for the
consequences).

---

## 2. Action → code map

### Vote / election (`VoteOrdering.tla`, `Election.tla`, `LogReplication*.tla`)

| TLA+ action | OpenRaft code | Notes |
|---|---|---|
| `BecomeCandidate(i)` | `VoteHandler::become_leader` / candidate term bump; `internal_server_state` → Candidate | Increments term, votes for self, resets grants. |
| `GrantVote(i, j)` | `VoteHandler::update_vote` → `vote_handler/mod.rs:115` (`vote.as_ref_vote() >= self.state.vote_ref().as_ref_vote()`), gated by the log-completeness check `handle_vote_request` → `engine_impl.rs:395` (`req.last_log_id.as_ref() >= self.state.last_log_id()`) | The election restriction is a **lexicographic `LogId` compare** because `LogId` derives `Ord` as `(leader_id, index)` — `log_id/mod.rs:56`. Grantor adopts grantee's vote and steps down. |
| `WinElection(j)` | `VoteHandler` marks the vote committed once a quorum of grants is observed; `become_leader` finalizes | Sets `committed = true` on the vote. |
| `DiscoverHigherVote(i,j)` | `update_vote` reject-then-adopt path when `input_vote > my_vote` (`vote_handler/mod.rs:106`–`115`) | Any node seeing a strictly greater vote adopts it and reverts to follower. |
| `StepDown(i)` | Leader relinquishes committed leadership (`internal_server_state` → follower) | Models loss of leadership; committed flag cleared. |

**Vote ordering primitives** (`LID_CMP`, `Vote` compare):

| TLA+ | OpenRaft code |
|---|---|
| `LID_CMP` in `AdvMode` (total order on `(term, node)`) | `leader_id_adv.rs:15` — `#[derive(PartialOrd, Ord)]` on `(term, node_id)` |
| `LID_CMP` in std mode (partial order, `None` low, distinct nodes incomparable) | `leader_id_std.rs:36` — hand-written `PartialOrd` on `(term, Option<node_id>)` |
| `Vote` compare with `committed` tiebreak | `ref_vote.rs:40` — `partial_cmp`: on equal leader-id, compare `committed` |

### Log replication (`LogReplication.tla`, `LogReplicationAE.tla`)

| TLA+ action | OpenRaft code | Notes |
|---|---|---|
| `Propose(ldr)` | `Engine::leader_append_entries` → appends `(leader_id, index)` to local log | Leader stamps each entry with its own committed leader-id. |
| `Replicate(ldr, f)` *(LogReplication.tla)* | Coarse abstraction of `ReplicationCore` + `FollowingHandler::append_entries` (`following_handler/mod.rs:69`) as a single full-log-copy step | Vote-first: follower must have vote ≤ leader's, adopts leader's vote and steps down (the `update_vote` run on every AppendEntries). **Full-copy is a deliberate over-approximation** — see `AppendEntry` for the faithful version. |
| `AppendEntry(ldr, f, idx)` *(LogReplicationAE.tla)* | Faithful `FollowingHandler::append_entries` (`following_handler/mod.rs:69`): prev-log-id match → `first_conflicting_index` (`:88`) → `truncate_logs` (`:94`) → append suffix | Single-entry, prefix-match, conflict-truncation. Models divergent-suffix reconciliation the full-copy step cannot reach. |
| `AdvanceCommit(ldr)` | `Engine` commit path (`docs/protocol/commit.md`): entry proposed by current leader replicated to a quorum becomes committed | Records `<<idx, committingLeaderId>>`. The **committing** leader-id (not the proposing one) scopes Leader Completeness. |

### Membership (`Membership.tla`, `MembershipOrdered.tla`)

| TLA+ action | OpenRaft code | Notes |
|---|---|---|
| `FindCoherent(m, g)` | `coherent_impl.rs:31` `find_coherent`: `if is_coherent_with([g]) { [g] } else if let Some(last) = self.last() { [last, g] } else { [g] }` | `Membership.tla` uses `CHOOSE` (arbitrary config); `MembershipOrdered.tla` uses `Last(m)` matching `.last()` at `coherent_impl.rs:34`. Both give identical state spaces (proof the `CHOOSE` was not load-bearing). |
| `IsQuorum(m, S)` | `QuorumSet::is_quorum` — majority of **every** config in the joint membership | Coherent joint-quorum semantics. |
| `Coherent(m1, m2)` | `coherent_impl.rs:15` `is_coherent_with`: configs share ≥1 element | Old-new-intersect. |
| `Propose` / `Support` / `Commit` | Membership-change proposal → replication → commit lifecycle | One-node-one-support models a follower persisting a single membership at a time. |

---

## 3. In scope vs. out of scope

The reviewer specifically asked whether crashes, message duplication,
reordering, delays, and restarts are modeled. Explicit answer:

### Modeled (in scope)

- **Concurrent leaders in the same term** (advanced mode) — the whole reason
  for the `CommittedLeaderId` extension. Multiple nodes can hold committed
  votes in one term; safety rests on the total order, not term uniqueness.
- **Divergent logs and conflict truncation** — `LogReplicationAE.tla` reaches
  states where two leaders proposed conflicting entries at the same index and a
  later leader reconciles by truncating (verified via coverage witness).
- **Election restriction / log-completeness voting** — lexicographic `LogId`
  compare, including empty-log (`None`) cases.
- **Vote adoption + step-down on AppendEntries** — the vote-first protocol.
- **Joint / extended membership transitions** — coherent quorum sets,
  brain-split prevention, ordered `.last()` semantics.
- **Message loss / delay, implicitly** — because actions fire
  nondeterministically and enabling conditions are re-checked against current
  state, "a message never arrives" and "a message arrives arbitrarily late" are
  both already in the reachable behavior set. There is no fairness assumption
  forcing any message to be delivered.

### NOT modeled (out of scope — and why)

| Behavior | Why omitted | Safety impact |
|---|---|---|
| **Explicit message duplication** | Actions are idempotent on state: re-firing `AppendEntry` with an already-present entry is a no-op guard (`~(Len(logs[f]) >= idx /\ logs[f][idx] = logs[ldr][idx])`), and `GrantVote` is guarded by `<<j,i>> \notin grants`. Re-delivery cannot produce a state a single delivery could not. | None expected — but this is an **argument**, not a checked property. A dedicated duplication model is future work. |
| **Message reordering across channels** | The Engine consumes one input at a time; per-action enabling conditions capture "any admissible input in any order." Cross-node ordering is already free. Intra-node FIFO from a single replication stream is assumed (matches `ReplicationCore`'s ordered stream). | Low risk; the FIFO assumption is real in the code. |
| **Node crash / restart / recovery** | State is **persistent-by-construction**: `votes` and `logs` are never reset except by protocol actions. A crash that loses only volatile state and reloads persisted `(vote, log)` lands on a state already reachable, because we never model volatile-only state that a restart would drop. | Low risk **given** the storage contract (vote + log durably persisted before ack). That contract is a *storage-implementer obligation*, not something these specs verify. |
| **Snapshot install / log compaction** | Not modeled at all. Snapshots replace a log prefix with an installed state; the specs only model the log-suffix protocol. | **Genuine gap.** Snapshot-related safety is unverified here. Flagged as future work. |
| **Timers / real-time / liveness** | Only **safety** invariants are checked. No `WF`/`SF` fairness, no timing. We do not claim the cluster makes progress — only that it never violates safety. | By design. Liveness is explicitly *not* claimed. |
| **Byzantine faults** | Standard Raft threat model: crash-stop, not Byzantine. | By design. |

---

## 4. Bounds and symmetry

All results are **bounded** model-checks, not unbounded proofs. Concrete bounds
per model are in [`REPRODUCE.md`](./REPRODUCE.md). No symmetry reduction is
currently applied (node IDs are not declared `SYMMETRICAL`), so the reported
state counts are the full, un-reduced spaces — conservative but slower.
Applying symmetry over `Nodes` is a possible future optimization; it would
shrink counts without changing which violations are reachable.

---

## 5. What a green run does and does not prove

A passing run proves: *within the stated bounds, and for the behaviors listed
as in-scope above, no reachable state violates the listed invariants.* It does
**not** prove the unbounded protocol correct, does not cover snapshots or
liveness, and — critically — does not automatically track the Rust code. If a
handler changes, the corresponding action here must be updated by hand or the
model silently drifts out of correspondence. See
[`REPRODUCE.md`](./REPRODUCE.md) §"Maintenance" for the honest cost of keeping
these in sync.
