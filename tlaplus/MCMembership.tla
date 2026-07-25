------------------------------ MODULE MCMembership -----------------------------
EXTENDS Membership

\* Model configuration for extended joint membership verification.
\* 4 nodes, bounded to 4 transition steps.
\*
\* Config == all non-empty subsets of Nodes (15 configs)
\* Membership == all non-empty sets of Configs
\*
\* Running: java -cp tla2tools.jar tlc2.TLC -deadlock MCMembership
=============================================================================
