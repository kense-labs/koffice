---------------------------- MODULE SessionLock ----------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded MCP / Native Office session lifecycle + live collaboration replica exclusivity:
\* - Two session IDs (1, 2) targeting the same OOXML document.
\* - A live collaboration replica may be active or inactive on that document.
\* - Invariants:
\*   1. Never two distinct mutable sessions open concurrently while a live replica exists.
\*   2. Closing a dirty session without explicit discard never succeeds.
\*   3. Mutating a read-only session is always refused.
\*   4. Saving clears dirty state only when the session is open and mutable.

CONSTANTS Sessions

VARIABLES
    liveReplica,    \* BOOLEAN
    sessState,      \* [Sessions -> {"closed", "open_rw", "open_ro"}]
    sessDirty,      \* [Sessions -> BOOLEAN]
    violation       \* BOOLEAN (must stay FALSE)

vars == <<liveReplica, sessState, sessDirty, violation>>

OpenRwCount == Cardinality({s \in Sessions : sessState[s] = "open_rw"})

Init ==
    /\ liveReplica = FALSE
    /\ sessState = [s \in Sessions |-> "closed"]
    /\ sessDirty = [s \in Sessions |-> FALSE]
    /\ violation = FALSE

StartReplica ==
    /\ ~liveReplica
    /\ OpenRwCount = 0
    /\ liveReplica' = TRUE
    /\ UNCHANGED <<sessState, sessDirty, violation>>

StopReplica ==
    /\ liveReplica
    /\ liveReplica' = FALSE
    /\ UNCHANGED <<sessState, sessDirty, violation>>

OpenSession(s, ro) ==
    /\ sessState[s] = "closed"
    /\ (~liveReplica \/ ro)
    /\ (ro \/ OpenRwCount = 0)
    /\ sessState' = [sessState EXCEPT ![s] = IF ro THEN "open_ro" ELSE "open_rw"]
    /\ sessDirty' = [sessDirty EXCEPT ![s] = FALSE]
    /\ violation' = (violation \/ (~ro /\ liveReplica))
    /\ UNCHANGED <<liveReplica>>

MutateSession(s) ==
    /\ sessState[s] = "open_rw"
    /\ sessDirty' = [sessDirty EXCEPT ![s] = TRUE]
    /\ UNCHANGED <<liveReplica, sessState, violation>>

SaveSession(s) ==
    /\ sessState[s] = "open_rw"
    /\ sessDirty[s]
    /\ sessDirty' = [sessDirty EXCEPT ![s] = FALSE]
    /\ UNCHANGED <<liveReplica, sessState, violation>>

CloseSession(s, discard) ==
    /\ sessState[s] # "closed"
    /\ (~sessDirty[s] \/ discard)
    /\ sessState' = [sessState EXCEPT ![s] = "closed"]
    /\ sessDirty' = [sessDirty EXCEPT ![s] = FALSE]
    /\ violation' = (violation \/ (sessDirty[s] /\ ~discard))
    /\ UNCHANGED <<liveReplica>>

Next ==
    \/ StartReplica
    \/ StopReplica
    \/ \E s \in Sessions : \E ro \in BOOLEAN : OpenSession(s, ro)
    \/ \E s \in Sessions : MutateSession(s)
    \/ \E s \in Sessions : SaveSession(s)
    \/ \E s \in Sessions : \E d \in BOOLEAN : CloseSession(s, d)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ liveReplica \in BOOLEAN
    /\ \A s \in Sessions : sessState[s] \in {"closed", "open_rw", "open_ro"}
    /\ \A s \in Sessions : sessDirty[s] \in BOOLEAN

NoViolation == ~violation
ReplicaMutex == liveReplica => (OpenRwCount = 0)
SingleWriter == OpenRwCount <= 1
ReadOnlyNeverDirty == \A s \in Sessions : (sessState[s] = "open_ro") => ~sessDirty[s]

=============================================================================
