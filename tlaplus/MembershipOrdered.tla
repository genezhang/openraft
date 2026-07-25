--------------------------- MODULE MembershipOrdered ---------------------------
(*
  Extended Joint Membership (OpenRaft) — ORDERED variant.

  This is a higher-fidelity companion to Membership.tla. The base module models
  a joint membership as an unordered SET of configs and `find_coherent` picks an
  arbitrary config via `CHOOSE c \in m: TRUE`. The real OpenRaft type is an
  ORDERED `Vec<BTreeSet<NID>>` and `find_coherent` deliberately keeps the
  LAST config (the one most recently transitioned toward):

    fn find_coherent(&self, other: BTreeSet<NID>) -> Self {
        if self.is_coherent_with(&vec![other.clone()]) { vec![other] }
        else if let Some(last) = self.last() { vec![last.clone(), other] }
        else { vec![other] }
    }

  Here a membership is a SEQUENCE of configs. `find_coherent` picks `Last(m)`
  instead of an arbitrary config, matching the Rust exactly. We re-check the
  same four safety invariants to confirm the ordered semantics is also safe
  (i.e. the base module's arbitrary CHOOSE did not accidentally rely on picking
  a "good" config).

  References:
    - openraft/src/quorum/coherent_impl.rs  find_coherent impl (uses .last())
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

\* Set of memberships (as SETS of configs) used only for the type invariant.
MembershipSet == {m \in SUBSET Config: m # {}}

\* The set of configs appearing in an ordered membership (a sequence of configs)
ConfigsOf(m) == {m[i]: i \in 1..Len(m)}

\* =========================================================================
\* Quorum and coherence operators
\* =========================================================================

MajorityOf(S) == (Cardinality(S) \div 2) + 1

\* Is S a quorum of ordered membership m?
\* S must contain a majority of every config in m.
IsQuorum(m, S) ==
    \A c \in ConfigsOf(m): Cardinality(c \cap S) >= MajorityOf(c)

\* Two ordered memberships are coherent if they share at least one config.
\* (is_coherent_with: exists a in self, b in other with a == b)
Coherent(m1, m2) == ConfigsOf(m1) \cap ConfigsOf(m2) # {}

\* find_coherent: compute a membership coherent with both m and the uniform {g}.
\* Real Rust: if g already a config of self -> uniform <<g>>;
\*            else joint <<Last(self), g>>.
FindCoherent(m, g) ==
    IF g \in ConfigsOf(m)
    THEN << g >>
    ELSE << m[Len(m)], g >>       \* Last(m) then g  -- matches self.last()

\* =========================================================================
\* System state
\* =========================================================================

VARIABLES
    chain,       \* Sequence of committed memberships (each a Seq of Config)
    proposals,   \* Set of proposed memberships (each a Seq of Config)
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
        chain = << << c >> >>          \* chain of one uniform membership <<c>>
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
    /\ \A p \in proposals: <<p, n>> \notin supps
    /\ supps' = supps \cup {<<m, n>>}
    /\ UNCHANGED <<chain, proposals>>
    /\ step' = step + 1

\* Commit proposal m: it becomes the new active membership.
Commit(m) ==
    /\ step < MaxSteps
    /\ m \in proposals
    \* Must have quorum in both the old active and the proposal itself
    /\ IsQuorum(CurrentActive, Supporters(m))
    /\ IsQuorum(m, Supporters(m))
    /\ chain' = Append(chain, m)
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

\* Type invariant: memberships are non-empty sequences of configs (len 1 or 2
\* in this model — uniform or joint), and the set of configs is a valid
\* membership.
TypeOK ==
    /\ Len(chain) >= 1
    /\ \A i \in 1..Len(chain):
        /\ Len(chain[i]) \in 1..2
        /\ ConfigsOf(chain[i]) \in MembershipSet
    /\ \A p \in proposals:
        /\ Len(p) \in 1..2
        /\ ConfigsOf(p) \in MembershipSet
    /\ step \in 0..MaxSteps

\* 1. Chain coherence: consecutive memberships in chain are coherent
Inv_ChainCoherent ==
    \A i \in 1..(Len(chain)-1):
        Coherent(chain[i], chain[i+1])

\* 2. Each proposal is coherent with the current active membership
Inv_ActiveCoherent ==
    \A p \in proposals:
        Coherent(CurrentActive, p)

\* 3. Supporters of different proposals are disjoint
Inv_SupportersDisjoint ==
    \A p1, p2 \in proposals:
        p1 # p2 => Supporters(p1) \cap Supporters(p2) = {}

\* 4. Brain-split prevention: two incoherent proposals cannot both have quorum
\*    support in the active membership simultaneously.
Inv_NoBrainSplit ==
    \A p1, p2 \in proposals:
        p1 # p2
        /\ ~Coherent(p1, p2)
        => ~(IsQuorum(CurrentActive, Supporters(p1))
             /\ IsQuorum(CurrentActive, Supporters(p2)))

=============================================================================
