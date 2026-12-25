---------------------------- MODULE WsCollabSync ----------------------------
EXTENDS Integers, FiniteSets

CONSTANTS MaxClock

VARIABLES
    authRequired,   \* BOOLEAN: server requires Bearer token
    clientAuthed,   \* BOOLEAN: client presented valid Bearer token
    wsState,        \* "CLOSED" | "OPEN" | "STEP1" | "SYNCED"
    peerAClock,     \* 0..MaxClock
    peerBClock,     \* 0..MaxClock
    peerASet,       \* subset of {1, 2} (ops known by A)
    peerBSet,       \* subset of {1, 2} (ops known by B)
    compacted       \* BOOLEAN: whether compaction ran

vars == <<authRequired, clientAuthed, wsState, peerAClock, peerBClock, peerASet, peerBSet, compacted>>

Init ==
    /\ authRequired \in {TRUE, FALSE}
    /\ clientAuthed \in {TRUE, FALSE}
    /\ wsState = "CLOSED"
    /\ peerAClock = 1
    /\ peerBClock = 1
    /\ peerASet = {1}
    /\ peerBSet = {2}
    /\ compacted = FALSE

HandshakeAccept ==
    /\ wsState = "CLOSED"
    /\ (~authRequired \/ clientAuthed)
    /\ wsState' = "OPEN"
    /\ UNCHANGED <<authRequired, clientAuthed, peerAClock, peerBClock, peerASet, peerBSet, compacted>>

SendSyncStep1 ==
    /\ wsState = "OPEN"
    /\ wsState' = "STEP1"
    /\ UNCHANGED <<authRequired, clientAuthed, peerAClock, peerBClock, peerASet, peerBSet, compacted>>

ExchangeSyncStep2 ==
    /\ wsState = "STEP1"
    /\ wsState' = "SYNCED"
    /\ peerASet' = peerASet \cup peerBSet
    /\ peerBSet' = peerASet \cup peerBSet
    /\ peerAClock' = IF peerAClock < MaxClock THEN peerAClock + 1 ELSE peerAClock
    /\ peerBClock' = IF peerBClock < MaxClock THEN peerBClock + 1 ELSE peerBClock
    /\ UNCHANGED <<authRequired, clientAuthed, compacted>>

CompactSnapshot ==
    /\ wsState = "SYNCED"
    /\ ~compacted
    /\ compacted' = TRUE
    \* Compaction MUST NEVER rewind state-vector clocks or drop live ops
    /\ UNCHANGED <<authRequired, clientAuthed, wsState, peerAClock, peerBClock, peerASet, peerBSet>>

Idle ==
    UNCHANGED vars

Next ==
    \/ HandshakeAccept
    \/ SendSyncStep1
    \/ ExchangeSyncStep2
    \/ CompactSnapshot
    \/ Idle

\* Security invariant: unauthorized peer can NEVER enter OPEN/STEP1/SYNCED when authRequired is TRUE
UnauthorizedNeverSyncs ==
    (authRequired /\ ~clientAuthed) => (wsState = "CLOSED")

\* Convergence invariant: once SYNCED, both peers hold identical op sets
EventualConvergenceAfterSync ==
    (wsState = "SYNCED") => (peerASet = peerBSet)

\* Clock monotonicity invariant across compaction
ClocksNonNegative ==
    peerAClock >= 1 /\ peerBClock >= 1 /\ peerAClock <= MaxClock /\ peerBClock <= MaxClock

TypeOK ==
    /\ wsState \in {"CLOSED", "OPEN", "STEP1", "SYNCED"}
    /\ peerASet \subseteq {1, 2}
    /\ peerBSet \subseteq {1, 2}

Spec == Init /\ [][Next]_vars

=============================================================================
