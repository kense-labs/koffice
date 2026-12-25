---------------------------- MODULE LayoutEpoch ----------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded document layout worker epoch & cross-document isolation model:
\* - Two documents {1, 2}, monotonic epoch counter 0..MaxEpoch.
\* - In-flight layout jobs carry (doc, epoch).
\* - Late results from an older epoch or another document MUST be dropped.

CONSTANTS MaxEpoch

Docs == {1, 2}

VARIABLES
    activeDoc,      \* 1 or 2
    activeEpoch,    \* 0..MaxEpoch
    appliedDoc,     \* 0..2
    appliedEpoch,   \* 0..MaxEpoch
    pending,        \* SUBSET (Docs \X (0..MaxEpoch))
    staleApplied,   \* BOOLEAN (must stay FALSE)
    crossDocApplied \* BOOLEAN (must stay FALSE)

vars == <<activeDoc, activeEpoch, appliedDoc, appliedEpoch, pending, staleApplied, crossDocApplied>>

Init ==
    /\ activeDoc = 1
    /\ activeEpoch = 1
    /\ appliedDoc = 1
    /\ appliedEpoch = 0
    /\ pending = {<<1, 1>>}
    /\ staleApplied = FALSE
    /\ crossDocApplied = FALSE

EditDocument ==
    /\ activeEpoch < MaxEpoch
    /\ activeEpoch' = activeEpoch + 1
    /\ pending' = pending \cup {<<activeDoc, activeEpoch + 1>>}
    /\ UNCHANGED <<activeDoc, appliedDoc, appliedEpoch, staleApplied, crossDocApplied>>

SwitchDocument(d) ==
    /\ d # activeDoc
    /\ activeEpoch < MaxEpoch
    /\ activeDoc' = d
    /\ activeEpoch' = activeEpoch + 1
    /\ appliedDoc' = d
    /\ appliedEpoch' = 0
    /\ pending' = pending \cup {<<d, activeEpoch + 1>>}
    /\ UNCHANGED <<staleApplied, crossDocApplied>>

DeliverResult(job) ==
    /\ job \in pending
    /\ LET d == job[1]
           e == job[2]
       IN
       /\ pending' = pending \ {job}
       /\ IF d = activeDoc /\ e = activeEpoch
          THEN /\ appliedDoc' = d
               /\ appliedEpoch' = e
               /\ staleApplied' = (staleApplied \/ (e < appliedEpoch))
               /\ crossDocApplied' = (crossDocApplied \/ (d # activeDoc))
          ELSE /\ UNCHANGED <<appliedDoc, appliedEpoch, staleApplied, crossDocApplied>>
    /\ UNCHANGED <<activeDoc, activeEpoch>>

Quiescent ==
    /\ activeEpoch = MaxEpoch
    /\ pending = {}
    /\ UNCHANGED vars

Next ==
    \/ EditDocument
    \/ \E d \in Docs : SwitchDocument(d)
    \/ \E job \in pending : DeliverResult(job)
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ activeDoc \in Docs
    /\ activeEpoch \in 0..MaxEpoch
    /\ appliedEpoch \in 0..MaxEpoch

NoStaleApplied == ~staleApplied
NoCrossDocApplied == ~crossDocApplied
AppliedMatchesActiveDoc == appliedDoc = activeDoc
AppliedNeverAhead == appliedEpoch <= activeEpoch

=============================================================================
