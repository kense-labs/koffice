--------------------------- MODULE UndoRedoHistory ---------------------------
EXTENDS Integers, Sequences

CONSTANTS MaxSteps

VARIABLES contentVer, undoStack, redoStack, imeComposing, imeDraftSteps, lastAction

vars == <<contentVer, undoStack, redoStack, imeComposing, imeDraftSteps, lastAction>>

Init ==
    /\ contentVer = 0
    /\ undoStack = <<>>
    /\ redoStack = <<>>
    /\ imeComposing = FALSE
    /\ imeDraftSteps = 0
    /\ lastAction = "init"

StartIme ==
    /\ ~imeComposing
    /\ imeComposing' = TRUE
    /\ imeDraftSteps' = 0
    /\ UNCHANGED <<contentVer, undoStack, redoStack>>
    /\ lastAction' = "start_ime"

UpdateIme ==
    /\ imeComposing
    /\ imeDraftSteps < 2
    /\ imeDraftSteps' = imeDraftSteps + 1
    /\ UNCHANGED <<contentVer, undoStack, redoStack, imeComposing>>
    /\ lastAction' = "update_ime"

CancelIme ==
    /\ imeComposing
    /\ imeComposing' = FALSE
    /\ imeDraftSteps' = 0
    /\ UNCHANGED <<contentVer, undoStack, redoStack>>
    /\ lastAction' = "cancel_ime"

\* Committing an IME session produces exactly 1 atomic undo step and clears redoStack.
CommitIme ==
    /\ imeComposing
    /\ Len(undoStack) < MaxSteps
    /\ undoStack' = Append(undoStack, contentVer)
    /\ redoStack' = <<>>
    /\ contentVer' = contentVer + 1
    /\ imeComposing' = FALSE
    /\ imeDraftSteps' = 0
    /\ lastAction' = "commit_ime"

\* Direct non-IME edit pushes previous version and clears redoStack.
DirectEdit ==
    /\ ~imeComposing
    /\ Len(undoStack) < MaxSteps
    /\ undoStack' = Append(undoStack, contentVer)
    /\ redoStack' = <<>>
    /\ contentVer' = contentVer + 1
    /\ UNCHANGED <<imeComposing, imeDraftSteps>>
    /\ lastAction' = "direct_edit"

\* Undo is strictly blocked while IME is active.
Undo ==
    /\ ~imeComposing
    /\ Len(undoStack) > 0
    /\ contentVer' = undoStack[Len(undoStack)]
    /\ undoStack' = SubSeq(undoStack, 1, Len(undoStack) - 1)
    /\ redoStack' = Append(redoStack, contentVer)
    /\ UNCHANGED <<imeComposing, imeDraftSteps>>
    /\ lastAction' = "undo"

\* Redo is strictly blocked while IME is active.
Redo ==
    /\ ~imeComposing
    /\ Len(redoStack) > 0
    /\ contentVer' = redoStack[Len(redoStack)]
    /\ redoStack' = SubSeq(redoStack, 1, Len(redoStack) - 1)
    /\ undoStack' = Append(undoStack, contentVer)
    /\ UNCHANGED <<imeComposing, imeDraftSteps>>
    /\ lastAction' = "redo"

Next ==
    \/ StartIme
    \/ UpdateIme
    \/ CancelIme
    \/ CommitIme
    \/ DirectEdit
    \/ Undo
    \/ Redo

TypeOK ==
    /\ contentVer >= 0
    /\ Len(undoStack) <= MaxSteps
    /\ Len(redoStack) <= MaxSteps
    /\ imeComposing \in BOOLEAN
    /\ imeDraftSteps \in 0..2

NewEditClearsRedo ==
    (lastAction \in {"direct_edit", "commit_ime"}) => (Len(redoStack) = 0)

ImeBlocksUndoRedo ==
    imeComposing => (lastAction \notin {"undo", "redo"})

UndoStackStrictlyBounded ==
    Len(undoStack) + Len(redoStack) <= MaxSteps

Spec == Init /\ [][Next]_vars
=============================================================================
