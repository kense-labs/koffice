----------------------------- MODULE PdfPageOrg -----------------------------
EXTENDS Naturals, Sequences, FiniteSets, TLC

\* Bounded PDF Page Organizer Safety Model:
\* - Starts with 3 distinct pages <<1, 2, 3>> and rotations [1..3 -> 0].
\* - RotatePage advances rotation by 90 deg mod 360.
\* - SwapPages reorders two distinct page slots.
\* - DeletePage removes a page ONLY when Len(order) > 1 (never 0 pages!).
\* - Guarantees non-empty page list, valid right-angle rotations, and unique IDs.

CONSTANTS MaxSteps

VARIABLES
    order,     \* Seq({1, 2, 3})
    rot,       \* [{1, 2, 3} -> {0, 90, 180, 270}]
    steps      \* 0..MaxSteps

vars == <<order, rot, steps>>

Init ==
    /\ order = <<1, 2, 3>>
    /\ rot = [p \in {1, 2, 3} |-> 0]
    /\ steps = 0

RotatePage(i) ==
    /\ steps < MaxSteps
    /\ i \in 1..Len(order)
    /\ LET pid == order[i]
       IN rot' = [rot EXCEPT ![pid] = (rot[pid] + 90) % 360]
    /\ steps' = steps + 1
    /\ UNCHANGED order

SwapFirstTwo ==
    /\ steps < MaxSteps
    /\ Len(order) >= 2
    /\ order' = <<order[2], order[1]>> \o SubSeq(order, 3, Len(order))
    /\ steps' = steps + 1
    /\ UNCHANGED rot

DeleteLast ==
    /\ steps < MaxSteps
    /\ Len(order) > 1
    /\ order' = SubSeq(order, 1, Len(order) - 1)
    /\ steps' = steps + 1
    /\ UNCHANGED rot

Quiescent ==
    /\ steps = MaxSteps
    /\ UNCHANGED vars

Next ==
    \/ \E i \in 1..Len(order) : RotatePage(i)
    \/ SwapFirstTwo
    \/ DeleteLast
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ Len(order) \in 1..3
    /\ \A i \in 1..Len(order) : order[i] \in {1, 2, 3}
    /\ \A p \in {1, 2, 3} : rot[p] \in {0, 90, 180, 270}
    /\ steps \in 0..MaxSteps

NonEmptyPages == Len(order) >= 1
UniquePageIds == \A i, j \in 1..Len(order) : (i # j) => (order[i] # order[j])

=============================================================================
