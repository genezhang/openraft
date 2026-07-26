# Checked invariants (human-readable)

This is the plain-English list of every property TLC checks, per module, that
the [#1869](https://github.com/databendlabs/openraft/discussions/1869) review
asked for. Each entry names the invariant as it appears in the `.tla`/`.cfg`,
states what it means, and names the Raft safety property it corresponds to.

Every module also checks a `TypeOK` structural invariant (state variables stay
in their declared domains); it is a well-formedness guard, not a safety claim,
and is omitted from the tables below.

---

## `VoteOrdering.tla` — vote/leader-id ordering in isolation

| Invariant | Plain English | Corresponds to |
|---|---|---|
| `NoIncomparableCommittedVotes` | No two nodes hold *committed* votes whose leader-ids are incomparable. | Election Safety (foundation) |
| `CommittedLeaderIdConsistency` | Committed votes with incomparable leader-ids cannot coexist. | Committed-leader uniqueness |
| `AdvCommittedTotalOrder` *(adv only)* | In advanced mode, all committed votes are totally ordered. | Advanced-mode invariant |
| `StdSameTermSafety` *(std only)* | In standard mode, at most one `voted_for` per term has a committed vote. | Textbook Raft Election Safety (§3.6.3) |

> Note: in std mode `NoIncomparableCommittedVotes` is *expected to fail here*,
> because this module models votes **without** quorum intersection. That failure
> is the point — it shows vote ordering alone is insufficient in std mode, and
> `Election.tla` (which adds quorums) then shows it holds. This is documented,
> not a defect.

## `Election.tla` — full election protocol with quorums

| Invariant | Plain English | Corresponds to |
|---|---|---|
| `ElectionSafety` | At most one leader per committed leader-id. | **Election Safety** |
| `NoIncomparableCommittedVotes` | No two nodes hold incomparable committed votes. | Election Safety |
| `LeaderConsistent` | A leader's own vote points at itself. | State consistency |
| `CandidateConsistent` | A candidate's own vote points at itself. | State consistency |
| `GrantConsistency` | A grantor's vote ≤ the grantee's vote (a grant is only given upward). | Vote monotonicity |
| `FollowerConsistent` | A node not voting for itself is a follower. | Role consistency |

Both advanced and standard modes pass all six (with quorum intersection now in
the model).

## `LogReplication.tla` and `LogReplicationAE.tla` — log replication

Both modules check the **same four** invariants. `LogReplication.tla` uses a
coarse full-log-copy `Replicate`; `LogReplicationAE.tla` uses the faithful
single-entry prefix-match `AppendEntry`.

| Invariant | Plain English | Corresponds to |
|---|---|---|
| `Inv_LogMatch` | If two nodes have the same entry `(leader_id, index)` at a position, their logs are identical for the entire prefix up to that position. | **Log Matching Property** |
| `Inv_LeaderCompleteness` | Any leader whose vote ≥ a committed entry's *committing* leader-id has log entries at least up to that entry's index — a committed entry is never lost by a future leader. | **Leader Completeness** |
| `Inv_QuorumConsistency` | Every committed entry is held, at the same index, by a quorum of nodes. | **State-Machine Safety** (commit durability) |
| `Inv_LogLidMonotonic` | Within any one node's log, entry leader-ids are non-decreasing — a node never stacks a lower-leader-id entry on a higher one. | OpenRaft log-construction invariant |

`Inv_LogLidMonotonic` is the property the **negative test**
(`LogReplicationBroken.tla`) deliberately violates — see below.

## `Membership.tla` and `MembershipOrdered.tla` — joint/extended membership

Both check the **same four** invariants. `Membership.tla` models a joint
membership as an unordered set with an arbitrary `CHOOSE`; `MembershipOrdered.tla`
models it as an ordered sequence using `Last(m)`, matching `find_coherent`'s
`.last()`.

| Invariant | Plain English | Corresponds to |
|---|---|---|
| `Inv_ChainCoherent` | Consecutive committed memberships share ≥1 config. | Old-new-intersect / membership continuity |
| `Inv_ActiveCoherent` | Every proposal is coherent with the current active membership. | `find_coherent` correctness |
| `Inv_SupportersDisjoint` | Different proposals have disjoint supporter sets (one node supports one proposal). | Single-vote-per-node |
| `Inv_NoBrainSplit` | Two incoherent proposals cannot both reach quorum in the active membership. | **Brain-split prevention** (quorum intersection) |

---

## Negative test — `LogReplicationBroken.tla`

The review asked for at least one deliberately broken transition proving the
checker catches the failure class it targets.

- **What is broken:** exactly one action — `Replicate` reverts to the original
  unsound full-copy that does **not** adopt the leader's vote or step the
  follower down. Everything else is identical to `LogReplication.tla` (diff the
  two files to confirm).
- **Expected result:** `Inv_LogLidMonotonic` **is violated**, with a ~10-step
  counterexample, within ~8,091 distinct states.
- **How it's scored:** `run.sh` treats a violation here as **PASS** (the checker
  has teeth) and a clean run as **FAIL** (the checker or invariant has gone
  blind). CI runs it as a must-fail gate.

The counterexample TLC produces is the exact real-world defect this guards
against: leader `T1-N2` proposes an entry, replicates it to node 1 (itself
leader `T1-N1`), which — because the broken action let it keep leadership —
then proposes its own lower-leader-id entry on top, yielding the impossible log
`[T1-N2, T1-N1]`.
