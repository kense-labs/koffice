-------------------------- MODULE SdkAsyncSave --------------------------
EXTENDS Naturals

\* The job takes its snapshot at revision zero. Worker completion makes
\* private data ready. Only the owner's poll may append a revision.
VARIABLES doc, epoch, job, save, remote, bound, saved, observed
vars == <<doc, epoch, job, save, remote, bound, saved, observed>>
Init ==
    /\ doc = 0 /\ epoch = 0 /\ remote = 0 /\ bound = 0 /\ saved = 0
    /\ job = [done |-> FALSE, cancelled |-> FALSE, applied |-> 0]
    /\ save = [phase |-> "idle", base |-> 0, grant |-> 0]
    /\ observed = [accepted |-> FALSE, stale |-> FALSE, revoked |-> FALSE,
                   late |-> FALSE, conflict |-> FALSE, old |-> 0]

Edit ==
    /\ doc < 3 /\ doc' = doc + 1
    /\ UNCHANGED <<epoch, job, save, remote, bound, saved, observed>>
Access ==
    /\ epoch < 2 /\ epoch' = epoch + 1
    /\ UNCHANGED <<doc, job, save, remote, bound, saved, observed>>
Cancel ==
    /\ ~job.done /\ job' = [job EXCEPT !.cancelled = TRUE]
    /\ UNCHANGED <<doc, epoch, save, remote, bound, saved, observed>>
Poll ==
    /\ LET ok == /\ ~job.done /\ ~job.cancelled /\ doc = 0 /\ epoch = 0
       IN  /\ doc' = IF ok THEN doc + 1 ELSE doc
           /\ job' = [job EXCEPT !.done = TRUE, !.applied = IF ok THEN @ + 1 ELSE @]
           /\ observed' = [observed EXCEPT !.accepted = ok, !.stale = doc > 0, !.revoked = epoch > 0]
    /\ UNCHANGED <<epoch, save, remote, bound, saved>>
Begin ==
    /\ save.phase = "idle" /\ epoch /= 1
    /\ save' = [phase |-> "begun", base |-> doc, grant |-> epoch]
    /\ UNCHANGED <<doc, epoch, job, remote, bound, saved, observed>>
Export ==
    /\ save.phase = "begun" /\ save.base = doc /\ save.grant = epoch
    /\ save' = [save EXCEPT !.phase = "exported"]
    /\ UNCHANGED <<doc, epoch, job, remote, bound, saved, observed>>
OtherWriter ==
    /\ remote < 2 /\ remote' = remote + 1
    /\ UNCHANGED <<doc, epoch, job, save, bound, saved, observed>>
Finish ==
    /\ save.phase \in {"begun", "exported"}
    /\ LET ok == /\ save.phase = "exported" /\ remote = bound
       IN  /\ remote' = IF ok THEN remote + 1 ELSE remote
           /\ bound' = IF ok THEN remote + 1 ELSE bound
           /\ saved' = IF ok THEN save.base ELSE saved
           /\ save' = [save EXCEPT !.phase = IF ok THEN "saved" ELSE "rejected"]
           /\ observed' = [observed EXCEPT !.late = doc > save.base, !.conflict = remote /= bound, !.old = saved]
    /\ UNCHANGED <<doc, job, epoch>>
Next == Edit \/ Access \/ Cancel \/ Poll \/ Begin \/ Export \/ OtherWriter \/ Finish
Spec == Init /\ [][Next]_vars

Cancellation == job.cancelled => job.applied = 0
StaleRejected == observed.accepted => ~observed.stale
RevocationFinal == observed.accepted => ~observed.revoked
AtomicPublish == job.applied <= 1 /\ job.applied <= doc
HonestSave == save.phase = "saved" => saved = save.base
ConflictProtected == observed.conflict => save.phase = "rejected"
RejectedUnchanged == save.phase = "rejected" => saved = observed.old
LateStillDirty == save.phase = "saved" /\ observed.late => saved < doc
NoFutureAck == saved <= doc /\ bound <= remote
=============================================================================
