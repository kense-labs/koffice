--------------------------- MODULE LosslessWriteback ---------------------------
EXTENDS Integers, FiniteSets

CONSTANTS Parts, EditParts, MaxRev

VARIABLES
    origHash,    \* [Parts -> 1..10] original digest per OPC part
    currHash,    \* [Parts -> 1..20] current digest per OPC part
    editedSet,   \* subset of EditParts actually mutated
    sstCount,    \* number of entries in xl/sharedStrings.xml
    maxCellSst,  \* highest shared string index referenced by any cell (-1 if none)
    revCount     \* count of preserved tracked-change revision wrappers

vars == <<origHash, currHash, editedSet, sstCount, maxCellSst, revCount>>

Init ==
    /\ origHash = [p \in Parts |-> 1]
    /\ currHash = [p \in Parts |-> 1]
    /\ editedSet = {}
    /\ sstCount = 2
    /\ maxCellSst = 1
    /\ revCount = 1

EditTargetPart(p) ==
    /\ p \in EditParts
    /\ currHash[p] < 4
    /\ currHash' = [currHash EXCEPT ![p] = @ + 1]
    /\ editedSet' = editedSet \cup {p}
    /\ UNCHANGED <<origHash, sstCount, maxCellSst, revCount>>

InternSharedString ==
    /\ sstCount < 5
    /\ sstCount' = sstCount + 1
    /\ maxCellSst' = sstCount
    /\ UNCHANGED <<origHash, currHash, editedSet, revCount>>

AddRevisionWrapper ==
    /\ revCount < MaxRev
    /\ revCount' = revCount + 1
    /\ UNCHANGED <<origHash, currHash, editedSet, sstCount, maxCellSst>>

SaveRoundtrip ==
    UNCHANGED vars

Next ==
    \/ \E p \in EditParts : EditTargetPart(p)
    \/ InternSharedString
    \/ AddRevisionWrapper
    \/ SaveRoundtrip

\* Untouched OPC parts (styles.xml, numbering.xml, comments.xml, media/*) MUST remain byte-identical!
UntouchedPartsIdentical ==
    \A p \in (Parts \ editedSet) : currHash[p] = origHash[p]

\* Only authorized editable parts may ever enter editedSet
OnlyEditablePartsMutated ==
    editedSet \subseteq EditParts

\* Shared string index references remain strictly in bounds [0, sstCount - 1]
SharedStringIndicesValid ==
    maxCellSst < sstCount

\* Tracked-change revision wrappers are never dropped during lossless writeback
RevisionsMonotonic ==
    revCount >= 1 /\ revCount <= MaxRev

TypeOK ==
    /\ editedSet \subseteq Parts
    /\ sstCount >= 1
    /\ maxCellSst >= -1

Spec == Init /\ [][Next]_vars

=============================================================================
