---------------------------- MODULE LogReplicationAE ----------------------------
(*
  Log Replication with CommittedLeaderId (OpenRaft)

  Models Raft log replication with OpenRaft's CommittedLeaderId.
  - Log entries identified by (LeaderId, index)
  - Leader appends entries, replicates to followers
  - Commit via quorum, tracked as set of (index, committingLeaderId)
  - Leader completeness: higher-vote leaders inherit lower-vote leaders' entries
  - Log matching: same (LeaderId, index) at a position ⇒ identical prefix

  References:
    - openraft/src/docs/protocol/commit.md
    - openraft/src/raft_state/io_state.rs
*)

EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS
    Nodes,          \* Set of node IDs
    MaxTerm,        \* Maximum term (0..MaxTerm)
    MaxIndex,       \* Maximum log index for bounded checking
    AdvMode         \* TRUE for total-ordered LeaderId

\* =========================================================================
\* Types and ordering
\* =========================================================================

TermsRange == 0..MaxTerm
IndexRange == 1..MaxIndex
NoneId == 0
NoneLeader == [term |-> 0, node |-> 0]

LeaderId(term, node) == [term |-> term, node |-> node]

LID_LESS == 0
LID_EQUAL == 1
LID_GREATER == 2
LID_INCOMP == 3

LID_CMP(l1, l2) ==
    IF AdvMode
    THEN IF l1.term > l2.term THEN LID_GREATER
         ELSE IF l1.term < l2.term THEN LID_LESS
         ELSE IF l1.node > l2.node THEN LID_GREATER
         ELSE IF l1.node < l2.node THEN LID_LESS
         ELSE LID_EQUAL
    ELSE IF l1.term > l2.term THEN LID_GREATER
         ELSE IF l1.term < l2.term THEN LID_LESS
         ELSE IF l1.node = NoneId THEN LID_LESS
         ELSE IF l2.node = NoneId THEN LID_GREATER
         ELSE IF l1.node = l2.node THEN LID_EQUAL
         ELSE LID_INCOMP

LID_GE(l1, l2) == LID_CMP(l1, l2) \in {LID_EQUAL, LID_GREATER}
LID_GT(l1, l2) == LID_CMP(l1, l2) = LID_GREATER

Entry(lid, idx) == [lid |-> lid, idx |-> idx]

Majority(n) == n \div 2 + 1
QuorumSize == Majority(Cardinality(Nodes))

\* =========================================================================
\* State variables
\* =========================================================================

VARIABLES
    logs,               \* [Node -> Seq([lid, idx])]
    votes,              \* [Node -> Vote]
    nodeState,          \* [Node -> {"F", "C", "L"}]
    grants,             \* Grant pairs
    committedEntries    \* Set of <<idx, committingLid>> committed entries

vars == <<logs, votes, nodeState, grants, committedEntries>>

\* =========================================================================
\* Helpers
\* =========================================================================

IsLeader(n) ==
    votes[n].lid.node = n /\ votes[n].lid.term > 0 /\ votes[n].committed

IsCandidate(n) ==
    votes[n].lid.node = n /\ votes[n].lid.term > 0 /\ ~votes[n].committed

\* Quorum of nodes has ldr's entry at idx
QuorumHasEntry(ldr, idx) ==
    Cardinality({n \in Nodes:
        Len(logs[n]) >= idx
        /\ logs[n][idx] = logs[ldr][idx]}) >= QuorumSize

\* =========================================================================
\* Actions
\* =========================================================================

Init ==
    /\ logs = [n \in Nodes |-> << >>]
    /\ votes = [n \in Nodes |-> [lid |-> NoneLeader, committed |-> FALSE]]
    /\ nodeState = [n \in Nodes |-> "F"]
    /\ grants = {}
    /\ committedEntries = {}

\* =========================================================================
\* Election actions
\* =========================================================================

BecomeCandidate(i) ==
    /\ i \in Nodes
    /\ ~IsLeader(i)
    /\ nodeState[i] \in {"F", "C"}
    /\ votes[i].lid.term < MaxTerm
    /\ LET newTerm == votes[i].lid.term + 1 IN
       votes' = [votes EXCEPT ![i] = [lid |-> LeaderId(newTerm, i), committed |-> FALSE]]
    /\ nodeState' = [nodeState EXCEPT ![i] = "C"]
    /\ grants' = {g \in grants: g[1] # i /\ g[2] # i}
    /\ UNCHANGED <<logs, committedEntries>>

GrantVote(i, j) ==
    /\ i \in Nodes /\ j \in Nodes /\ i # j
    /\ IsCandidate(j)
    /\ <<j, i>> \notin grants
    /\ LID_GE(votes[j].lid, votes[i].lid)
    \* Election restriction: j must be at least as up-to-date as i.
    \* Real OpenRaft compares LogId = (leader_id, index) LEXICOGRAPHICALLY:
    \*   req.last_log_id >= my_last_log_id   (engine/engine_impl.rs:395),
    \* since LogId derives Ord as (leader_id, index) (log_id/mod.rs). An empty
    \* log is None, and None < Some(..). So a higher last-leader-id wins
    \* outright; only on EQUAL last-lid does length (index) decide.
    /\ LET iLen == Len(logs[i])
           jLen == Len(logs[j])
       IN IF iLen = 0 THEN TRUE            \* my_last_log_id = None; anything >= None
          ELSE IF jLen = 0 THEN FALSE      \* candidate None < my Some(..)
          ELSE LET jLast == logs[j][jLen]
                   iLast == logs[i][iLen]
               IN \/ LID_GT(jLast.lid, iLast.lid)
                  \/ (LID_CMP(jLast.lid, iLast.lid) = LID_EQUAL /\ jLen >= iLen)
    /\ votes' = [votes EXCEPT ![i] = votes[j]]
    /\ nodeState' = [nodeState EXCEPT ![i] = "F"]
    /\ grants' = ({g \in grants: g[1] # i /\ g[2] # i}) \cup {<<j, i>>}
    /\ UNCHANGED <<logs, committedEntries>>

WinElection(j) ==
    /\ j \in Nodes /\ IsCandidate(j)
    /\ 1 + Cardinality({g \in grants: g[1] = j}) >= QuorumSize
    /\ votes' = [votes EXCEPT ![j].committed = TRUE]
    /\ nodeState' = [nodeState EXCEPT ![j] = "L"]
    /\ UNCHANGED <<logs, grants, committedEntries>>

DiscoverHigherVote(i, j) ==
    /\ i \in Nodes /\ j \in Nodes /\ i # j
    /\ LID_GT(votes[j].lid, votes[i].lid)
    /\ votes' = [votes EXCEPT ![i] = votes[j]]
    /\ nodeState' = [nodeState EXCEPT ![i] = "F"]
    /\ grants' = {g \in grants: g[1] # i /\ g[2] # i}
    /\ UNCHANGED <<logs, committedEntries>>

StepDown(i) ==
    /\ i \in Nodes /\ IsLeader(i)
    /\ votes' = [votes EXCEPT ![i].committed = FALSE]
    /\ nodeState' = [nodeState EXCEPT ![i] = "F"]
    /\ UNCHANGED <<logs, grants, committedEntries>>

\* =========================================================================
\* Log replication actions
\* =========================================================================

Propose(ldr) ==
    /\ ldr \in Nodes /\ IsLeader(ldr)
    /\ Len(logs[ldr]) < MaxIndex
    /\ LET newIdx == Len(logs[ldr]) + 1 IN
       logs' = [logs EXCEPT ![ldr] = Append(logs[ldr], Entry(votes[ldr].lid, newIdx))]
    /\ UNCHANGED <<votes, nodeState, grants, committedEntries>>

\* Follower f accepts ONE AppendEntries entry at index `idx` from leader ldr.
\*
\* This is the faithful model of OpenRaft's following_handler::append_entries:
\*   1. Vote-first: accepting AppendEntries runs update_vote; the follower
\*      adopts the leader's (>=) vote and steps down.
\*   2. prev_log_id match: the entry at idx-1 (if any) must already match the
\*      leader's log at idx-1 (ensure_log_consecutive / has_log_id).
\*   3. Conflict truncation: if the follower already has a DIFFERENT entry at
\*      idx, the conflicting suffix from idx on is deleted before appending
\*      (first_conflicting_index + truncate_logs). If the follower already has
\*      the SAME entry at idx, this is an idempotent no-op on the log.
\*
\* Unlike the wholesale full-log copy in LogReplication.tla, this exercises
\* partial replication, divergent-suffix reconciliation, and conflict
\* truncation. See docs/protocol/commit.md.
AppendEntry(ldr, f, idx) ==
    /\ ldr \in Nodes /\ f \in Nodes /\ ldr # f
    /\ IsLeader(ldr)
    /\ LID_GE(votes[ldr].lid, votes[f].lid)
    /\ idx \in 1..Len(logs[ldr])
    \* prev_log_id match: everything strictly before idx already agrees.
    /\ idx - 1 <= Len(logs[f])
    /\ \A p \in 1..(idx-1): logs[f][p] = logs[ldr][p]
    \* The follower does not already have this exact entry (otherwise no-op).
    /\ ~(Len(logs[f]) >= idx /\ logs[f][idx] = logs[ldr][idx])
    \* Truncate any conflicting suffix at idx.. and append the leader's entry.
    /\ logs' = [logs EXCEPT ![f] =
                  SubSeq(logs[ldr], 1, idx)]
    \* Follower adopts the leader's vote and ceases to be leader/candidate.
    /\ votes' = [votes EXCEPT ![f] = votes[ldr]]
    /\ nodeState' = [nodeState EXCEPT ![f] = "F"]
    /\ grants' = {g \in grants: g[1] # f /\ g[2] # f}
    /\ UNCHANGED committedEntries

\* Leader commits entries replicated to a quorum.
\* Adds entries up to k with the committing leader's lid.
AdvanceCommit(ldr) ==
    /\ ldr \in Nodes /\ IsLeader(ldr)
    /\ \E k \in 1..Len(logs[ldr]):
        \* A quorum has ldr's entry at k
        /\ QuorumHasEntry(ldr, k)
        \* Entry at k was proposed by ldr
        /\ logs[ldr][k].lid = votes[ldr].lid
        \* Add all entries 1..k with committing leader's lid
        /\ committedEntries' =
            committedEntries \cup {<<i, votes[ldr].lid>> : i \in 1..k}
    /\ UNCHANGED <<logs, votes, nodeState, grants>>

\* =========================================================================
\* Next-state
\* =========================================================================

Next ==
    \/ \E i, j \in Nodes:
        \/ BecomeCandidate(i)
        \/ GrantVote(i, j)
        \/ WinElection(j)
        \/ DiscoverHigherVote(i, j)
        \/ StepDown(i)
    \/ \E ldr, f \in Nodes:
        \/ Propose(ldr)
        \/ AdvanceCommit(ldr)
    \/ \E ldr, f \in Nodes, idx \in IndexRange:
        AppendEntry(ldr, f, idx)

Spec == Init /\ [][Next]_vars

\* =========================================================================
\* Invariants
\* =========================================================================

TypeOK ==
    /\ logs \in [Nodes -> Seq([lid: [term: TermsRange, node: Nodes \cup {NoneId}], idx: IndexRange])]
    /\ votes \in [Nodes -> [lid: [term: TermsRange, node: Nodes \cup {NoneId}], committed: BOOLEAN]]
    /\ nodeState \in [Nodes -> {"F", "C", "L"}]
    /\ grants \subseteq Nodes \times Nodes
    /\ committedEntries \subseteq (IndexRange \times [term: TermsRange, node: Nodes \cup {NoneId}])

\* ===================================================================
\* Invariant 1: Log Matching
\* ===================================================================

Inv_LogMatch ==
    \A i, j \in Nodes:
        \A idx \in 1..(IF Len(logs[i]) < Len(logs[j]) THEN Len(logs[i]) ELSE Len(logs[j])):
            (logs[i][idx].lid = logs[j][idx].lid
             /\ logs[i][idx].idx = logs[j][idx].idx)
            => \A k \in 1..idx: logs[i][k] = logs[j][k]

\* ===================================================================
\* Invariant 2: Leader Completeness
\* ===================================================================
\*
\* For any committed entry at index idx (committed by committingLid),
\* any leader with vote >= committingLid must have entries up to idx.

Inv_LeaderCompleteness ==
    \A ldr \in Nodes:
        IsLeader(ldr)
        => \A <<idx, committingLid>> \in committedEntries:
            LID_GE(votes[ldr].lid, committingLid)
            => Len(logs[ldr]) >= idx

\* ===================================================================
\* Invariant 3: Quorum Consistency
\* ===================================================================
\*
\* For every committed entry, a quorum of nodes has the same entry
\* at that index.

Inv_QuorumConsistency ==
    \A <<idx, lid>> \in committedEntries:
        \E ref \in Nodes:
            Len(logs[ref]) >= idx
            /\ Cardinality({n \in Nodes:
                Len(logs[n]) >= idx
                /\ logs[n][idx] = logs[ref][idx]}) >= QuorumSize

\* ===================================================================
\* Invariant 4: Log Leader-Id Monotonicity
\* ===================================================================
\*
\* Within any single node's log, entry leader-ids are non-decreasing.
\* Real OpenRaft guarantees this by construction: a node adopts a leader's
\* vote (>= its own) when accepting that leader's AppendEntries, so it can
\* never stack an entry with a lower leader-id on top of a higher one. This
\* invariant guards the Replicate vote-adoption fix; without it the model
\* admits impossible non-monotonic logs (e.g. [T1-N2, T1-N1]).

Inv_LogLidMonotonic ==
    \A n \in Nodes:
        \A a, b \in 1..Len(logs[n]):
            a < b => LID_GE(logs[n][b].lid, logs[n][a].lid)

=============================================================================
