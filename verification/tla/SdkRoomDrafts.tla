--------------------------- MODULE SdkRoomDrafts ----------------------------
EXTENDS Naturals, Sequences, FiniteSets
CONSTANT MaxPeers
VARIABLES kind, binding, writable, phase, draft, journal, peers,
          checked, grantAtWrite, reply

vars == <<kind,binding,writable,phase,draft,journal,peers,checked,grantAtWrite,reply>>
Kinds == {"text","cell","formula"}
Bindings == {"valid","wrongActor","wrongRoom","wrongBase","reviewEnvelope"}
Remote == {"separate","overlap","restore","reviewBatch","unknown","idCollision"}
Mine(j) == {i \in DOMAIN j : j[i] = "mine"}
Prefix(j,i) == SubSeq(j,1,i-1)
\* "separate" means a sheet/range outside the target, or a text span for
\* which tracking offsets and checking unique_location both succeeded.
Disjoint(j) == Len(j) = 0 \/
    (kind /= "formula" /\ (\A i \in DOMAIN j : j[i] = "separate"))

\* A host stores a human edit at revision zero. On reconnect its persisted
\* record can have a mismatched identity, predecessor or command envelope.
Init ==
    /\ kind \in Kinds /\ binding \in Bindings
    /\ writable = TRUE /\ phase = "offline" /\ draft = TRUE
    /\ journal = <<>> /\ peers = <<>> /\ checked = 0
    /\ grantAtWrite = FALSE /\ reply = 0

Peer(e) ==
    /\ Len(peers) < MaxPeers
    /\ e = "idCollision" => Mine(journal) = {}
    /\ journal' = Append(journal,e) /\ peers' = Append(peers,e)
    /\ UNCHANGED <<kind,binding,writable,phase,draft,checked,grantAtWrite,reply>>

Revoke ==
    /\ writable /\ writable' = FALSE
    /\ UNCHANGED <<kind,binding,phase,draft,journal,peers,checked,grantAtWrite,reply>>

\* Authenticate before revealing any receipt. A lost acknowledgement must
\* be reconciled even after a later writer edits the very same location.
Resume ==
    /\ phase \in {"offline","unknown"}
    /\ LET authorized == writable /\ binding \notin {"wrongActor","wrongRoom","wrongBase"}
                         /\ binding /= "reviewEnvelope"
           result == IF ~authorized THEN "denied"
                     ELSE IF Mine(journal) /= {} THEN "lookup"
                     ELSE IF Disjoint(journal) THEN "checked" ELSE "conflict"
       IN /\ phase' = result
          /\ checked' = IF result = "checked" THEN Len(journal) ELSE checked
          /\ draft' = IF result = "conflict" THEN TRUE ELSE draft
    /\ UNCHANGED <<kind,binding,writable,journal,peers,grantAtWrite,reply>>

\* A peer write or revocation may occur after pull but before room_submit.
Submit(lost) ==
    /\ phase = "checked"
    /\ LET valid == writable = TRUE /\ Len(journal) = checked
       IN /\ journal' = IF valid THEN Append(journal,"mine") ELSE journal
          /\ phase' = IF ~valid THEN "offline" ELSE IF lost THEN "unknown" ELSE "done"
          /\ grantAtWrite' = IF valid THEN writable ELSE grantAtWrite
          /\ draft' = (~valid \/ lost)
          /\ reply' = IF valid /\ ~lost THEN Len(journal)+1 ELSE 0
    /\ UNCHANGED <<kind,binding,writable,peers,checked>>

\* A retry reads the original operation number, never the latest peer head.
Lookup ==
    /\ phase = "lookup"
    /\ LET rev == CHOOSE i \in Mine(journal) : TRUE
       IN /\ phase' = IF writable THEN "done" ELSE "denied"
          /\ reply' = IF writable THEN rev ELSE 0
          /\ draft' = ~writable
          /\ journal' = IF Mine(journal) = {} THEN Append(journal,"mine") ELSE journal
    /\ UNCHANGED <<kind,binding,writable,peers,checked,grantAtWrite>>

Next == Resume \/ Lookup \/ Revoke \/ (\E lost \in BOOLEAN : Submit(lost))
        \/ (\E e \in Remote : Peer(e)) \/ UNCHANGED vars
Spec == Init /\ [][Next]_vars

OnceOnly == Cardinality(Mine(journal)) <= 1
IdentityBound == Mine(journal) /= {} => binding \notin {"wrongActor","wrongRoom","wrongBase"}
NoReviewBypass == Mine(journal) /= {} => binding /= "reviewEnvelope"
GrantRequired == Mine(journal) /= {} => grantAtWrite
NoStaleWrite == \A i \in Mine(journal) : checked = i-1
SafeMerge == \A i \in Mine(journal) :
    (i = 1 \/ (kind \in {"text","cell"} /\
              (\A e \in DOMAIN Prefix(journal,i) : journal[e] = "separate")))
DraftRetained == draft = (phase /= "done")
PeerHistory == SelectSeq(journal,LAMBDA e: e /= "mine") = peers
ConflictUnpublished == phase = "conflict" => journal = peers /\ ~Disjoint(peers)
ReceiptExact == IF phase = "done" THEN reply \in Mine(journal) ELSE reply = 0
TypeOK == /\ Len(peers) <= MaxPeers /\ writable \in BOOLEAN /\ draft \in BOOLEAN
          /\ phase \in {"offline","denied","conflict","checked","unknown","lookup","done"}
          /\ kind \in Kinds /\ binding \in Bindings /\ reply \in 0..(MaxPeers+1)
=============================================================================
