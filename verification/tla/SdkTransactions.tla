-------------------------- MODULE SdkTransactions --------------------------
EXTENDS Naturals, Sequences
CONSTANT MaxRevision

\* One writable document. Each batch writes two fields. A new pair receives
\* the identity of its commit revision. Undo and redo reuse an old content
\* identity, while the revision of the session continues to advance.
VARIABLES doc, staged, exported, last
vars == <<doc, staged, exported, last>>
NoExport == MaxRevision + 1
Receipt(action, ok) == [action |-> action, accepted |-> ok, before |-> doc,
                        first |-> staged, ticket |-> exported]

Init ==
    /\ doc = [rev |-> 0, history |-> <<0>>, pos |-> 1, cells |-> <<0, 0>>,
              saved |-> 0, dirty |-> FALSE]
    /\ staged = 0
    /\ exported = NoExport
    /\ last = Receipt("init", FALSE)

\* Stage the first field privately. A history move may invalidate this batch
\* before its second field is validated.
Stage ==
    /\ staged = 0 /\ doc.rev < MaxRevision
    /\ staged' = doc.rev + 1
    /\ last' = Receipt("stage", FALSE)
    /\ UNCHANGED <<doc, exported>>

Finish(valid) ==
    /\ staged /= 0
    /\ LET ok == valid /\ staged = doc.rev + 1
           prefix == SubSeq(doc.history, 1, doc.pos)
       IN /\ doc' = IF ok THEN [doc EXCEPT !.rev = @ + 1,
                           !.history = Append(prefix, staged), !.pos = @ + 1,
                           !.cells = <<staged, staged>>, !.dirty = TRUE]
                    ELSE doc
          /\ last' = Receipt(IF valid THEN "commit" ELSE "invalid", ok)
    /\ staged' = 0
    /\ UNCHANGED exported

Move(pos) ==
    /\ doc.rev < MaxRevision
    /\ pos + 1 = doc.pos \/ pos = doc.pos + 1
    /\ LET id == doc.history[pos]
       IN doc' = [doc EXCEPT !.rev = @ + 1, !.pos = pos, !.cells = <<id, id>>,
                             !.dirty = (id /= doc.saved)]
    /\ last' = Receipt(IF pos < doc.pos THEN "undo" ELSE "redo", TRUE)
    /\ UNCHANGED <<staged, exported>>

\* Export returns bytes for a specific revision. Editing may proceed while
\* the caller persists them. Only a matching acknowledgment marks saved.
\* exported tracks a possible receipt in flight at the caller even if the
\* runtime has already invalidated its own ticket on an intervening edit.
Export ==
    /\ exported' = doc.rev
    /\ last' = Receipt("export", FALSE)
    /\ UNCHANGED <<doc, staged>>

Acknowledge(r) ==
    LET ok == r = exported /\ r = doc.rev
    IN /\ doc' = IF ok THEN [doc EXCEPT !.saved = doc.history[doc.pos],
                                        !.dirty = FALSE] ELSE doc
       /\ exported' = IF ok THEN NoExport ELSE exported
       /\ last' = [action |-> "ack", accepted |-> ok, before |-> doc,
                   first |-> staged, ticket |-> exported, revision |-> r]
       /\ UNCHANGED staged

Next ==
    \/ Stage
    \/ \E valid \in BOOLEAN : Finish(valid)
    \/ \E pos \in DOMAIN doc.history : Move(pos)
    \/ Export
    \/ \E r \in 0..MaxRevision : Acknowledge(r)
Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ doc.rev \in 0..MaxRevision
    /\ doc.history \in Seq(0..doc.rev) /\ Len(doc.history) <= doc.rev + 1
    /\ doc.pos \in DOMAIN doc.history /\ doc.history[1] = 0
    /\ doc.saved \in 0..doc.rev /\ doc.dirty \in BOOLEAN
    /\ staged \in 0..MaxRevision /\ exported \in 0..NoExport

Old == last.before
Ack == last.action = "ack"
StaleAckRejected == Ack /\ last.revision /= Old.rev => ~last.accepted
ExportRequired == Ack /\ last.ticket /= last.revision => ~last.accepted
Acknowledged ==
    Ack /\ last.ticket = Old.rev /\ last.revision = Old.rev
    => last.accepted /\ doc = [Old EXCEPT !.saved = Old.history[Old.pos], !.dirty = FALSE]
StaleBatchRejected == last.action = "commit" /\ last.first /= Old.rev + 1 => ~last.accepted
AtomicBatch ==
    /\ ~last.accepted => doc = Old
    /\ last.action = "invalid" => ~last.accepted
    /\ last.action = "commit" /\ last.first = Old.rev + 1 =>
        /\ last.accepted
        /\ doc.cells = <<last.first, last.first>>
        /\ doc.history = Append(SubSeq(Old.history, 1, Old.pos), last.first)
        /\ doc.pos = Old.pos + 1
MonotoneRevision ==
    doc.rev = IF last.accepted /\ ~Ack THEN Old.rev + 1 ELSE Old.rev
UndoRedo ==
    /\ doc.cells = <<doc.history[doc.pos], doc.history[doc.pos]>>
    /\ \A j \in 2..Len(doc.history) : doc.history[j-1] < doc.history[j]
    /\ ~Ack => doc.saved = Old.saved
    /\ last.action \in {"undo", "redo"} =>
        /\ doc.history = Old.history /\ doc.saved = Old.saved
        /\ IF last.action = "undo" THEN doc.pos + 1 = Old.pos ELSE doc.pos = Old.pos + 1
DirtyByIdentity == doc.dirty = (doc.history[doc.pos] /= doc.saved)
=============================================================================
