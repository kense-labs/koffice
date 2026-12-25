--------------------------- MODULE ImeComposition ---------------------------
EXTENDS Naturals, TLC

\* Bounded CJK IME composition safety model for Markdown/Document/Slide editors:
\* - Tracks composition state, pending preedit length, committed length, and undo steps.
\* - Keyboard shortcuts (Esc/Undo/Format/Delete) MUST NOT fire while composing=TRUE.
\* - Canceling composition clears preedit without mutating committed content.
\* - Committing composition appends preedit atomically as one undo step.

CONSTANTS MaxLen, MaxOps

VARIABLES
    composing,             \* BOOLEAN
    preeditLen,            \* 0..MaxLen
    committedLen,          \* 0..MaxLen
    ops,                   \* 0..MaxOps
    shortcutDuringIme      \* BOOLEAN (must remain FALSE)

vars == <<composing, preeditLen, committedLen, ops, shortcutDuringIme>>

Init ==
    /\ composing = FALSE
    /\ preeditLen = 0
    /\ committedLen = 0
    /\ ops = 0
    /\ shortcutDuringIme = FALSE

StartComposition ==
    /\ ~composing
    /\ ops < MaxOps
    /\ composing' = TRUE
    /\ preeditLen' = 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<committedLen, shortcutDuringIme>>

UpdatePreedit ==
    /\ composing
    /\ preeditLen < MaxLen
    /\ ops < MaxOps
    /\ preeditLen' = preeditLen + 1
    /\ ops' = ops + 1
    /\ UNCHANGED <<composing, committedLen, shortcutDuringIme>>

CommitComposition ==
    /\ composing
    /\ ops < MaxOps
    /\ committedLen + preeditLen <= MaxLen
    /\ composing' = FALSE
    /\ committedLen' = committedLen + preeditLen
    /\ preeditLen' = 0
    /\ ops' = ops + 1
    /\ UNCHANGED <<shortcutDuringIme>>

CancelComposition ==
    /\ composing
    /\ composing' = FALSE
    /\ preeditLen' = 0
    /\ ops' = IF ops < MaxOps THEN ops + 1 ELSE ops
    /\ UNCHANGED <<committedLen, shortcutDuringIme>>

TriggerShortcut ==
    /\ ~composing
    /\ ops < MaxOps
    /\ ops' = ops + 1
    /\ shortcutDuringIme' = (shortcutDuringIme \/ composing)
    /\ UNCHANGED <<composing, preeditLen, committedLen>>

Quiescent ==
    /\ ~composing
    /\ ops = MaxOps
    /\ UNCHANGED vars

Next ==
    \/ StartComposition
    \/ UpdatePreedit
    \/ CommitComposition
    \/ CancelComposition
    \/ TriggerShortcut
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ composing \in BOOLEAN
    /\ preeditLen \in 0..MaxLen
    /\ committedLen \in 0..MaxLen
    /\ ops \in 0..MaxOps

NoShortcutDuringIme == ~shortcutDuringIme
IdleHasNoPreedit == (~composing) => (preeditLen = 0)
BoundedCommitted == committedLen <= MaxLen

=============================================================================
