------------------------- MODULE MCLogReplicationFast -------------------------
EXTENDS LogReplication

\* FAST-lane bound for CI (MaxTerm=MaxIndex=2). Same four invariants as the
\* full MCLogReplication model; smaller state space for a quick per-PR gate.
\* Running: java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplicationFast
=============================================================================
