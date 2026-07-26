------------------------------ MODULE MCMembershipOrdered -----------------------------
EXTENDS MembershipOrdered

\* Ordered-membership variant: joint config is a SEQUENCE of configs and
\* find_coherent keeps Last(m), matching openraft coherent_impl.rs .last().
\*
\* Running: java -cp tla2tools.jar tlc2.TLC -deadlock MCMembershipOrdered
=======================================================================================
