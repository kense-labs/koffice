------------------------- MODULE SdkAssignedReview -------------------------
EXTENDS Naturals
CONSTANT MaxReassignments

\* One delayed review round trip. The actor (11), assigned reviewer (21)
\* and authenticated room submitter (31) have different responsibilities.
\* Digests are opaque equality labels represented by their input tuples.
\* Authentication and the digest primitive are outside this model.
Scope == [tenant |-> 1, document |-> 2, session |-> 3]
Destinations == {Scope} \cup {[Scope EXCEPT ![k] = @ + 1] : k \in DOMAIN Scope}
Render(source, operation) == <<source, operation>>
Binding ==
    [tenant |-> Scope.tenant, document |-> Scope.document, session |-> Scope.session,
     proposal |-> 4, nonce |-> 5, base |-> 0, roomBase |-> 7, actor |-> 11,
     reviewer |-> 21, submitter |-> 31, expires |-> 1, source |-> 6, operation |-> 8]
ReviewDigest(fields) == <<fields, Render(fields.source, fields.operation)>>
Expected == ReviewDigest(Binding)

\* Exercise a callback for each foreign binding independently, and one
\* where only the reviewed bytes differ. Legacy decide passes no identity.
Digests ==
    {Expected, <<Binding, Render(Binding.source, 9)>>}
    \cup {ReviewDigest([Binding EXCEPT ![k] = @ + 1]) : k \in DOMAIN Binding}
Legacy == [legacy |-> TRUE, reviewer |-> 0, digest |-> <<>>]
Callbacks ==
    {Legacy} \cup [legacy : {FALSE}, reviewer : {11, 21, 22, 31}, digest : Digests]

VARIABLES phase, decision, changes, server, receipt
vars == <<phase, decision, changes, server, receipt>>

\* changes preserves invalidation history, including a reassignment back to
\* the original reviewer and a revocation followed by a new grant.
Init ==
    /\ phase = "pending"
    /\ decision = Legacy
    /\ changes = [assignments |-> 0, permission |-> 0, expired |-> FALSE, rev |-> Binding.base]
    /\ server = [revision |-> Binding.roomBase, login |-> Binding.submitter, content |-> <<Binding.source>>]
    /\ receipt = [applied |-> FALSE]

Review(msg) ==
    /\ phase = "pending"
    /\ LET ok == IF msg.legacy THEN FALSE
                 ELSE msg.reviewer = Binding.reviewer /\ msg.digest = Expected
       IN phase' = IF ok THEN "approved" ELSE "rejected"
    /\ decision' = msg
    /\ UNCHANGED <<changes, server, receipt>>

Reassign ==
    /\ changes.assignments < MaxReassignments
    /\ changes' = [changes EXCEPT !.assignments = @ + 1]
    /\ UNCHANGED server
Permission ==
    /\ changes.permission < 2
    /\ changes' = [changes EXCEPT !.permission = @ + 1]
    /\ UNCHANGED server
Expire ==
    /\ ~changes.expired
    /\ changes' = [changes EXCEPT !.expired = TRUE]
    /\ UNCHANGED server
EditLocal ==
    /\ changes.rev = Binding.base
    /\ changes' = [changes EXCEPT !.rev = @ + 1]
    /\ UNCHANGED server
EditRoom ==
    /\ server.revision = Binding.roomBase
    /\ \E next \in {6, 7} :
        server' = [server EXCEPT !.revision = @ + 1, !.content = <<next>>]
    /\ UNCHANGED changes
ChangeLogin ==
    /\ server.login = Binding.submitter
    /\ server' = [server EXCEPT !.login = 32]
    /\ UNCHANGED changes

Intervene ==
    /\ phase = "approved"
    /\ (Reassign \/ Permission \/ Expire \/ EditLocal \/ EditRoom \/ ChangeLogin)
    /\ UNCHANGED <<phase, decision, receipt>>

\* The server derives the submitter from its current credentials. It
\* independently simulates the submitted command against the current head.
\* A different command or a different source must not pass on a claimed
\* preview alone. The room revision check remains necessary even for an
\* intervening revision whose bytes match the original.
Commit(destination, operation) ==
    /\ phase \in {"pending", "approved", "rejected"}
    /\ LET actual == Render(server.content[1], operation)
           permitted == /\ phase = "approved"
                        /\ destination = Scope
                        /\ changes.assignments = 0
                        /\ changes.permission = 0
                        /\ changes.expired = FALSE
                        /\ Binding.base = changes.rev
                        /\ Binding.submitter = server.login
                        /\ Binding.roomBase = server.revision
                        /\ actual = Expected[2]
       IN /\ server' = IF permitted
                       THEN [server EXCEPT !.revision = @ + 1, !.content = actual]
                       ELSE server
          /\ receipt' = [applied |-> permitted, before |-> server, target |-> destination,
                         reviewed |-> phase = "approved", actual |-> actual]
    /\ phase' = "finished"
    /\ UNCHANGED <<changes, decision>>

Next ==
    \/ \E msg \in Callbacks : Review(msg)
    \/ Intervene
    \/ \E d \in Destinations, op \in {Binding.operation, 9} : Commit(d, op)
    \/ phase = "finished" /\ UNCHANGED vars
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"pending", "approved", "rejected", "finished"}
    /\ changes.assignments \in 0..MaxReassignments /\ changes.permission \in 0..2
    /\ changes.rev \in 0..1 /\ changes.expired \in BOOLEAN
    /\ server.login \in {31, 32} /\ server.revision \in 7..9
LegacyBlocked == phase = "approved" => ~decision.legacy
AssignedReviewer == phase = "approved" => decision.reviewer = 21
BoundDigest == phase = "approved" => decision.digest = <<Binding, <<6, 8>>>>
ValidReviewAccepted ==
    phase = "rejected" => decision.legacy \/ decision.reviewer /= 21
                          \/ decision.digest /= <<Binding, <<6, 8>>>>
Applied == receipt.applied
ExplicitDecision == Applied => receipt.reviewed
SameScope == Applied => receipt.target = Scope
AssignmentFinal == Applied => changes.assignments = 0
NoRevivedGrant == Applied => changes.permission = 0
Unexpired == Applied => ~changes.expired
LocalBase == Applied => changes.rev = 0
AuthenticatedSubmitter == Applied => receipt.before.login = 31
RoomBase == Applied => receipt.before.revision = 7
VerifiedPreview == Applied => server.content = decision.digest[2]
AtomicPublication ==
    /\ phase = "finished" /\ ~Applied => server = receipt.before
    /\ Applied => server.revision = receipt.before.revision + 1
    /\ phase \in {"pending", "approved", "rejected"} =>
        server.revision = Binding.roomBase \/ server.revision = Binding.roomBase + 1
    /\ phase = "finished" /\ receipt.reviewed /\ receipt.target = Scope
       /\ changes = [assignments |-> 0, permission |-> 0, expired |-> FALSE, rev |-> 0]
       /\ receipt.before.login = 31 /\ receipt.before.revision = 7
       /\ receipt.actual = <<6, 8>> => Applied
=============================================================================
