---------------------------- MODULE WorkspaceRoom ----------------------------
EXTENDS Naturals, Sequences, FiniteSets
CONSTANTS MaxRev, MaxId

\* One authenticated member per role, a serial server, and an arbitrary
\* reader. Text, cell and resolve edits form one permission class. Comment,
\* reply and PDF annotation form a second. A request key is (member, id).
Roles == {"owner", "edit", "comment", "view"}
Writes == {"edit", "comment", "restore"}
Level(r) == CASE r = "owner" -> 4 [] r = "edit" -> 3
              [] r = "comment" -> 1 [] OTHER -> 0
Can(r, k) == CASE k = "sync" -> TRUE
               [] k = "restore" -> r = "owner"
               [] k = "comment" -> Level(r) >= 1
               [] OTHER -> Level(r) >= 3

\* log contains at most one staged entry after its durable prefix.
\* Version zero names the immutable source. The head of an ordinary
\* revision names its new content. A restore reuses a previous head.
VARIABLES log, durable, acknowledged, revision, cursor, applied
vars == <<log, durable, acknowledged, revision, cursor, applied>>

Init ==
    /\ log = <<>>
    /\ durable = 0
    /\ acknowledged = {}
    /\ revision = 0
    /\ cursor = 0
    /\ applied = {}

HeadAt(i) == IF i = 0 THEN 0 ELSE log[i].head
Fresh(actor, id) ==
    \A i \in 1..durable : log[i].actor /= actor \/ log[i].id /= id

Stage(actor, id, kind, target) ==
    /\ Len(log) = durable
    /\ durable < MaxRev
    /\ Can(actor, kind)
    /\ Fresh(actor, id)
    /\ log' = Append(log, [actor |-> actor, id |-> id, kind |-> kind,
          target |-> target, rev |-> durable + 1,
          head |-> IF kind = "restore" THEN HeadAt(target) ELSE durable + 1])
    /\ UNCHANGED <<durable, acknowledged, revision, cursor, applied>>

Persist ==
    /\ durable < Len(log)
    /\ durable' = Len(log)
    /\ UNCHANGED <<log, acknowledged, revision, cursor, applied>>

\* A failed write or restart discards only the uncommitted suffix.
Crash ==
    /\ durable < Len(log)
    /\ log' = SubSeq(log, 1, durable)
    /\ UNCHANGED <<durable, acknowledged, revision, cursor, applied>>

\* A lost response can be retried after any later commit or restore.
\* Replaying the same request returns its existing receipt.
Acknowledge(i) ==
    /\ i <= durable
    /\ acknowledged' = acknowledged \cup {i}
    /\ UNCHANGED <<log, durable, revision, cursor, applied>>

\* The network can offer any persisted event, including gaps and stale
\* duplicates. Only the next contiguous event may change the projection.
Deliver(i) ==
    /\ i = revision + 1
    /\ revision' = log[i].rev
    /\ cursor' = log[i].head
    /\ applied' = applied \cup {i}
    /\ UNCHANGED <<log, durable, acknowledged>>

Next ==
    \/ \E r \in Roles, k \in Writes, id \in 1..MaxId :
        \E t \in (IF k = "restore" THEN 0..durable ELSE {0}) : Stage(r, id, k, t)
    \/ Persist
    \/ Crash
    \/ \E i \in 1..Len(log) : Acknowledge(i)
    \/ \E i \in 1..durable : Deliver(i)
    \/ UNCHANGED vars

Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ durable \in 0..MaxRev
    /\ Len(log) \in durable..(durable + 1)
    /\ Len(log) <= MaxRev
    /\ log \in Seq([actor : Roles, id : 1..MaxId, kind : Writes,
                    target : 0..MaxRev, rev : 1..MaxRev, head : 0..MaxRev])
    /\ revision \in 0..MaxRev
    /\ cursor \in 0..MaxRev

Rights(r) == CASE r = "owner" -> {"sync", "edit", "comment", "restore"}
                [] r = "edit" -> {"sync", "edit", "comment"}
                [] r = "comment" -> {"sync", "comment"}
                [] OTHER -> {"sync"}
Permissions ==
    /\ \A r \in Roles : {k \in Writes \cup {"sync"} : Can(r, k)} = Rights(r)
    /\ \A i \in DOMAIN log : log[i].kind \in Rights(log[i].actor)

Idempotent ==
    Cardinality({<<log[i].actor, log[i].id>> : i \in DOMAIN log}) = Len(log)
DurableAcknowledgments == acknowledged \subseteq 1..durable

\* applied grows by union, so equality with the prefix rules out both
\* decreasing the client's revision and accepting any event after a gap.
OrderedPulls ==
    /\ applied = 1..revision
    /\ revision <= durable
    /\ cursor = HeadAt(revision)
RestoreAppends ==
    \A i \in DOMAIN log :
        /\ log[i].rev = i
        /\ IF log[i].kind = "restore"
           THEN log[i].target < i /\ log[i].head = HeadAt(log[i].target)
           ELSE log[i].head = i
=============================================================================
