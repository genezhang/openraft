------------------------- MODULE MCLogReplicationBroken -------------------------
EXTENDS LogReplicationBroken

\* NEGATIVE TEST harness. This model is EXPECTED TO FAIL: the deliberately
\* broken Replicate action (full-copy without vote adoption) admits a
\* non-monotonic log, so Inv_LogLidMonotonic is violated.
\*
\* Running: java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplicationBroken
\* Expect: "Invariant Inv_LogLidMonotonic is violated." (this is SUCCESS here)
=============================================================================
