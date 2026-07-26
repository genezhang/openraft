------------------------ MODULE MCVoteOrderingAdv -------------------------
\* Model checking configuration for VoteOrdering in Advanced mode.
\* Advanced mode: LeaderId is totally ordered (term, node_id),
\* supporting multiple leaders per term.

EXTENDS VoteOrdering, Naturals

\* AllVotes is defined in VoteOrdering based on AdvMode.
\* No additional definitions needed for this model config.
=============================================================================
