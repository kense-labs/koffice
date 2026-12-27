---------------------------- MODULE SdkProposal ----------------------------
EXTENDS Naturals
CONSTANTS MaxRevision, MaxProposal, MaxGrant

\* One host, one session, arbitrarily delayed requests for issued proposal
\* IDs. Each ID names immutable staged bytes. Keep a caller's old proposal
\* metadata even when the runtime drops it. Losing write permission and
\* regaining it starts a new grant, never reviving the old authorization.
VARIABLES doc, proposal, writable, grant, last
vars == <<doc, proposal, writable, grant, last>>
Receipt(action, id, ok) ==
    [action |-> action, requested |-> id, accepted |-> ok,
     before |-> doc, candidate |-> proposal]

Init ==
    /\ doc = [rev |-> 0, content |-> 0]
    /\ proposal = [id |-> 0, base |-> 0, issued |-> 0, expired |-> FALSE, status |-> "none"]
    /\ writable = TRUE /\ grant = 1
    /\ last = Receipt("init", 0, FALSE)

Current ==
    /\ proposal.status \in {"pending", "approved"}
    /\ writable /\ grant = proposal.issued
    /\ doc.rev = proposal.base /\ ~proposal.expired

Propose ==
    /\ writable /\ ~Current /\ proposal.id < MaxProposal
    /\ proposal' = [id |-> proposal.id + 1, base |-> doc.rev, issued |-> grant,
                    expired |-> FALSE, status |-> "pending"]
    /\ last' = Receipt("propose", proposal.id + 1, TRUE)
    /\ UNCHANGED <<doc, writable, grant>>

Preview ==
    /\ Current
    /\ last' = Receipt("preview", proposal.id, TRUE)
    /\ doc' = doc
    /\ UNCHANGED <<proposal, writable, grant>>

\* Only an explicit decision by the trusted host can grant approval.
\* A later rejection is also allowed after an earlier approval.
Decide(approve) ==
    /\ Current
    /\ ~approve \/ proposal.status = "pending"
    /\ proposal' = [proposal EXCEPT !.status = IF approve THEN "approved" ELSE "cancelled"]
    /\ last' = Receipt(IF approve THEN "approve" ELSE "cancel", proposal.id, TRUE)
    /\ UNCHANGED <<doc, writable, grant>>

\* Crossing the TTL boundary is irreversible for this proposal.
Expire ==
    /\ Current
    /\ proposal' = [proposal EXCEPT !.expired = TRUE]
    /\ last' = Receipt("expire", proposal.id, TRUE)
    /\ UNCHANGED <<doc, writable, grant>>

Permission ==
    /\ writable \/ grant < MaxGrant
    /\ writable' = ~writable
    /\ grant' = IF writable THEN grant ELSE grant + 1
    /\ last' = Receipt("permission", 0, TRUE)
    /\ UNCHANGED <<doc, proposal>>

\* An ordinary edit or history movement invalidates the base revision.
OtherEdit ==
    /\ writable /\ doc.rev < MaxRevision
    /\ doc' = [rev |-> doc.rev + 1, content |-> 0]
    /\ last' = Receipt("edit", 0, TRUE)
    /\ UNCHANGED <<proposal, writable, grant>>

Apply(id) ==
    /\ doc.rev < MaxRevision
    /\ LET ok == /\ proposal.status = "approved"
                 /\ id = proposal.id
                 /\ writable /\ proposal.issued = grant
                 /\ proposal.base = doc.rev /\ ~proposal.expired
       IN /\ doc' = IF ok THEN [rev |-> doc.rev + 1, content |-> proposal.id] ELSE doc
          /\ proposal' = IF ok THEN [proposal EXCEPT !.status = "used"] ELSE proposal
          /\ last' = Receipt("apply", id, ok)
    /\ UNCHANGED <<writable, grant>>

Next ==
    \/ Propose \/ Preview \/ Expire \/ Permission \/ OtherEdit
    \/ \E decision \in BOOLEAN : Decide(decision)
    \/ \E id \in 1..proposal.id : Apply(id)
    \/ UNCHANGED vars
Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ doc.rev \in 0..MaxRevision /\ doc.content \in 0..MaxProposal
    /\ writable \in BOOLEAN /\ grant \in 1..MaxGrant
    /\ proposal.id \in 0..MaxProposal /\ proposal.base \in 0..doc.rev
    /\ proposal.issued \in 0..grant /\ proposal.expired \in BOOLEAN
    /\ proposal.status \in {"none", "pending", "approved", "cancelled", "used"}

Old == last.candidate
Applied == last.action = "apply" /\ last.accepted
PreviewPure == last.action = "preview" => doc = last.before /\ proposal = Old
ExplicitApproval ==
    /\ Applied => Old.status = "approved"
    /\ proposal.status = "approved" /\ Old.status /= "approved" => last.action = "approve"
CorrectProposal == Applied => last.requested = Old.id
WritePermission == Applied => writable
RevocationFinal == Applied => Old.issued = grant
CurrentBase == Applied => Old.base = last.before.rev
WithinTTL == Applied => ~Old.expired
Publication ==
    /\ last.action /= "edit" /\ ~Applied => doc = last.before
    /\ last.action = "apply" /\ ~last.accepted => proposal = Old
    /\ Applied => doc = [rev |-> last.before.rev + 1, content |-> Old.id]
                  /\ proposal.status = "used"
    /\ last.action = "apply" /\ last.requested = Old.id /\ Old.status = "approved"
       /\ writable /\ grant = Old.issued /\ last.before.rev = Old.base /\ ~Old.expired
       => last.accepted
=============================================================================
