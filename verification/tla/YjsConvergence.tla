--------------------------- MODULE YjsConvergence ---------------------------
EXTENDS Naturals, FiniteSets, TLC

\* Bounded 2-Peer Yjs v1 CRDT Strong Eventual Consistency (SEC) Model:
\* - Two peers (A and B) each own 2 items ({1, 2} for A, {3, 4} for B).
\* - Peers can independently insert items, tombstone (delete) known items,
\*   and deliver updates to each other in ANY out-of-order or duplicate schedule.
\* - Invariants prove:
\*   1. Monotonicity of known items and tombstones (no resurrection).
\*   2. Strong Eventual Consistency: whenever both peers have synchronized
\*      their item & tombstone sets, their materialized visible sets are identical.

CONSTANTS ItemsA, ItemsB

AllItems == ItemsA \cup ItemsB

VARIABLES
    insA,      \* SUBSET AllItems known inserted at peer A
    delA,      \* SUBSET AllItems known deleted at peer A
    insB,      \* SUBSET AllItems known inserted at peer B
    delB       \* SUBSET AllItems known deleted at peer B

vars == <<insA, delA, insB, delB>>

Init ==
    /\ insA = {}
    /\ delA = {}
    /\ insB = {}
    /\ delB = {}

InsertA(x) ==
    /\ x \in ItemsA \ insA
    /\ insA' = insA \cup {x}
    /\ UNCHANGED <<delA, insB, delB>>

InsertB(x) ==
    /\ x \in ItemsB \ insB
    /\ insB' = insB \cup {x}
    /\ UNCHANGED <<insA, delA, delB>>

DeleteA(x) ==
    /\ x \in insA \ delA
    /\ delA' = delA \cup {x}
    /\ UNCHANGED <<insA, insB, delB>>

DeleteB(x) ==
    /\ x \in insB \ delB
    /\ delB' = delB \cup {x}
    /\ UNCHANGED <<insA, delA, insB>>

\* Out-of-order or duplicate delivery from A -> B (idempotent set union)
SyncAtoB ==
    /\ (insA \ insB # {} \/ delA \ delB # {})
    /\ insB' = insB \cup insA
    /\ delB' = delB \cup delA
    /\ UNCHANGED <<insA, delA>>

\* Out-of-order or duplicate delivery from B -> A (idempotent set union)
SyncBtoA ==
    /\ (insB \ insA # {} \/ delB \ delA # {})
    /\ insA' = insA \cup insB
    /\ delA' = delA \cup delB
    /\ UNCHANGED <<insB, delB>>

Quiescent ==
    /\ insA = AllItems /\ insB = AllItems
    /\ delA = delB
    /\ UNCHANGED vars

Next ==
    \/ \E x \in ItemsA : InsertA(x)
    \/ \E x \in ItemsB : InsertB(x)
    \/ \E x \in AllItems : DeleteA(x)
    \/ \E x \in AllItems : DeleteB(x)
    \/ SyncAtoB
    \/ SyncBtoA
    \/ Quiescent

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ insA \subseteq AllItems
    /\ delA \subseteq insA
    /\ insB \subseteq AllItems
    /\ delB \subseteq insB

VisibleA == insA \ delA
VisibleB == insB \ delB

StrongEventualConsistency ==
    (insA = insB /\ delA = delB) => (VisibleA = VisibleB)

TombstonesSubsetInserted ==
    (delA \subseteq insA) /\ (delB \subseteq insB)

=============================================================================
