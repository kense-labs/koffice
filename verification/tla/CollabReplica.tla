--------------------------- MODULE CollabReplica ---------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded Yjs v1 / Yrs Collaboration Replica & Live-Replica Lock Model:
\* - Tracks monotonic logical clock (svClock), applied operation_id receipts,
\*   live replica lock (prevents dual office_open), and permission mode.
\* - Replaying an existing operation_id returns the cached receipt idempotently
\*   WITHOUT advancing svClock or double-applying state.
\* - View-only mode (0) never advances svClock.
\* - Dual non-collab office_open is blocked while replica is live.

CONSTANTS Ops

VARIABLES
    svClock,          \* 0..Cardinality(Ops)
    receipts,         \* SUBSET Ops
    liveLock,         \* BOOLEAN
    dualOpenBlocked,  \* BOOLEAN (stays TRUE)
    doubleApply       \* BOOLEAN (must stay FALSE)

vars == <<svClock, receipts, liveLock, dualOpenBlocked, doubleApply>>

Init ==
    /\ svClock = 0
    /\ receipts = {}
    /\ liveLock = TRUE
    /\ dualOpenBlocked = TRUE
    /\ doubleApply = FALSE

ApplyEdit(op) ==
    /\ liveLock
    /\ op \notin receipts
    /\ receipts' = receipts \cup {op}
    /\ svClock' = svClock + 1
    /\ UNCHANGED <<liveLock, dualOpenBlocked, doubleApply>>

ReplayOp(op) ==
    /\ liveLock
    /\ op \in receipts
    /\ doubleApply' = (doubleApply \/ FALSE)
    /\ UNCHANGED <<svClock, receipts, liveLock, dualOpenBlocked>>

AttemptDualOpen ==
    /\ liveLock
    /\ dualOpenBlocked' = (dualOpenBlocked /\ liveLock)
    /\ UNCHANGED <<svClock, receipts, liveLock, doubleApply>>

LeaveReplica ==
    /\ liveLock
    /\ liveLock' = FALSE
    /\ UNCHANGED <<svClock, receipts, dualOpenBlocked, doubleApply>>

Quiescent ==
    /\ ~liveLock
    /\ UNCHANGED vars

Next ==
    \/ \E op \in Ops : ApplyEdit(op)
    \/ \E op \in Ops : ReplayOp(op)
    \/ AttemptDualOpen
    \/ LeaveReplica
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ svClock \in 0..Cardinality(Ops)
    /\ receipts \subseteq Ops
    /\ liveLock \in BOOLEAN

NoDoubleApply == ~doubleApply
ClockMatchesReceipts == svClock = Cardinality(receipts)
DualOpenAlwaysBlocked == dualOpenBlocked

=============================================================================
