---------------------------- MODULE SdkLifecycle ----------------------------
EXTENDS Naturals
CONSTANTS Slots, MaxGeneration

\* Two independently reusable document slots. A caller may retain and retry
\* every handle ever issued, including a close after the slot was recycled.
\* The SDK's never-reissued numeric ID is represented by a (slot, generation)
\* pair. The bound stops allocation, never wrapping a generation number.
\* A write represents any mutating operation. Close requests allow discard.
Handles == [slot : Slots, generation : 1..MaxGeneration]
Modes == {"closed", "reader", "writer"}
Operations == {"read", "write", "close"}
New(g, mode) == [generation |-> g, mode |-> mode, value |-> FALSE]
NoCall == [op |-> "none"]
VARIABLES ready, slots, retired, bound, last
vars == <<ready, slots, retired, bound, last>>

Init ==
    /\ ready = FALSE
    /\ slots = [i \in Slots |-> New(0, "closed")]
    /\ retired = {}
    /\ bound = {}
    /\ last = NoCall

\* Shutdown cannot strand a document. Initialization preserves retired IDs.
Initialize ==
    /\ ~ready
    /\ ready' = TRUE
    /\ last' = NoCall
    /\ UNCHANGED <<slots, retired, bound>>

Shutdown ==
    /\ ready
    /\ \A i \in Slots : slots[i].mode = "closed"
    /\ ready' = FALSE
    /\ last' = NoCall
    /\ UNCHANGED <<slots, retired, bound>>

Open(i, mode) ==
    /\ ready
    /\ slots[i].mode = "closed"
    /\ slots[i].generation < MaxGeneration
    /\ slots' = [slots EXCEPT ![i] = New(@.generation + 1, mode)]
    /\ last' = NoCall
    /\ UNCHANGED <<ready, retired, bound>>

\* Track whether the session still owns any editor, independently of focus.
Editor(i) ==
    /\ slots[i].mode /= "closed"
    /\ bound' = IF i \in bound THEN bound \ {i} ELSE bound \cup {i}
    /\ last' = NoCall
    /\ UNCHANGED <<ready, slots, retired>>

Call(h, op) ==
    LET current == slots[h.slot]
        ok == /\ current.mode /= "closed"
              /\ current.generation = h.generation
              /\ (op /= "write" \/ current.mode = "writer")
              /\ (op /= "close" \/ h.slot \notin bound)
    IN /\ h.generation <= current.generation
       /\ last' = [op |-> op, handle |-> h, accepted |-> ok, before |-> slots]
       /\ slots' = CASE ok /\ op = "close" -> [slots EXCEPT ![h.slot].mode = "closed"]
                     [] ok /\ op = "write" -> [slots EXCEPT ![h.slot].value = ~@]
                     [] OTHER -> slots
       /\ retired' = IF ok /\ op = "close" THEN retired \cup {h} ELSE retired
       /\ UNCHANGED <<ready, bound>>

Next ==
    \/ Initialize
    \/ Shutdown
    \/ \E i \in Slots, m \in {"reader", "writer"} : Open(i, m)
    \/ \E i \in Slots : Editor(i)
    \/ \E h \in Handles, op \in Operations : Call(h, op)
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ ready \in BOOLEAN /\ bound \subseteq Slots
    /\ slots \in [Slots -> [generation : 0..MaxGeneration, mode : Modes, value : BOOLEAN]]
    /\ retired \subseteq Handles
    /\ last.op \in Operations \cup {"none"}

NoGenerationReuse ==
    \A i \in Slots : slots[i].mode /= "closed"
        => [slot |-> i, generation |-> slots[i].generation] \notin retired
Called == last.op /= "none"
Prior == last.before[last.handle.slot]
ClosedInvalid == Called /\ Prior.mode = "closed" => ~last.accepted
StaleInvalid == Called /\ Prior.generation /= last.handle.generation => ~last.accepted
ReadOnly == Called /\ Prior.mode = "reader" /\ last.op = "write" => ~last.accepted
RuntimeRequired == \A i \in Slots : slots[i].mode /= "closed" => ready
EditorKeepsSession == \A i \in bound : slots[i].mode /= "closed"
LiveHandlesWork ==
    Called /\ Prior.generation = last.handle.generation
    /\ (last.op /= "close" \/ last.handle.slot \notin bound)
    /\ (Prior.mode = "writer" \/ (Prior.mode = "reader" /\ last.op \in {"read", "close"}))
    => last.accepted

\* A rejected handle cannot mutate any slot. A successful close or write
\* changes only its own slot, even when the generations happen to coincide.
IsolatedEffects ==
    Called =>
        /\ \A i \in Slots \ {last.handle.slot} : slots[i] = last.before[i]
        /\ IF ~last.accepted \/ last.op = "read"
           THEN slots = last.before
           ELSE IF last.op = "close"
                THEN slots[last.handle.slot].mode = "closed" /\ last.handle \in retired
                ELSE slots[last.handle.slot] = [Prior EXCEPT !.value = ~@]
=============================================================================
