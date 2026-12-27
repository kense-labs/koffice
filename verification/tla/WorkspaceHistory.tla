----------------------- MODULE WorkspaceHistory -------------------------
EXTENDS Naturals, Sequences
CONSTANTS MaxEdits, MaxWrites
\* Two instances opened on the same revision. Each allocated edit has its
\* own identity, even after undo followed by a new edit at the same depth.
Tabs == {1, 2}
VARIABLES tab, paths, pos, saved, dirty, allocated, seen, revision, stale
vars == <<tab, paths, pos, saved, dirty, allocated, seen, revision, stale>>

Init ==
    /\ tab = 1
    /\ paths = [i \in Tabs |-> <<0>>]
    /\ pos = [i \in Tabs |-> 1]
    /\ saved = [i \in Tabs |-> 0]
    /\ dirty = [i \in Tabs |-> FALSE]
    /\ allocated = 0
    /\ seen = [i \in Tabs |-> 0]
    /\ revision = 0
    /\ stale = FALSE

Switch ==
    /\ tab' = 3 - tab
    /\ UNCHANGED <<paths, pos, saved, dirty, allocated, seen, revision, stale>>

Edit ==
    /\ allocated < MaxEdits
    /\ allocated' = allocated + 1
    /\ paths' = [paths EXCEPT ![tab] = Append(SubSeq(@, 1, pos[tab]), allocated + 1)]
    /\ pos' = [pos EXCEPT ![tab] = @ + 1]
    /\ dirty' = [dirty EXCEPT ![tab] = TRUE]
    /\ UNCHANGED <<tab, saved, seen, revision, stale>>

Move(j) ==
    /\ j \in 1..Len(paths[tab])
    /\ j + 1 = pos[tab] \/ j = pos[tab] + 1
    /\ pos' = [pos EXCEPT ![tab] = j]
    /\ dirty' = [dirty EXCEPT ![tab] = paths[tab][j] /= saved[tab]]
    /\ UNCHANGED <<tab, paths, saved, allocated, seen, revision, stale>>

\* The comparison is at the pre-write check. A filesystem change between
\* that check and the atomic replacement is outside this abstraction.
Save ==
    /\ dirty[tab]
    /\ seen[tab] = revision
    /\ revision < MaxWrites
    /\ stale' = (seen[tab] /= revision)
    /\ revision' = revision + 1
    /\ seen' = [seen EXCEPT ![tab] = revision + 1]
    /\ saved' = [saved EXCEPT ![tab] = paths[tab][pos[tab]]]
    /\ dirty' = [dirty EXCEPT ![tab] = FALSE]
    /\ UNCHANGED <<tab, paths, pos, allocated>>

External ==
    /\ revision < MaxWrites
    /\ revision' = revision + 1
    /\ UNCHANGED <<tab, paths, pos, saved, dirty, allocated, seen, stale>>

Next == Switch \/ Edit \/ Save \/ External \/ (\E j \in 1..(MaxEdits+1) : Move(j))
Spec == Init /\ [][Next]_vars
ValidHistory == \A i \in Tabs :
    /\ pos[i] \in 1..Len(paths[i])
    /\ seen[i] <= revision
    /\ paths[i][1] = 0
    /\ \A j \in 2..Len(paths[i]) : paths[i][j-1] < paths[i][j]
DirtyByIdentity == \A i \in Tabs : dirty[i] = (paths[i][pos[i]] /= saved[i])
NoStaleSave == ~stale
=========================================================================
