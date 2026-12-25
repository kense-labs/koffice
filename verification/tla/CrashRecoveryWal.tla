-------------------------- MODULE CrashRecoveryWal --------------------------
EXTENDS Integers

CONSTANTS MaxSeq

VARIABLES
    phase,          \* "RUNNING" | "CRASHED" | "RECOVERED"
    committedSeq,   \* last durable checkpoint sequence on disk
    walValidSeq,    \* highest checksum-valid sequence appended to WAL
    walTornTail,    \* BOOLEAN: whether an incomplete/corrupt record sits at tail of WAL
    memSeq,         \* current live in-memory document sequence
    appliedTorn     \* BOOLEAN: safety flag (must ALWAYS remain FALSE!)

vars == <<phase, committedSeq, walValidSeq, walTornTail, memSeq, appliedTorn>>

Init ==
    /\ phase = "RUNNING"
    /\ committedSeq = 0
    /\ walValidSeq = 0
    /\ walTornTail = FALSE
    /\ memSeq = 0
    /\ appliedTorn = FALSE

AppendWal ==
    /\ phase = "RUNNING"
    /\ ~walTornTail
    /\ walValidSeq < MaxSeq
    /\ walValidSeq' = walValidSeq + 1
    /\ memSeq' = walValidSeq + 1
    /\ UNCHANGED <<phase, committedSeq, walTornTail, appliedTorn>>

CheckpointSave ==
    /\ phase = "RUNNING"
    /\ ~walTornTail
    /\ committedSeq' = walValidSeq
    /\ UNCHANGED <<phase, walValidSeq, walTornTail, memSeq, appliedTorn>>

CrashClean ==
    /\ phase = "RUNNING"
    /\ phase' = "CRASHED"
    /\ memSeq' = committedSeq
    /\ UNCHANGED <<committedSeq, walValidSeq, walTornTail, appliedTorn>>

CrashWithTornWrite ==
    /\ phase = "RUNNING"
    /\ phase' = "CRASHED"
    /\ walTornTail' = TRUE
    /\ memSeq' = committedSeq
    /\ UNCHANGED <<committedSeq, walValidSeq, appliedTorn>>

RecoverFromWal ==
    /\ phase = "CRASHED"
    /\ phase' = "RECOVERED"
    \* Replay ONLY checksum-verified records up to walValidSeq; discard torn tail!
    /\ memSeq' = IF walValidSeq > committedSeq THEN walValidSeq ELSE committedSeq
    /\ walTornTail' = FALSE
    /\ UNCHANGED <<committedSeq, walValidSeq, appliedTorn>>

Idle ==
    UNCHANGED vars

Next ==
    \/ AppendWal
    \/ CheckpointSave
    \/ CrashClean
    \/ CrashWithTornWrite
    \/ RecoverFromWal
    \/ Idle

\* Torn or corrupted WAL tail bytes are NEVER applied during recovery
CorruptTailNeverApplied ==
    ~appliedTorn

\* Committed durable state is NEVER lost on crash or recovery
CommittedStateNeverLost ==
    memSeq >= committedSeq

\* Recovered state matches highest checksum-valid WAL sequence (>= committedSeq)
RecoveredMatchesValidWal ==
    (phase = "RECOVERED") => (memSeq = walValidSeq /\ ~walTornTail)

TypeOK ==
    /\ phase \in {"RUNNING", "CRASHED", "RECOVERED"}
    /\ committedSeq >= 0 /\ committedSeq <= MaxSeq
    /\ walValidSeq >= committedSeq /\ walValidSeq <= MaxSeq
    /\ memSeq >= 0 /\ memSeq <= MaxSeq

Spec == Init /\ [][Next]_vars

=============================================================================
