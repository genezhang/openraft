------ MODULE MCLogReplicationAEFast ------
EXTENDS LogReplicationAE
\* FAST-lane bound for CI (MaxTerm=MaxIndex=2). Same four invariants as the
\* full MCLogReplicationAE model; smaller state space for a quick per-PR gate.
===========================================
