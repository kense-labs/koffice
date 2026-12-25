---------------------------- MODULE FormulaSpill ----------------------------
EXTENDS Naturals, TLC

\* Bounded Dynamic Array Spill (#SPILL!) Safety Model:
\* - Origin cell holds a 2-row dynamic array formula (e.g., SEQUENCE(2, 1)).
\* - Target spill cell may be occupied by a user value (userOccupied = TRUE).
\* - Recalculation MUST NEVER overwrite a user-occupied cell; it emits "SPILL".
\* - Clearing the obstruction and recalculating restores "OK" and populates spill.

CONSTANTS MaxOps

VARIABLES
    userOccupied,     \* BOOLEAN: target cell holds user data
    spillPopulated,   \* BOOLEAN: target cell holds formula spill child
    originStatus,     \* "DIRTY" | "OK" | "SPILL"
    userOverwritten,  \* BOOLEAN (must stay FALSE)
    ops               \* 0..MaxOps

vars == <<userOccupied, spillPopulated, originStatus, userOverwritten, ops>>

Init ==
    /\ userOccupied \in BOOLEAN
    /\ spillPopulated = FALSE
    /\ originStatus = "DIRTY"
    /\ userOverwritten = FALSE
    /\ ops = 0

UserWriteTarget ==
    /\ ops < MaxOps
    /\ ~userOccupied
    /\ userOccupied' = TRUE
    /\ spillPopulated' = FALSE
    /\ originStatus' = "DIRTY"
    /\ ops' = ops + 1
    /\ UNCHANGED userOverwritten

UserClearTarget ==
    /\ ops < MaxOps
    /\ userOccupied
    /\ userOccupied' = FALSE
    /\ originStatus' = "DIRTY"
    /\ ops' = ops + 1
    /\ UNCHANGED <<spillPopulated, userOverwritten>>

RecalculateOrigin ==
    /\ originStatus = "DIRTY"
    /\ IF userOccupied
       THEN /\ originStatus' = "SPILL"
            /\ spillPopulated' = FALSE
            /\ userOverwritten' = (userOverwritten \/ FALSE)
       ELSE /\ originStatus' = "OK"
            /\ spillPopulated' = TRUE
            /\ userOverwritten' = (userOverwritten \/ userOccupied)
    /\ UNCHANGED <<userOccupied, ops>>

Quiescent ==
    /\ ops = MaxOps
    /\ originStatus # "DIRTY"
    /\ UNCHANGED vars

Next ==
    \/ UserWriteTarget
    \/ UserClearTarget
    \/ RecalculateOrigin
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ userOccupied \in BOOLEAN
    /\ spillPopulated \in BOOLEAN
    /\ originStatus \in {"DIRTY", "OK", "SPILL"}
    /\ ops \in 0..MaxOps

UserNeverOverwritten == ~userOverwritten
NoDualOccupancy == ~(userOccupied /\ spillPopulated)
SettledSpillAccurate ==
    /\ (originStatus = "SPILL") => (userOccupied /\ ~spillPopulated)
    /\ (originStatus = "OK") => (~userOccupied /\ spillPopulated)

=============================================================================
