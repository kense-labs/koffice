-------------------------- MODULE SdkRoomBatch --------------------------
EXTENDS Naturals, Sequences, FiniteSets
CONSTANT MaxEntries

\* Two ordered operations form a reviewed proposal. Byte labels are
\* abstract. The coordinator publishes a complete journal or none of it.
Original == <<>>
Prefix == <<10>>
Preview == <<10,20>>
Batch(bytes) == [tag |-> "batch", bytes |-> bytes, source |-> 0]
Peer == [tag |-> "peer", bytes |-> <<30>>, source |-> 0]
At(log, n) == IF n = 0 THEN Original ELSE log[n].bytes
Mine(log) == {i \in DOMAIN log : log[i].tag = "batch"}

VARIABLES disk, live, service, phase, input, writable, decision, receipt
vars == <<disk, live, service, phase, input, writable, decision, receipt>>
Init ==
    /\ disk = <<>> /\ live = <<>>
    /\ service = "ready" /\ phase = "new"
    /\ input = "valid" /\ writable = TRUE
    /\ decision = "none" /\ receipt = 0

\* The second command may fail, produce different bytes, or have been
\* submitted without the review envelope. No prefix is yet observable.
Stage ==
    /\ service = "ready" /\ phase = "new"
    /\ input' \in {"valid","invalidTail","wrongBytes","unguarded"}
    /\ phase' = "staged"
    /\ UNCHANGED <<disk, live, service, writable, decision, receipt>>

Revoke ==
    /\ writable
    /\ writable' = FALSE
    /\ UNCHANGED <<disk, live, service, phase, input, decision, receipt>>

OtherEdit ==
    /\ service = "ready" /\ Len(disk) < MaxEntries
    /\ disk' = Append(disk,Peer) /\ live' = disk'
    /\ UNCHANGED <<service, phase, input, writable, decision, receipt>>

\* Restore appends a revision referring to a committed predecessor.
Restore(n) ==
    /\ service = "ready" /\ Len(disk) < MaxEntries
    /\ disk' = Append(disk,[tag |-> "restore", bytes |-> At(disk,n), source |-> n])
    /\ live' = disk'
    /\ UNCHANGED <<service, phase, input, writable, decision, receipt>>

Commit(durable) ==
    /\ phase = "staged" /\ service = "ready"
    /\ LET allowed == /\ writable = TRUE
                      /\ Len(live) = 0
                      /\ input /= "unguarded"
                      /\ input /= "invalidTail"
                      /\ input /= "wrongBytes"
                      /\ durable = TRUE
           audit == IF ~writable THEN "revoked" ELSE IF Len(disk) > 0 THEN "stale"
                    ELSE IF ~durable THEN "failed" ELSE input
       IN /\ decision' = audit
          /\ disk' = IF allowed THEN Append(disk, Batch(Preview)) ELSE disk
          /\ live' = disk'
    /\ phase' = "unknown"
    /\ UNCHANGED <<service, input, writable, receipt>>

\* Only the transport can repeat a write. It must use the same identity
\* and base, and an existing receipt must not append another revision.
Redeliver ==
    /\ service = "ready" /\ phase = "unknown" /\ writable
    /\ Mine(live) /= {} /\ Len(disk) < MaxEntries
    /\ disk' = IF Mine(live) = {} THEN Append(disk,Batch(Preview)) ELSE disk
    /\ live' = disk'
    /\ UNCHANGED <<service, phase, input, writable, decision, receipt>>

Lookup ==
    /\ service = "ready" /\ phase = "unknown" /\ writable = TRUE
    /\ receipt' = IF 1 \in Mine(live) THEN 1 ELSE 0
    /\ phase' = "answered"
    /\ UNCHANGED <<service, disk, live, input, writable, decision>>

Crash ==
    /\ service = "ready"
    /\ service' = "down"
    /\ live' = <<>>
    /\ phase' = IF phase = "staged" THEN "unknown" ELSE phase
    /\ UNCHANGED <<disk, input, writable, decision, receipt>>

\* Corruption is a malformed tail or a replay digest mismatch. These
\* cases must not publish a valid-looking subset of the journal.
Restart(fault) ==
    /\ service = "down"
    /\ LET valid == fault = "none"
       IN /\ service' = IF valid THEN "ready" ELSE "rejected"
          /\ live' = IF valid THEN disk ELSE <<>>
    /\ UNCHANGED <<disk, phase, input, writable, decision, receipt>>

Next == Stage \/ Revoke \/ OtherEdit \/ Redeliver \/ Lookup \/ Crash
        \/ (\E n \in 0..Len(disk) : Restore(n))
        \/ (\E d \in BOOLEAN : Commit(d))
        \/ (\E f \in {"none","truncated","digestMismatch"} : Restart(f))
        \/ UNCHANGED vars
Spec == Init /\ [][Next]_vars

AtomicBatch == \A i \in Mine(disk) : disk[i].bytes = Preview
OnceOnly == Cardinality(Mine(disk)) <= 1
CurrentBase == Mine(disk) /= {} => decision /= "stale"
CurrentGrant == Mine(disk) /= {} => decision /= "revoked"
DurableOnly == Mine(disk) /= {} => decision /= "failed"
GuardRequired == Mine(disk) /= {} => decision /= "unguarded"
NoFailedPrefix == Mine(disk) /= {} => decision /= "invalidTail"
ExactOutput == Mine(disk) /= {} => decision /= "wrongBytes"
HistoryPreserved == service = "ready" => live = disk
NoRejectedHistory == service /= "ready" => live = <<>>
OriginalReceipt == phase = "answered" => receipt = IF Mine(disk) = {} THEN 0 ELSE 1
WholeRestore == \A i \in DOMAIN disk : disk[i].tag = "restore" =>
    (disk[i].source < i /\ disk[i].bytes = At(disk,disk[i].source))
TypeOK == Len(disk) <= MaxEntries /\ writable \in BOOLEAN
          /\ phase \in {"new","staged","unknown","answered"}
          /\ service \in {"ready","down","rejected"} /\ receipt \in 0..MaxEntries
=============================================================================
