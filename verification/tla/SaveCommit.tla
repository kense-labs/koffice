---------------------------- MODULE SaveCommit ----------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded save & recovery state machine for KOffice (aligned with aster-office
\* save contract):
\* - Two files (1, 2) with monotonically increasing disk versions.
\* - One active editor session bound to a file, baseVersion, editGen, dirty flag.
\* - In-flight save snapshots capture (file, baseVersion, snapGen, confirmId).
\* - External writes may bump diskVersion concurrently.
\* - Cancellation, file switching, save failure, and late async completion are modeled.
CONSTANTS MaxVer, MaxGen, MaxConfirms

Files == {1, 2}
ConfirmIds == 1..MaxConfirms

VARIABLES
    diskVer,        \* [Files -> 0..MaxVer]
    activeFile,     \* 1 or 2
    baseVer,        \* 0..MaxVer
    editGen,        \* 0..MaxGen
    dirty,          \* BOOLEAN
    inFlight,       \* [active, file, base, snapGen, confirmId, cancelled]
    committedIds,   \* SUBSET ConfirmIds (at-most-once per confirmation)
    nextConfirm,    \* 1..(MaxConfirms + 1)
    staleOverwrite, \* BOOLEAN (must stay FALSE)
    crossFileWrite, \* BOOLEAN (must stay FALSE)
    lostDraft       \* BOOLEAN (must stay FALSE)

vars == <<diskVer, activeFile, baseVer, editGen, dirty, inFlight,
          committedIds, nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

NoFlight == [active |-> FALSE, file |-> 1, base |-> 0, snapGen |-> 0, confirmId |-> 0, cancelled |-> FALSE]

Init ==
    /\ diskVer = [f \in Files |-> 0]
    /\ activeFile = 1
    /\ baseVer = 0
    /\ editGen = 0
    /\ dirty = FALSE
    /\ inFlight = NoFlight
    /\ committedIds = {}
    /\ nextConfirm = 1
    /\ staleOverwrite = FALSE
    /\ crossFileWrite = FALSE
    /\ lostDraft = FALSE

\* User edits the active document, incrementing editGen and marking dirty.
UserEdit ==
    /\ editGen < MaxGen
    /\ editGen' = editGen + 1
    /\ dirty' = TRUE
    /\ UNCHANGED <<diskVer, activeFile, baseVer, inFlight, committedIds,
                   nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

\* External process updates disk version of any file.
ExternalWrite(f) ==
    /\ diskVer[f] < MaxVer
    /\ diskVer' = [diskVer EXCEPT ![f] = @ + 1]
    /\ UNCHANGED <<activeFile, baseVer, editGen, dirty, inFlight, committedIds,
                   nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

\* Start a serialized save for the active dirty document.
StartSave ==
    /\ dirty
    /\ ~inFlight.active
    /\ nextConfirm <= MaxConfirms
    /\ inFlight' = [active |-> TRUE, file |-> activeFile, base |-> baseVer,
                    snapGen |-> editGen, confirmId |-> nextConfirm, cancelled |-> FALSE]
    /\ nextConfirm' = nextConfirm + 1
    /\ UNCHANGED <<diskVer, activeFile, baseVer, editGen, dirty, committedIds,
                   staleOverwrite, crossFileWrite, lostDraft>>

\* Cancel an in-flight save before commit.
CancelSave ==
    /\ inFlight.active
    /\ ~inFlight.cancelled
    /\ inFlight' = [inFlight EXCEPT !.cancelled = TRUE]
    /\ UNCHANGED <<diskVer, activeFile, baseVer, editGen, dirty, committedIds,
                   nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

\* Switch to the other file (cancels any in-flight save on the old file).
SwitchFile(f) ==
    /\ f # activeFile
    /\ activeFile' = f
    /\ baseVer' = diskVer[f]
    /\ editGen' = 0
    /\ dirty' = FALSE
    /\ inFlight' = IF inFlight.active THEN [inFlight EXCEPT !.cancelled = TRUE] ELSE inFlight
    /\ UNCHANGED <<diskVer, committedIds, nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

\* Commit point: only succeeds when not cancelled, file still matches,
\* disk version still matches base, and confirmId not previously committed.
CompleteSaveOk ==
    /\ inFlight.active
    /\ ~inFlight.cancelled
    /\ inFlight.file = activeFile
    /\ diskVer[inFlight.file] = inFlight.base
    /\ inFlight.confirmId \notin committedIds
    /\ diskVer[inFlight.file] < MaxVer
    /\ LET newVer == diskVer[inFlight.file] + 1
           clearDirty == (inFlight.snapGen = editGen)
       IN
       /\ diskVer' = [diskVer EXCEPT ![inFlight.file] = newVer]
       /\ baseVer' = newVer
       /\ dirty' = IF clearDirty THEN FALSE ELSE TRUE
       /\ committedIds' = committedIds \cup {inFlight.confirmId}
       /\ inFlight' = NoFlight
       /\ staleOverwrite' = (staleOverwrite \/ (diskVer[inFlight.file] # inFlight.base))
       /\ crossFileWrite' = (crossFileWrite \/ (inFlight.file # activeFile))
       /\ lostDraft' = (lostDraft \/ (clearDirty /\ editGen > inFlight.snapGen))
    /\ UNCHANGED <<activeFile, editGen, nextConfirm>>

\* Save fails or aborts (conflict, cancellation, IO error, or stale file switch):
\* must NEVER write disk and must NEVER clear dirty on the active document.
CompleteSaveFail ==
    /\ inFlight.active
    /\ inFlight' = NoFlight
    /\ UNCHANGED <<diskVer, activeFile, baseVer, editGen, dirty, committedIds,
                   nextConfirm, staleOverwrite, crossFileWrite, lostDraft>>

Next ==
    \/ UserEdit
    \/ \E f \in Files : ExternalWrite(f)
    \/ StartSave
    \/ CancelSave
    \/ \E f \in Files : SwitchFile(f)
    \/ CompleteSaveOk
    \/ CompleteSaveFail

Spec == Init /\ [][Next]_vars /\ WF_vars(CompleteSaveFail)

TypeOK ==
    /\ activeFile \in Files
    /\ baseVer \in 0..MaxVer
    /\ editGen \in 0..MaxGen
    /\ dirty \in BOOLEAN
    /\ committedIds \subseteq ConfirmIds

NoStaleOverwrite == ~staleOverwrite
NoCrossFileWrite == ~crossFileWrite
NoLostDraft == ~lostDraft
CancelNeverCommits == (inFlight.active /\ inFlight.cancelled) => (inFlight.confirmId \notin committedIds)

=============================================================================
