--------------------------- MODULE VoteOrdering ---------------------------
(*
  Vote Ordering in OpenRaft

  Models the Vote partial order with committed tiebreaker in two modes:
  - Advanced mode (adv): LeaderId is totally ordered (term, node_id)
  - Standard mode (std): LeaderId is partially ordered (term, voted_for)

  The Vote struct is defined as (leader_id, committed) and its ordering
  is given by RefVote::partial_cmp in openraft/src/vote/ref_vote.rs.

  Reference:
    https://github.com/databendlabs/openraft/blob/main/openraft/src/vote/ref_vote.rs
    https://github.com/databendlabs/openraft/blob/main/openraft/src/docs/data/vote.md
*)

EXTENDS Naturals, FiniteSets

CONSTANTS
    \* Set of node identifiers
    Nodes,
    \* Set of term numbers (subset of natural numbers)
    Terms,
    \* TRUE for advanced mode (total-ordered LeaderId),
    \* FALSE for standard mode (partial-ordered LeaderId)
    AdvMode

\* --algorithm and --fair are optional: we write a standard TLA+ spec.

\* ==========================================================================
\* Data types
\* =========================================================================-

\* LeaderId in advanced mode: (term, node_id) with total order.
\* In standard mode: (term, voted_for) with partial order,
\* where voted_for is either a node id or None (modelled as 0).
\* We use 0 to represent None (standard Raft: no voted_for).
NoneId == 0

\* A LeaderId value
LeaderId(term, node) == [term |-> term, node |-> node]

\* A Vote value
Vote(lid, committed) == [lid |-> lid, committed |-> committed]

\* ==========================================================================
\* Ordering predicates (return TRUE if a > b, FALSE if a <= b)
\* =========================================================================-

\* LeaderId comparison: advanced mode (total order)
\* (t1, n1) > (t2, n2)  iff  t1 > t2 OR (t1 = t2 AND n1 > n2)
AdvLeaderIdGT(lid1, lid2) ==
    \/ lid1.term > lid2.term
    \/ (lid1.term = lid2.term /\ lid1.node > lid2.node)

\* LeaderId comparison: standard mode (partial order)
\* Uses voted_for where None=0
StdLeaderIdGT(lid1, lid2) ==
    IF lid1.term # lid2.term
    THEN lid1.term > lid2.term
    ELSE \* same term
        IF lid1.node = NoneId /\ lid2.node = NoneId
        THEN FALSE \* equal
        ELSE IF lid1.node # NoneId /\ lid2.node = NoneId
        THEN TRUE \* Some > None
        ELSE IF lid1.node = NoneId /\ lid2.node # NoneId
        THEN FALSE \* None < Some
        ELSE \* both are Some(node)
            IF lid1.node = lid2.node
            THEN FALSE \* equal
            ELSE \* different nodes in same term -> incomparable
                FALSE

\* Returns 0 (less), 1 (equal), 2 (greater), or 3 (incomparable).
\* We use 0-3 since TLA+ has no signed negative literals.
LID_CMP_LESS == 0
LID_CMP_EQUAL == 1
LID_CMP_GREATER == 2
LID_CMP_INCOMPARABLE == 3

\* Compare two LeaderIds. Returns -1, 0, 1, or 2.
LeaderIdCompare(lid1, lid2) ==
    IF AdvMode
    THEN \* Advanced mode: total order
        IF AdvLeaderIdGT(lid1, lid2)
        THEN LID_CMP_GREATER
        ELSE IF AdvLeaderIdGT(lid2, lid1)
        THEN LID_CMP_LESS
        ELSE LID_CMP_EQUAL
    ELSE \* Standard mode: partial order
        IF lid1.term > lid2.term
        THEN LID_CMP_GREATER
        ELSE IF lid1.term < lid2.term
        THEN LID_CMP_LESS
        ELSE \* same term
            IF lid1.node = lid2.node
            THEN LID_CMP_EQUAL
            ELSE IF lid1.node = NoneId
            THEN \* (t, None) vs (t, Some(n)) -> Less
                LID_CMP_LESS
            ELSE IF lid2.node = NoneId
            THEN \* (t, Some(n)) vs (t, None) -> Greater
                LID_CMP_GREATER
            ELSE \* (t, n1) vs (t, n2) with n1 # n2 -> incomparable
                LID_CMP_INCOMPARABLE

\* =========================================================================-
\* Vote ordering (RefVote::partial_cmp)
\* =========================================================================-

\* Compare two Votes according to RefVote::partial_cmp
\* Returns -1, 0, 1, or 2 (incomparable).
VoteCompare(v1, v2) ==
    LET lidCmp == LeaderIdCompare(v1.lid, v2.lid)
    IN
    CASE lidCmp = LID_CMP_EQUAL ->
        \* LeaderIds equal: compare committed
        IF v1.committed = v2.committed THEN LID_CMP_EQUAL
        ELSE IF v1.committed THEN LID_CMP_GREATER
        ELSE LID_CMP_LESS
    [] lidCmp = LID_CMP_INCOMPARABLE ->
        \* LeaderIds incomparable: committed tiebreaker
        IF v1.committed /\ ~v2.committed THEN LID_CMP_GREATER
        ELSE IF ~v1.committed /\ v2.committed THEN LID_CMP_LESS
        ELSE LID_CMP_INCOMPARABLE \* both committed or both non-committed
    [] OTHER -> lidCmp \* Less or Greater

\* Syntactic sugar
VoteGT(v1, v2) == VoteCompare(v1, v2) = LID_CMP_GREATER
VoteGE(v1, v2) == VoteCompare(v1, v2) \in {LID_CMP_EQUAL, LID_CMP_GREATER}
VoteIncomparable(v1, v2) == VoteCompare(v1, v2) = LID_CMP_INCOMPARABLE

\* =========================================================================-
\* The system model
\* =========================================================================-

\* A node's vote is either a Vote or None
\* We use [node |-> 0] to represent None
NoneVote == [lid |-> [term |-> 0, node |-> 0], committed |-> FALSE]

\* Maximum leader ID for a given term (used in initialisation)
MaxNodeId == CHOOSE n \in Nodes: \A m \in Nodes: n >= m
MaxTermId == CHOOSE t \in Terms: \A u \in Terms: t >= u

\* The set of all possible Votes a node can hold.
\* In adv mode: leader_id has node \in Nodes (total order).
\* In std mode: leader_id has node \in Nodes \cup {NoneId} (partial order).
AllVotes ==
    IF AdvMode
    THEN [lid: [term: Terms, node: Nodes], committed: {TRUE, FALSE}]
    ELSE [lid: [term: Terms, node: Nodes \cup {NoneId}], committed: {TRUE, FALSE}]

\* --algorithm VoteProtocol
\* We write the algorithm with standard TLA+ instead of PlusCal
\* for more precise control over the model.

VARIABLES
    \* vote[n] is the current vote of node n
    vote,

    \* committed_leaders: set of committed (term, node) pairs we've observed
    \* Used for invariant checking
    committedLeaders

\* Initialize
Init ==
    /\ vote = [n \in Nodes |-> NoneVote]
    /\ committedLeaders = {}

\* Type invariant
TypeOK ==
    /\ vote \in [Nodes -> [lid: [term: Terms \cup {0}, node: (Nodes \cup {0})], committed: BOOLEAN]]
    /\ committedLeaders \subseteq [term: Terms, node: Nodes]

\* Action: Node i receives a vote request from node j with a given Vote
\* and updates its vote if the request's vote is greater.
ReceiveVote(i, j, theirVote) ==
    /\ i \in Nodes
    /\ j \in Nodes
    /\ i # j
    \* The vote from j must be a valid Vote (term > 0, node = j or standard mode None)
    /\ theirVote.lid.term \in Terms
    /\ (AdvMode => theirVote.lid.node = j)
    /\ (~AdvMode => theirVote.lid.node \in {NoneId, j})
    \* Update if their vote is greater
    /\ VoteGT(theirVote, vote[i])
    /\ vote' = [vote EXCEPT ![i] = theirVote]
    /\ UNCHANGED committedLeaders

\* Action: Node i's vote becomes committed (it learned a quorum granted it).
\* Only valid for non-initial votes (term > 0, and in std mode node # NoneId).
CommitVote(i) ==
    /\ i \in Nodes
    \* Must have a valid leader (not the initial NoneVote)
    /\ vote[i].lid.term \in Terms
    \* In standard mode, must have voted for a specific node
    /\ (~AdvMode => vote[i].lid.node # NoneId)
    /\ ~vote[i].committed
    /\ vote' = [vote EXCEPT ![i].committed = TRUE]
    \* Track the committed leader
    /\ LET clid == vote[i].lid
        IN committedLeaders' = committedLeaders \cup {[term |-> clid.term, node |-> clid.node]}

\* Next state relation
Next ==
    \E i \in Nodes, j \in Nodes, theirVote \in AllVotes:
        \/ ReceiveVote(i, j, theirVote)
        \/ CommitVote(i)

\* =========================================================================-
\* Invariants
\* =========================================================================-

\* Invariant 1: No two incomparable committed votes exist.
\* If two nodes have committed votes, those votes must be comparable.
NoIncomparableCommittedVotes ==
    \A i, j \in Nodes:
        (vote[i].committed /\ vote[j].committed)
        => ~VoteIncomparable(vote[i], vote[j])

\* Invariant 2: Vote monotonicity.
\* A node's vote can only increase (in the Vote ordering).
\* This is enforced by the guard in ReceiveVote, but we state it explicitly.
\* (Checked as an inductive invariant.)

\* Invariant 3: If a vote is committed, no other node can have a committed
\* vote with an incomparable LeaderId.
CommittedLeaderIdConsistency ==
    \A i, j \in Nodes:
        (vote[i].committed /\ vote[j].committed)
        => \/ vote[i].lid = vote[j].lid
           \/ LeaderIdCompare(vote[i].lid, vote[j].lid) # LID_CMP_INCOMPARABLE

\* Invariant 4: Standard mode only — within the same term, at most one
\* non-None voted_for can have a committed vote.
StdSameTermSafety ==
    ~AdvMode => \A i, j \in Nodes:
        (vote[i].committed /\ vote[j].committed /\ i # j
         /\ vote[i].lid.term = vote[j].lid.term
         /\ vote[i].lid.node # NoneId
         /\ vote[j].lid.node # NoneId)
        => vote[i].lid.node = vote[j].lid.node

\* Invariant 5: Advanced mode — committed votes are totally ordered.
\* (Implied by NoIncomparableCommittedVotes in adv mode, but stated for clarity.)
AdvCommittedTotalOrder ==
    AdvMode => \A i, j \in Nodes:
        (vote[i].committed /\ vote[j].committed)
        => \/ VoteGT(vote[i], vote[j])
           \/ VoteGT(vote[j], vote[i])
           \/ vote[i] = vote[j]

\* =========================================================================-
\* Temporal Properties
\* =========================================================================-

\* Liveness: If a node has a vote, it can eventually commit it.
\* (Simple liveness: eventually something happens — for model checking we
\* use weak fairness on the actions that advance the system.)

=============================================================================
\* The MC* files will instantiate this with specific constants.
\* See MCVoteOrderingAdv.tla and MCVoteOrderingStd.tla
