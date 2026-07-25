------------------------------ MODULE Membership ------------------------------
(*
  Extended Joint Membership (OpenRaft)

  Models OpenRaft's extended joint consensus algorithm with coherent quorum
  sets and the find_coherent algorithm.

  Key concepts:
  - A Config is a set of nodes (uniform membership)
  - A Membership is a set of configs (joint membership)
  - Two memberships are Coherent iff they share at least one config
  - find_coherent computes a membership coherent with both the current and
    the target
  - A proposal commits when accepted by a quorum in both the old active
    membership and the proposal itself

  Safety properties:
  - Chain coherence: consecutive memberships in the committed chain are coherent
  - Brain-split prevention: two incoherent proposals cannot both achieve
    quorum support in the active membership (quorum intersection property)

  References:
    - openraft/src/quorum/coherent_impl.rs  find_coherent impl
    - openraft/src/quorum/quorum_set.rs     QuorumSet trait
    - openraft/src/docs/data/extended-membership.md
*)

EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS
    Nodes,       \* Set of node IDs
    MaxSteps     \* Bound on number of transition steps

\* =========================================================================
\* Data types
\* =========================================================================

\* A config is a non-empty subset of nodes
Config == {c \in SUBSET Nodes: c # {}}

\* A membership is a non-empty set of configs (joint configuration)
Membership == {m \in SUBSET Config: m # {}}

\* =========================================================================
\* Quorum and coherence operators
\* =========================================================================

MajorityOf(S) == (Cardinality(S) \div 2) + 1

\* Is S a quorum of membership m?
\* S must contain a majority of every config in m
IsQuorum(m, S) ==
    \A c \in m: Cardinality(c \cap S) >= MajorityOf(c)

\* Two memberships are coherent if they share at least one config
Coherent(m1, m2) == m1 \cap m2 # {}

\* find_coherent: compute a membership coherent with both m and {g}
\* This models openraft/src/quorum/coherent_impl.rs:
\*   fn find_coherent(&self, other: BTreeSet<NID>) -> Self
FindCoherent(m, g) ==
    IF g \in m
    THEN {g}
    ELSE LET c == CHOOSE c \in m: TRUE
         IN {c, g}

\* =========================================================================
\* System state
\* =========================================================================

VARIABLES
    chain,       \* Sequence of committed memberships
    proposals,   \* Set of proposed memberships awaiting commit
    supps,       \* Set of <<membership, node>> support pairs
    step         \* Step counter

vars == <<chain, proposals, supps, step>>

\* Helper: nodes that support a given proposal m
Supporters(m) == {n \in Nodes: <<m, n>> \in supps}

CurrentActive == chain[Len(chain)]

\* =========================================================================
\* Actions
\* =========================================================================

Init ==
    /\ \E c \in Config:
        chain = << {c} >>
    /\ proposals = {}
    /\ supps = {}
    /\ step = 0

\* A leader proposes a transition from active toward target config g
Propose(g) ==
    /\ step < MaxSteps
    /\ LET m == FindCoherent(CurrentActive, g)
       IN
       /\ m \notin proposals
       /\ proposals' = proposals \cup {m}
       /\ UNCHANGED <<chain, supps>>
    /\ step' = step + 1

\* Node n supports proposal m (one node supports at most one proposal)
Support(n, m) ==
    /\ step < MaxSteps
    /\ m \in proposals
    /\ n \in Nodes
    /\ <<m, n>> \notin supps
    \* A node can support at most one proposal at a time
    /\ \A p \in proposals: <<p, n>> \notin supps
    /\ supps' = supps \cup {<<m, n>>}
    /\ UNCHANGED <<chain, proposals>>
    /\ step' = step + 1

\* Commit proposal m: it becomes the new active membership.
\* Flushes all other proposals (they become stale).
Commit(m) ==
    /\ step < MaxSteps
    /\ m \in proposals
    \* Must have quorum in both the old active and the proposal itself
    /\ IsQuorum(CurrentActive, Supporters(m))
    /\ IsQuorum(m, Supporters(m))
    /\ chain' = Append(chain, m)
    \* Flush all proposals and supporters on commit
    /\ proposals' = {}
    /\ supps' = {}
    /\ step' = step + 1

\* Next-state relation
Next ==
    \/ \E g \in Config: Propose(g)
    \/ \E n \in Nodes, m \in proposals: Support(n, m)
    \/ \E m \in proposals: Commit(m)

Spec == Init /\ [][Next]_vars

\* =========================================================================
\* Invariants
\* =========================================================================

\* Type invariant
TypeOK ==
    /\ chain \in Seq(Membership)
    /\ Len(chain) >= 1
    /\ proposals \subseteq Membership
    /\ supps \subseteq (Membership \times Nodes)
    /\ step \in 0..MaxSteps

\* 1. Chain coherence: consecutive memberships in chain are coherent
\*    (Each transition preserves old-new-intersect)
Inv_ChainCoherent ==
    \A i \in 1..(Len(chain)-1):
        Coherent(chain[i], chain[i+1])

\* 2. Each proposal is coherent with the current active membership
Inv_ActiveCoherent ==
    \A p \in proposals:
        Coherent(CurrentActive, p)

\* 3. Supporters of different proposals are disjoint
\*    (enforces one-node-one-support rule)
Inv_SupportersDisjoint ==
    \A p1, p2 \in proposals:
        p1 # p2 => Supporters(p1) \cap Supporters(p2) = {}

\* 4. Brain-split prevention:
\*    Two incoherent proposals cannot both have quorum support
\*    in the active membership simultaneously.
\*    This follows from quorum intersection: any two quorums of the
\*    same config must intersect, but a node can only support one
\*    proposal, making simultaneous quorum for incoherent proposals
\*    impossible.
Inv_NoBrainSplit ==
    \A p1, p2 \in proposals:
        p1 # p2
        /\ ~Coherent(p1, p2)
        => ~(IsQuorum(CurrentActive, Supporters(p1))
             /\ IsQuorum(CurrentActive, Supporters(p2)))

=============================================================================
