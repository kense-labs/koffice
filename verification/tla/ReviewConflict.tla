--------------------------- MODULE ReviewConflict ---------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded Track Changes & Comment Review State Machine:
\* - Two revisions {1, 2} start PENDING ("P").
\* - Each revision can be ACCEPTED ("A") or REJECTED ("R") at most once.
\* - Every decision appends exactly one immutable audit entry.
\* - Comment thread starts OPEN ("O"), can transition OPEN <-> RESOLVED ("S"),
\*   and once DELETED ("D") never resurrects.

CONSTANTS Revs

VARIABLES
    revStatus,     \* [Revs -> {"P", "A", "R"}]
    auditCount,    \* 0..Cardinality(Revs)
    commentState,  \* "O", "S", "D"
    replyCount,    \* 0..2
    flipViolation  \* BOOLEAN (must stay FALSE)

vars == <<revStatus, auditCount, commentState, replyCount, flipViolation>>

Init ==
    /\ revStatus = [r \in Revs |-> "P"]
    /\ auditCount = 0
    /\ commentState = "O"
    /\ replyCount = 0
    /\ flipViolation = FALSE

AcceptRev(r) ==
    /\ revStatus[r] = "P"
    /\ revStatus' = [revStatus EXCEPT ![r] = "A"]
    /\ auditCount' = auditCount + 1
    /\ UNCHANGED <<commentState, replyCount, flipViolation>>

RejectRev(r) ==
    /\ revStatus[r] = "P"
    /\ revStatus' = [revStatus EXCEPT ![r] = "R"]
    /\ auditCount' = auditCount + 1
    /\ UNCHANGED <<commentState, replyCount, flipViolation>>

ReplyComment ==
    /\ commentState = "O"
    /\ replyCount < 2
    /\ replyCount' = replyCount + 1
    /\ UNCHANGED <<revStatus, auditCount, commentState, flipViolation>>

ResolveComment ==
    /\ commentState = "O"
    /\ commentState' = "S"
    /\ UNCHANGED <<revStatus, auditCount, replyCount, flipViolation>>

ReopenComment ==
    /\ commentState = "S"
    /\ commentState' = "O"
    /\ UNCHANGED <<revStatus, auditCount, replyCount, flipViolation>>

DeleteComment ==
    /\ commentState # "D"
    /\ commentState' = "D"
    /\ UNCHANGED <<revStatus, auditCount, replyCount, flipViolation>>

Quiescent ==
    /\ (\A r \in Revs : revStatus[r] # "P")
    /\ commentState = "D"
    /\ UNCHANGED vars

Next ==
    \/ \E r \in Revs : AcceptRev(r)
    \/ \E r \in Revs : RejectRev(r)
    \/ ReplyComment
    \/ ResolveComment
    \/ ReopenComment
    \/ DeleteComment
    \/ Quiescent

Spec == Init /\ [][Next]_vars

DecidedCount == Cardinality({r \in Revs : revStatus[r] # "P"})

TypeOK ==
    /\ \A r \in Revs : revStatus[r] \in {"P", "A", "R"}
    /\ auditCount \in 0..Cardinality(Revs)
    /\ commentState \in {"O", "S", "D"}
    /\ replyCount \in 0..2

NoFlipViolation == ~flipViolation
AuditMatchesDecisions == auditCount = DecidedCount

=============================================================================
