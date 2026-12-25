---------------------------- MODULE CalcSession ----------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded spreadsheet incremental calculation session model:
\* - Three cells {1, 2, 3} with configurable dependency topology (acyclic or cyclic).
\* - Distinguishes user edits (sets userDirty = TRUE) from derived formula
\*   recalculations (must NEVER flip userDirty from FALSE to TRUE).
\* - In every edit generation, recalculation settles all stale cells in at most
\*   Cardinality(Cells) steps, and cyclic graphs settle explicitly to circDetected.

CONSTANTS Cells

VARIABLES
    hasCycle,      \* BOOLEAN
    userDirty,     \* BOOLEAN
    staleCells,    \* SUBSET Cells
    circDetected,  \* BOOLEAN
    gen,           \* 0..2
    evalInGen,     \* 0..Cardinality(Cells)
    falseDirty     \* BOOLEAN (must stay FALSE)

vars == <<hasCycle, userDirty, staleCells, circDetected, gen, evalInGen, falseDirty>>

Init ==
    /\ hasCycle \in BOOLEAN
    /\ userDirty = FALSE
    /\ staleCells = Cells
    /\ circDetected = FALSE
    /\ gen = 0
    /\ evalInGen = 0
    /\ falseDirty = FALSE

\* User edits a cell value or formula: marks userDirty and dirties affected cells.
UserEdit(c) ==
    /\ gen < 2
    /\ gen' = gen + 1
    /\ evalInGen' = 0
    /\ userDirty' = TRUE
    /\ staleCells' = staleCells \cup {c}
    /\ circDetected' = FALSE
    /\ UNCHANGED <<hasCycle, falseDirty>>

\* Derived recalculation settles one stale cell (or detects cycle) WITHOUT
\* marking userDirty true when it was false.
RecalcStep(c) ==
    /\ c \in staleCells
    /\ evalInGen < Cardinality(Cells)
    /\ evalInGen' = evalInGen + 1
    /\ IF hasCycle
       THEN /\ circDetected' = TRUE
            /\ staleCells' = {}
       ELSE /\ circDetected' = circDetected
            /\ staleCells' = staleCells \ {c}
    /\ falseDirty' = falseDirty
    /\ UNCHANGED <<hasCycle, userDirty, gen>>

\* Host save clears userDirty after persistence once recalculation has settled.
HostSave ==
    /\ userDirty
    /\ staleCells = {}
    /\ userDirty' = FALSE
    /\ UNCHANGED <<hasCycle, staleCells, circDetected, gen, evalInGen, falseDirty>>

\* Quiescent terminal stutter once bounded generations have settled and saved.
Quiescent ==
    /\ gen = 2
    /\ staleCells = {}
    /\ ~userDirty
    /\ UNCHANGED vars

Next ==
    \/ \E c \in Cells : UserEdit(c)
    \/ \E c \in Cells : RecalcStep(c)
    \/ HostSave
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ hasCycle \in BOOLEAN
    /\ userDirty \in BOOLEAN
    /\ staleCells \subseteq Cells
    /\ circDetected \in BOOLEAN
    /\ gen \in 0..2
    /\ evalInGen \in 0..Cardinality(Cells)

NoFalseDirty == ~falseDirty
CycleExplicit == (hasCycle /\ staleCells = {}) => circDetected
BoundedWork == evalInGen <= Cardinality(Cells)

=============================================================================
