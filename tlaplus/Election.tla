--------------------------- MODULE Election ---------------------------
(*
  Election Protocol with Advanced Leader-ID (OpenRaft)

  Models the Raft leader election protocol with OpenRaft's two LeaderId
  modes.  Unlike standard Raft, the advanced mode (default) allows
  multiple leaders per term: LeaderId(term, node_id) is totally ordered,
  so a node can switch its vote from a lower-node-id candidate to a
  higher-node-id one within the same term.

  References:
    - openraft/src/vote/vote.rs              Vote type
    - openraft/src/vote/ref_vote.rs          Vote partial order
    - openraft/src/vote/leader_id_adv.rs     Advanced LeaderId
    - openraft/src/engine/handler/vote_handler/  Vote handling in engine
    - openraft/src/docs/data/vote.md
    - openraft/src/docs/data/leader_id.md
*)

EXTENDS Naturals, FiniteSets

CONSTANTS
    \* Set of node identifiers
    Nodes,
    \* Maximum term number (terms range from 0 to MaxTerm)
    MaxTerm,
    \* TRUE for advanced mode (total-ordered LeaderId),
    \* FALSE for standard mode (partial-ordered LeaderId)
    AdvMode

TermsRange == 0..MaxTerm

\* ==========================================================================
\* Data types and ordering
\* ==========================================================================

NoneId == 0

LeaderId(term, node) == [term |-> term, node |-> node]
Vote(lid, committed) == [lid |-> lid, committed |-> committed]

LID_CMP_LESS == 0
LID_CMP_EQUAL == 1
LID_CMP_GREATER == 2
LID_CMP_INCOMPARABLE == 3

LeaderIdCompare(lid1, lid2) ==
    IF AdvMode
    THEN \* Total order: (t1, n1) > (t2, n2) iff t1 > t2 OR (t1 = t2 AND n1 > n2)
        IF lid1.term > lid2.term THEN LID_CMP_GREATER
        ELSE IF lid1.term < lid2.term THEN LID_CMP_LESS
        ELSE IF lid1.node > lid2.node THEN LID_CMP_GREATER
        ELSE IF lid1.node < lid2.node THEN LID_CMP_LESS
        ELSE LID_CMP_EQUAL
    ELSE \* Partial order (standard Raft)
        IF lid1.term > lid2.term THEN LID_CMP_GREATER
        ELSE IF lid1.term < lid2.term THEN LID_CMP_LESS
        ELSE \* same term
            IF lid1.node = lid2.node THEN LID_CMP_EQUAL
            ELSE IF lid1.node = NoneId THEN LID_CMP_LESS
            ELSE IF lid2.node = NoneId THEN LID_CMP_GREATER
            ELSE LID_CMP_INCOMPARABLE

VoteCompare(v1, v2) ==
    LET lidCmp == LeaderIdCompare(v1.lid, v2.lid)
    IN
    CASE lidCmp = LID_CMP_EQUAL ->
        IF v1.committed = v2.committed THEN LID_CMP_EQUAL
        ELSE IF v1.committed THEN LID_CMP_GREATER ELSE LID_CMP_LESS
    [] lidCmp = LID_CMP_INCOMPARABLE ->
        IF v1.committed /\ ~v2.committed THEN LID_CMP_GREATER
        ELSE IF ~v1.committed /\ v2.committed THEN LID_CMP_LESS
        ELSE LID_CMP_INCOMPARABLE
    [] OTHER -> lidCmp

VoteGE(v1, v2) == VoteCompare(v1, v2) \in {LID_CMP_EQUAL, LID_CMP_GREATER}
VoteGT(v1, v2) == VoteCompare(v1, v2) = LID_CMP_GREATER
VoteIncomparable(v1, v2) == VoteCompare(v1, v2) = LID_CMP_INCOMPARABLE

\* ==========================================================================
\* System model
\* ==========================================================================

NoneVote == [lid |-> [term |-> 0, node |-> 0], committed |-> FALSE]

\* Set of all possible vote values (finite for model checking)
AllVotes ==
    IF AdvMode
    THEN [lid: [term: TermsRange, node: Nodes \cup {0}], committed: {TRUE, FALSE}]
    ELSE [lid: [term: TermsRange, node: Nodes \cup {NoneId}], committed: {TRUE, FALSE}]

Majority(n) == n \div 2 + 1
QuorumSize == Majority(Cardinality(Nodes))

VARIABLES
    vote,       \* [Node -> Vote]
    nodeState,  \* [Node -> {"Follower", "Candidate", "Leader"}]
    grants      \* set of <<grantee, grantor>> pairs

\* =========================================================================-
\* Convenience operators
\* =========================================================================-

IsVoter(n) == n \in Nodes

\* Node n's vote is for itself (it is a candidate or leader)
IsSelfVote(n) ==
    vote[n].lid.node = n /\ vote[n].lid.term \in TermsRange \ {0}

IsCandidate(n) == IsSelfVote(n) /\ ~vote[n].committed
IsLeader(n) == IsSelfVote(n) /\ vote[n].committed

\* Grant count including self-vote
GrantCount(n) == 1 + Cardinality({g \in grants: g[1] = n})
HasQuorum(n) == GrantCount(n) >= QuorumSize

\* =========================================================================-
\* Actions
\* =========================================================================-

Init ==
    /\ vote = [n \in Nodes |-> NoneVote]
    /\ nodeState = [n \in Nodes |-> "Follower"]
    /\ grants = {}

\* Type invariant
TypeOK ==
    /\ vote \in [Nodes -> AllVotes]
    /\ nodeState \in [Nodes -> {"Follower", "Candidate", "Leader"}]
    /\ grants \subseteq Nodes \times Nodes

\* Node i becomes a candidate in the next term
BecomeCandidate(i) ==
    /\ i \in Nodes
    /\ IsVoter(i)
    /\ ~IsLeader(i)
    \* Must be follower or existing candidate in a lower term
    /\ nodeState[i] \in {"Follower", "Candidate"}
    \* Increment term (must stay within max)
    /\ vote[i].lid.term < MaxTerm
    /\ LET newTerm == vote[i].lid.term + 1
       IN
       /\ vote' = [vote EXCEPT ![i] = Vote(LeaderId(newTerm, i), FALSE)]
    /\ nodeState' = [nodeState EXCEPT ![i] = "Candidate"]
    \* Clear all grants involving i (both given and received)
    /\ grants' = {g \in grants: g[1] # i /\ g[2] # i}

\* Node i grants its vote to candidate j.
\* i adopts j's vote and becomes a follower.
GrantVote(i, j) ==
    /\ i \in Nodes
    /\ j \in Nodes
    /\ i # j
    /\ IsCandidate(j)
    \* i hasn't already granted to j
    /\ <<j, i>> \notin grants
    \* j's vote >= i's vote (vote ordering check)
    /\ VoteGE(vote[j], vote[i])
    \* Grant: adopt j's vote
    /\ vote' = [vote EXCEPT ![i] = vote[j]]
    \* i becomes follower (no longer campaigning)
    /\ nodeState' = [nodeState EXCEPT ![i] = "Follower"]
    \* Clear old grants involving i, then add the new one
    /\ grants' = ({g \in grants: g[1] # i /\ g[2] # i}) \cup {<<j, i>>}

\* Candidate j wins election with quorum
WinElection(j) ==
    /\ j \in Nodes
    /\ IsCandidate(j)
    /\ HasQuorum(j)
    /\ vote' = [vote EXCEPT ![j].committed = TRUE]
    /\ nodeState' = [nodeState EXCEPT ![j] = "Leader"]
    /\ UNCHANGED grants

\* Node i discovers a higher vote from node j and becomes follower
DiscoverHigherVote(i, j) ==
    /\ i \in Nodes
    /\ j \in Nodes
    /\ i # j
    \* j's vote is strictly greater
    /\ VoteGT(vote[j], vote[i])
    /\ vote' = [vote EXCEPT ![i] = vote[j]]
    /\ nodeState' = [nodeState EXCEPT ![i] = "Follower"]
    \* Clear all grants involving i
    /\ grants' = {g \in grants: g[1] # i /\ g[2] # i}

\* Leader i steps down
StepDown(i) ==
    /\ i \in Nodes
    /\ IsLeader(i)
    /\ vote' = [vote EXCEPT ![i].committed = FALSE]
    /\ nodeState' = [nodeState EXCEPT ![i] = "Follower"]
    /\ UNCHANGED grants

\* (removed SyncState and ReceiveVote — covered by other actions)

\* Next state
Next ==
    \E i \in Nodes, j \in Nodes:
        \/ BecomeCandidate(i)
        \/ GrantVote(i, j)
        \/ WinElection(j)
        \/ DiscoverHigherVote(i, j)
        \/ StepDown(i)

\* =========================================================================-
\* Invariants
\* =========================================================================-

\* 1. Election Safety: at most one leader per committed leader-id
ElectionSafety ==
    \A i, j \in Nodes:
        (IsLeader(i) /\ IsLeader(j) /\ i # j)
        => \/ vote[i].lid.term # vote[j].lid.term
           \/ vote[i].lid.node # vote[j].lid.node

\* 2. No incomparable committed votes
NoIncomparableCommittedVotes ==
    \A i, j \in Nodes:
        (vote[i].committed /\ vote[j].committed)
        => ~VoteIncomparable(vote[i], vote[j])

\* 3. Leader/candidate consistency
LeaderConsistent ==
    \A i \in Nodes:
        IsLeader(i) => (vote[i].lid.node = i /\ vote[i].lid.term \in TermsRange \ {0})

CandidateConsistent ==
    \A i \in Nodes:
        IsCandidate(i) => (vote[i].lid.node = i /\ vote[i].lid.term \in TermsRange \ {0})

\* 4. Grant consistency: grantor's vote <= grantee's vote
GrantConsistency ==
    \A <<j, i>> \in grants:
        VoteGE(vote[j], vote[i])

\* 5. Follower consistency: if a node's vote is not for itself, it's a follower
FollowerConsistent ==
    \A i \in Nodes:
        (~IsSelfVote(i)) => nodeState[i] = "Follower"

=============================================================================
