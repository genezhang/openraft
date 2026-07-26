# OpenRaft TLA+ Specifications

This directory contains TLA+ specifications for verifying OpenRaft's protocol
extensions beyond standard Raft.

## What these results do and do not claim

A passing TLC run here proves a **precise, bounded** statement:

> *Within the stated finite bounds, and for the behaviors modeled as in-scope,
> no reachable state violates the listed invariants.*

It does **not** prove the unbounded protocol correct, and it does **not**
automatically validate the Rust implementation. It validates the **modeled
behaviors** — which map to specific handlers in the code — and only those. In
particular, snapshots/compaction and liveness are out of scope, and the models
are **hand-maintained**: if the mapped Rust handlers change, the specs must be
updated by hand or they silently drift out of correspondence.

Companion docs (added in response to the
[#1869](https://github.com/databendlabs/openraft/discussions/1869) review):

| Doc | Answers |
|---|---|
| [`TRACEABILITY.md`](./TRACEABILITY.md) | Which Rust transition each TLA+ action maps to; what is in scope vs. deliberately out of scope (crashes, dup, reorder, restart, snapshots, liveness). |
| [`INVARIANTS.md`](./INVARIANTS.md) | Plain-English list of every checked invariant, per module, and the Raft safety property it corresponds to. |
| [`REPRODUCE.md`](./REPRODUCE.md) | Pinned TLC/Java versions, exact commands, per-model bounds, expected state counts, and the honest maintenance cost. |
| [`run.sh`](./run.sh) | One-command driver: `./run.sh fast` \| `full` \| `negative`. CI-ready. |

**Checker has teeth:** `LogReplicationBroken.tla` is a deliberately broken spec
that reintroduces one real defect; TLC *must* report an
`Inv_LogLidMonotonic` violation for it. `run.sh` scores a clean run there as a
failure. This proves the checker catches the failure class the positive results
claim to rule out. See [`INVARIANTS.md`](./INVARIANTS.md#negative-test).


## Summary

We work across **two repos** with different API surfaces:

| | `raft-rs` (TiKV) | `openraft` |
|---|---|---|
| Location | `/home/gene/raft-rs/` | `/home/gene/openraft/` |
| Core API | `RawNode` — manual `ready()`→process→`advance()` cycle | `Raft` — internal background tasks |
| TLA+ models | `ApiUsage.tla` (in `raft-rs/tlaplus/`) | VoteOrdering, Election, Membership, LogReplication (this dir) |

**What each model covers:**

| Model | Repo | What it verifies |
|-------|------|------------------|
| `VoteOrdering.tla` | openraft | LeaderId total/partial order, committed vote consistency |
| `Election.tla` | openraft | Election safety with quorum constraints (both modes) |
| `Membership.tla` | openraft | Extended joint consensus, coherent quorums |
| `LogReplication.tla` | openraft | Log matching, leader completeness, quorum consistency |
| `ApiUsage.tla` | raft-rs | `RawNode` ready/advance API sequence discipline |

**`zeta-raft`** (at `/home/gene/zeta/crates/zeta-raft/`) uses `openraft` 0.9.24. It correctly implements the required traits (`RaftLogStorage`, `RaftStateMachine`, `RaftNetwork`) and uses the async API (`Raft::new()`, `client_write()`, `append_entries()`, `vote()`, `shutdown()`). The `RawNode` API does not apply to openraft usage.

## Modules

### `VoteOrdering.tla`

Models the Vote ordering system — the foundation for OpenRaft's two leader-ID
modes:

- **Advanced mode** (default): `LeaderId(term, node_id)` with total ordering.
  Multiple leaders can co-exist in the same term. Election Safety becomes
  "at most one leader per `CommittedLeaderId`" rather than "per term."

- **Standard mode**: `LeaderId(term, voted_for: Option<NodeId>)` with partial
  ordering. Matches textbook Raft semantics.

The `Vote` struct is `(leader_id, committed)`, and its partial order
(`RefVote::partial_cmp`) uses `committed` as a tiebreaker when two
`LeaderId`s are incomparable.

**Invariants checked:**
1. `NoIncomparableCommittedVotes` — No two nodes have committed votes with
   incomparable `LeaderId`s.
2. `CommittedLeaderIdConsistency` — Committed votes with incomparable
   `LeaderId`s must not exist.
3. `StdSameTermSafety` — In std mode, at most one `voted_for` per term can
   have a committed vote.
4. `AdvCommittedTotalOrder` — In adv mode, all committed votes are
   totally ordered.

### `MCVoteOrderingAdv.tla`

Model configuration for advanced mode. Check with:

```
tlc MCVoteOrderingAdv.tla
```

### `MCVoteOrderingStd.tla`

Model configuration for standard mode. Check with:

```
tlc MCVoteOrderingStd.tla
```

## Results

### Advanced Mode (total-ordered LeaderId) — ✅ ALL SAFE

All invariants verified across 762,725 states / 15,048 distinct states:

| Invariant | Status |
|-----------|--------|
| `NoIncomparableCommittedVotes` | ✅ Pass |
| `CommittedLeaderIdConsistency` | ✅ Pass |
| `AdvCommittedTotalOrder` | ✅ Pass |

The total order on `LeaderId(term, node_id)` ensures no two committed votes can
be incomparable — a key advantage of OpenRaft's default mode.

### Standard Mode (partial-ordered LeaderId) — ❌ Needs Quorum Constraint

`NoIncomparableCommittedVotes` is violated because the Vote ordering alone
cannot prevent two nodes from independently committing votes for different
candidates in the same term (e.g., `LeaderId(1, 1)` and `LeaderId(1, 2)`).
In real Raft, this is prevented by quorum intersection: only one candidate
can win a majority in a given term.

**Implication**: The standard-mode safety depends on the quorum system, not
just the Vote ordering. This is expected and matches textbook Raft's
Election Safety property (Paper §3.6.3).

## Running

Requires [TLA+ Tools](https://github.com/tlaplus/tlaplus) (TLC model checker).

```bash
# Advanced mode (passes all invariants)
java -cp tla2tools.jar tlc2.TLC -deadlock MCVoteOrderingAdv.tla

# Standard mode (NoIncomparableCommittedVotes may fail without quorum)
java -cp tla2tools.jar tlc2.TLC -deadlock MCVoteOrderingStd.tla
```

## Election Module

### `Election.tla`

Models the full leader election protocol with quorum constraints, including:
- **BecomeCandidate**: A follower starts an election, incrementing its term
- **GrantVote**: A node grants its vote to a candidate (adopting their leader ID)
- **WinElection**: A candidate collects a quorum of grants and becomes leader
- **DiscoverHigherVote**: A node sees a higher vote and becomes follower
- **StepDown**: A leader steps down (loses quorum or sees higher term)

**Invariants checked:**
1. `ElectionSafety` — At most one leader per committed leader-id
2. `NoIncomparableCommittedVotes` — No incomparable committed votes
3. `LeaderConsistent` / `CandidateConsistent` — Nodes vote for themselves
4. `GrantConsistency` — Grantor's vote ≤ grantee's vote (grant validity)
5. `FollowerConsistent` — Non-self-voting nodes are followers

**Results — BOTH modes verified:**

| Mode | States | Distinct | Result |
|------|--------|----------|--------|
| Advanced (total order) | 65,026 | 5,669 | ✅ All invariants pass |
| Standard (partial order) | 53,635 | 4,799 | ✅ All invariants pass |

Unlike the `VoteOrdering` module (which modeled votes in isolation), the
`Election` module includes quorum constraints — so standard mode passes
`NoIncomparableCommittedVotes`.  This confirms that **quorum intersection,
not Vote ordering, is what guarantees Election Safety in standard Raft**,
while in advanced mode the total-ordered LeaderId provides an additional
safety layer.

### Running

```bash
# Advanced mode election
java -cp tla2tools.jar tlc2.TLC -deadlock MCElectionAdv

# Standard mode election
java -cp tla2tools.jar tlc2.TLC -deadlock MCElectionStd
```

## Membership Module

### `Membership.tla`

Models OpenRaft's extended joint membership change algorithm with coherent
quorum sets:

- **Config**: A non-empty set of nodes (uniform membership)
- **Membership**: A non-empty set of configs (joint membership)
- **Coherent(m1, m2)**: Two memberships share at least one config
- **FindCoherent(m, g)**: Computes a new membership coherent with both the
  current membership `m` and the target uniform config `{g}`.  If `g` is
  already a config in `m`, returns `{g}` (direct transition).  Otherwise
  returns `{c, g}` where `c` is a config from `m` (joint transition).
- **IsQuorum(m, S)**: Set `S` contains a majority of every config in `m`

**State variables:**
- `chain`: Sequence of committed memberships
- `proposals`: Set of proposed memberships awaiting commit
- `supps`: Set of `<<membership, node>>` support pairs

**Actions:**
- `Propose(g)`: Leader computes `FindCoherent(CurrentActive, g)` and adds
  the result to proposals.
- `Support(n, m)`: Node `n` supports proposal `m` (one node, one proposal).
- `Commit(m)`: Proposal `m` becomes the new active membership, flushing all
  other proposals. Requires quorum in both the old active and the proposal.

**Invariants checked:**
1. `Inv_ChainCoherent` — Consecutive committed memberships in the chain
   are always coherent (preserves old-new-intersect).
2. `Inv_ActiveCoherent` — All proposals are coherent with the current
   active membership (ensured by FindCoherent).
3. `Inv_SupportersDisjoint` — Different proposals have disjoint supporter
   sets (one-node-one-support rule).
4. `Inv_NoBrainSplit` — Two incoherent proposals cannot both have quorum
   support in the active membership simultaneously (quorum intersection
   prevents brain split).

### Running

```bash
java -cp tla2tools.jar tlc2.TLC -deadlock MCMembership
```

### Results — ✅ ALL INVARIANTS PASS

| Bound | States | Distinct | Result |
|-------|--------|----------|--------|
| `MaxSteps=4` | 477,735 | 164,739 | ✅ All pass |
| `MaxSteps=5` | 3,412,406 | 959,088 | ✅ All pass |

The model confirms the key safety properties of the extended joint membership
algorithm:

1. **find_coherent always preserves coherence** — every transition maintains
   the old-new-intersect property.

2. **Quorum intersection prevents brain split** — Even though two leaders
   can propose different memberships (e.g., `{c1, c3}` and `{c2, c4}` from
   the same `{c1, c2}`), both cannot simultaneously achieve quorum because
   any two quorums of the same config must intersect, but a node can only
   support one proposal.

3. **The chain of committed memberships is always coherent** — consecutive
   entries share at least one config, ensuring every transition is safe.

### `MembershipOrdered.tla` (ordered `.last()` variant)

`Membership.tla` models a joint membership as an unordered **set** of configs
and `find_coherent` picks an arbitrary config with `CHOOSE c \in m: TRUE`. The
real OpenRaft type is an **ordered** `Vec<BTreeSet<NID>>`, and `find_coherent`
deliberately keeps `self.last()` (`coherent_impl.rs`):

```rust
if self.is_coherent_with(&vec![other.clone()]) { vec![other] }
else if let Some(last) = self.last() { vec![last.clone(), other] }
else { vec![other] }
```

`MembershipOrdered.tla` models memberships as **sequences** of configs and has
`FindCoherent(m, g)` return `<<Last(m), g>>` — matching the Rust exactly. It
re-checks the same four invariants.

**Results — ✅ ALL INVARIANTS PASS** (Nodes={1,2,3,4}, MaxSteps=4):
477,735 states / 164,739 distinct — **identical to the base module**.

The identical state space confirms the `CHOOSE`-vs-`.last()` distinction is
**safety-irrelevant** here rather than the base module having gotten lucky:
transitioning from a uniform membership `<<c>>` toward a new target `g` yields
the joint `<<c, g>>` regardless of which config is "picked", because there is
only one config to carry forward. A coverage witness confirms the joint
(`<<Last(m), g>>`) branch is genuinely reached — e.g. active `<<{1}>>`,
propose `{2}` → proposal `<<{1},{2}>>` — so the ordered path is exercised, not
degenerate.

```bash
java -cp tla2tools.jar tlc2.TLC -deadlock MCMembershipOrdered
```

## LogReplication Module

### `LogReplication.tla`

Models log replication with OpenRaft's `CommittedLeaderId` extension:

- **Propose**: Leader appends a new entry `(LeaderId, index)` to its log
- **Replicate**: Leader replicates its entire log to a follower. Vote-first: the follower must have vote ≤ the leader's, and on accepting it **adopts the leader's vote and steps down** (mirrors the `update_vote` path run on every `AppendEntries`). This is what keeps a follower's log leader-id-monotonic.
- **AdvanceCommit**: Leader commits prefix up to index `k` where a quorum has the leader's entry at `k`; records each committed entry as `<<idx, committingLid>>`
- **Election restriction**: `GrantVote` requires the candidate's last log entry to be at least as up-to-date as the voter's, comparing `LogId = (leader_id, index)` **lexicographically** (`req.last_log_id >= my_last_log_id`, `engine_impl.rs:395`) — a higher last-leader-id wins outright, and only on an equal last-lid does the index/length decide.

**State variables:**
- `logs`: Per-node sequence of entries `[lid, idx]`
- `votes`: Per-node vote `(lid, committed)`
- `nodeState`: Per-node role (`F`/`C`/`L`)
- `grants`: Set of `<<grantee, grantor>>` pairs
- `committedEntries`: Set of committed `<<idx, committingLid>>`

**Invariants checked:**
1. `Inv_LogMatch` — If two nodes have the same entry at position `idx`, their logs are identical up to `idx`
2. `Inv_LeaderCompleteness` — Any leader with vote ≥ a committing-`lid` has log entries up to the committed index (prevents committed entry loss)
3. `Inv_QuorumConsistency` — Every committed entry has a quorum of nodes with that entry at the same index
4. `Inv_LogLidMonotonic` — Within any single node's log, entry leader-ids are non-decreasing (real OpenRaft logs are leader-id-monotonic by construction; this guards the Replicate vote-adoption fix)

> **Correction (2026-07):** An earlier version of this spec had two defects that
> happened to mask each other, so it reported "all pass" without being a valid
> proof:
> 1. `Replicate` copied the leader's log **without** adopting its vote or
>    stepping the follower down, so a node could remain a committed Leader while
>    carrying another leader's higher log and then propose an entry with its own
>    *lower* lid on top — an impossible non-monotonic log (`[T1-N2, T1-N1]`).
>    Adding `Inv_LogLidMonotonic` to the old spec failed in ~8k states.
> 2. The election restriction used a conjunction `Len(j) >= Len(i) ∧ LID_GE(jLast, iLast)`,
>    strictly **stronger** than the real lexicographic `LogId` order, suppressing
>    most reachable behaviors. The corrected model explores ~2.15M distinct
>    states (adv, MaxTerm=MaxIndex=3) vs. the old ~84k–946k.

### Results — ✅ ALL INVARIANTS PASS

Corrected spec (Replicate adopts vote + steps down; lexicographic `LogId`
election restriction; `Inv_LogLidMonotonic` added):

| Mode | MaxTerm | MaxIndex | States | Distinct | Result |
|------|---------|----------|--------|----------|--------|
| Advanced (total order) | 3 | 3 | 19,297,899 | 2,152,744 | ✅ All 4 invariants pass |
| Standard (partial order) | 3 | 3 | 7,272,130 | 822,820 | ✅ All 4 invariants pass |

The pre-correction numbers (84k–946k distinct) are not comparable: the old
election guard suppressed most reachable states, and the old `Replicate`
admitted impossible non-monotonic logs.

Key design decisions verified:
- `committedEntries` stores `<<idx, committingLid>>` — the committing leader's lid determines Leader Completeness scope (not the proposing leader's lid), preventing concurrent-leader violations in advanced mode
- `Inv_LeaderCompleteness` only requires the leader's log to extend up to `idx`; it does not require the entry's lid to match the committing lid
- `Inv_QuorumConsistency` only requires a quorum to have the same entry at the committed index; it does not require the entry's lid to match the committing lid
- The vote-first `Replicate` action (`LID_GE(votes[ldr].lid, votes[f].lid)`) makes the follower adopt the leader's vote and step down, keeping every log leader-id-monotonic (`Inv_LogLidMonotonic`)
- The election restriction compares `LogId = (leader_id, index)` lexicographically (`req.last_log_id >= my_last_log_id`), with an empty log treated as `None` (less than any `Some`)

**Full-copy replication limitation (addressed by `LogReplicationAE.tla`):**
`LogReplication.tla`'s `Replicate` is a wholesale full-log copy, so it does not
exercise partial/divergent replication or conflict truncation. The
`LogReplicationAE` module below models the real prefix-match AppendEntries and
lifts that limitation.

### Running

```bash
java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplication
```

## LogReplicationAE Module (faithful AppendEntries)

### `LogReplicationAE.tla`

A higher-fidelity variant of `LogReplication` that replaces the full-log-copy
`Replicate` with a single-entry `AppendEntry(ldr, f, idx)` action modeling
OpenRaft's `following_handler::append_entries` exactly:

1. **Vote-first**: accepting AppendEntries runs `update_vote`; the follower
   adopts the leader's (≥) vote and steps down.
2. **prev_log_id match**: the entry is accepted only if everything strictly
   before `idx` already agrees with the leader (`ensure_log_consecutive` /
   `has_log_id`).
3. **Conflict truncation**: if the follower holds a *different* entry at `idx`,
   the conflicting suffix from `idx` on is deleted before the entry is appended
   (`first_conflicting_index` + `truncate_logs`); an identical entry is an
   idempotent no-op.

This makes divergent-suffix reconciliation reachable — verified with a
coverage witness: two leaders (`T1-N1`, `T1-N2`) each propose a conflicting
entry at index 1, producing divergent logs that a later leader must reconcile
by truncation. The full-copy model can never reach such a state.

**Invariants checked:** same four as `LogReplication`
(`Inv_LogMatch`, `Inv_LeaderCompleteness`, `Inv_QuorumConsistency`,
`Inv_LogLidMonotonic`).

### Results — ✅ ALL INVARIANTS PASS

| Mode | MaxTerm | MaxIndex | States | Distinct | Result |
|------|---------|----------|--------|----------|--------|
| Advanced (total order) | 2 | 2 | 430,269 | 54,186 | ✅ All 4 pass |
| Advanced (total order) | 3 | 3 | 18,766,357 | 2,158,585 | ✅ All 4 pass |

### Running

```bash
java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplicationAE
```

## LogReplicationBroken Module (negative test — must fail)

### `LogReplicationBroken.tla`

A **deliberately broken** copy of `LogReplication.tla`, requested by the
[#1869](https://github.com/databendlabs/openraft/discussions/1869) review to
prove the checker catches the failure class it targets. It is
character-for-character identical to `LogReplication.tla` except the `Replicate`
action, which reverts to the original unsound full-copy that does **not** adopt
the leader's vote or step the follower down.

With that one defect, a committed Leader can copy a higher leader's log, keep
its leadership, and propose its own *lower* leader-id entry on top — an
impossible non-monotonic log. TLC **must** report `Inv_LogLidMonotonic` violated
(historically an 8-step counterexample within 8,091 distinct states).

`run.sh` scores this inversely: a **violation is PASS**, a clean run is FAIL.
Diff `LogReplicationBroken.tla` against `LogReplication.tla` to confirm the only
change is the body of `Replicate`.

### Running

```bash
# Expect: "Invariant Inv_LogLidMonotonic is violated." (this is the success case)
java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplicationBroken

# Or via the driver, which scores it correctly:
./run.sh negative
```



