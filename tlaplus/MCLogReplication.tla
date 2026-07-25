---------------------------- MODULE MCLogReplication ----------------------------
EXTENDS LogReplication

\* Model configuration for log replication verification.
\* 3 nodes, MaxTerm=3, MaxIndex=3, AdvMode=TRUE.
\*
\* Running: java -cp tla2tools.jar tlc2.TLC -deadlock MCLogReplication
=============================================================================
