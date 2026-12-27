------------------------- MODULE SdkRoomReceipt -------------------------
EXTENDS Naturals, Sequences, FiniteSets
CONSTANT MaxEntries

\* A reviewed write starts from a fixed room prefix. The server has made
\* its durable decision by the time an authoritative response is queried.
\* The project models validation before submission in SdkAssignedReview.
Base == 7
Mine == [author |-> 31, operation |-> 8, output |-> 15]
Others == {[Mine EXCEPT !.author = 32], [Mine EXCEPT !.operation = 9]}

VARIABLES phase, journal, pending, sends, answer, receipt
vars == <<phase, journal, pending, sends, answer, receipt>>
Written == {i \in DOMAIN journal : journal[i] = Mine}
Init ==
    /\ phase = "approved"
    /\ journal = <<>>
    /\ pending = TRUE
    /\ sends = 0
    /\ answer = "none"
    /\ receipt = 0

\* A lost response is possible both after a durable append and after a
\* request that did not reach the server. The client cannot tell them apart.
Send ==
    /\ phase = "approved"
    /\ journal' \in {<<Mine>>, <<>>}
    /\ phase' = "sent"
    /\ sends' = sends + 1
    /\ UNCHANGED <<pending, answer, receipt>>

ConcurrentWrite ==
    /\ phase \in {"sent", "unknown"}
    /\ Len(journal) < MaxEntries
    /\ \E other \in Others : journal' = Append(journal, other)
    /\ UNCHANGED <<phase, pending, sends, answer, receipt>>

\* Unknown is retryable even if permission has changed. Retry reads the
\* authenticated log and never sends the operation a second time.
Observe(access) ==
    /\ phase \in {"sent", "unknown"}
    /\ LET available == access = "authorized"
           match == {i \in DOMAIN journal : journal[i].author = Mine.author
                         /\ journal[i].operation = Mine.operation
                         /\ journal[i].output = Mine.output}
           found == 1 \in match
           revision == Base + 1
       IN /\ phase' = IF ~available THEN "unknown"
                      ELSE IF found THEN "confirmed" ELSE "cancelled"
          /\ pending' = ~available
          /\ receipt' = IF available /\ found THEN revision ELSE 0
          /\ answer' = IF access = "authorized"
                       THEN IF Written = {} THEN "absent" ELSE "present"
                       ELSE access
    /\ sends' = sends
    /\ journal' = journal

\* Subsequent applications of the consumed proposal are stale.
RetryConsumed ==
    /\ phase \in {"confirmed", "cancelled"}
    /\ UNCHANGED vars
Next == Send \/ ConcurrentWrite \/ RetryConsumed
        \/ \E access \in {"authorized", "unavailable", "denied"} : Observe(access)
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"approved", "sent", "unknown", "confirmed", "cancelled"}
    /\ pending \in BOOLEAN /\ receipt \in 0..(Base + MaxEntries)
    /\ Len(journal) <= MaxEntries
    /\ \A i \in DOMAIN journal : journal[i] \in Others \cup {Mine}
    /\ answer \in {"none", "absent", "present", "unavailable", "denied"}
LookupOnly == sends <= 1
AtMostOnce == Cardinality(Written) <= 1
UncertainRetained == answer \in {"unavailable", "denied"} => (phase = "unknown" /\ pending)
ExactReceipt == phase = "confirmed" => (Written = {1} /\ answer = "present")
OriginalRevision == phase = "confirmed" => receipt = Base + 1
AbsenceRequired == phase = "cancelled" => (Written = {} /\ answer = "absent")
DefinitiveResult ==
    /\ (answer = "absent" => phase = "cancelled")
    /\ (answer = "present" => phase = "confirmed")
    /\ (phase /= "confirmed" => receipt = 0)
    /\ (pending = (phase \in {"approved", "sent", "unknown"}))
=============================================================================
