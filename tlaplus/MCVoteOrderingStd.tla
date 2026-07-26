------------------------ MODULE MCVoteOrderingStd -------------------------
\* Model checking configuration for VoteOrdering in Standard mode.
\* Standard mode: LeaderId is partially ordered (term, voted_for),
\* at most one leader per term.

EXTENDS VoteOrdering, Naturals

\* AllVotes is defined in VoteOrdering based on AdvMode.
\* No additional definitions needed for this model config.
=============================================================================
