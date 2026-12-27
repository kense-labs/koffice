------------------------ MODULE WorkspaceRoomRanges ------------------------
EXTENDS Naturals, Sequences
CONSTANTS MaxRev, Sheets, Origins, Sizes

\* A fresh operation ID on an authenticated sheet. This model checks only
\* revision admission. Validation, persistence and deduplication are separate.
\* Fill and paste have identical extent semantics. A 1x1 box also models
\* the cells touched by a legacy single-cell event.
Boxes == [sheet : Sheets, row : Origins, col : Origins, rows : Sizes, cols : Sizes]
Restore == [sheet |-> 0, row |-> 0, col |-> 0, rows |-> 0, cols |-> 0]
Entries == Boxes \cup {Restore}

\* room.extent decodes a one-based packed length. The left/top origins
\* are zero-based. Right/bottom edges are excluded by room_host.conflicts.
Pack(h, w) == (h - 1) * 1024 + w
Height(d) == ((d - 1) \div 1024) + 1
Width(d) == ((d - 1) % 1024) + 1
Bottom(b) == b.row + Height(Pack(b.rows, b.cols))
Right(b) == b.col + Width(Pack(b.rows, b.cols))
Blocks(prior, edit) ==
    IF prior = Restore THEN TRUE
    ELSE /\ prior.sheet = edit.sheet
         /\ prior.row < Bottom(edit) /\ Bottom(prior) > edit.row
         /\ prior.col < Right(edit) /\ Right(prior) > edit.col

VARIABLES log, base, request, verdict
vars == <<log, base, request, verdict>>
Init ==
    /\ log = <<>>
    /\ base = 0
    /\ request = Restore
    /\ verdict = "idle"

\* Build every possible committed prefix, including a restore at either
\* position. A request may have observed any prefix of that history.
Commit ==
    /\ verdict = "idle"
    /\ Len(log) < MaxRev
    /\ \E entry \in Entries : log' = Append(log, entry)
    /\ UNCHANGED <<base, request, verdict>>

Check ==
    /\ verdict = "idle"
    /\ base' \in 0..(Len(log) + 1)
    /\ request' \in Boxes
    /\ verdict' = IF base' > Len(log)
                  THEN "invalid_request"
                  ELSE IF \E i \in (base' + 1)..Len(log) : Blocks(log[i], request')
                       THEN "revision_conflict"
                       ELSE "pass"
    /\ UNCHANGED log

Next == Commit \/ Check \/ (verdict /= "idle" /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ log \in Seq(Entries) /\ Len(log) <= MaxRev
    /\ base \in 0..(Len(log) + 1)
    /\ request \in Entries
    /\ verdict \in {"idle", "pass", "revision_conflict", "invalid_request"}

\* Independent oracle. Enumerate cells directly from unencoded dimensions
\* and compare sets, without using endpoint inequalities or packed lengths.
Cells(b) ==
    {<<b.sheet, b.row + y, b.col + x>> :
        y \in 0..(b.rows - 1), x \in 0..(b.cols - 1)}
Unseen == {i \in DOMAIN log : i > base}
Changed == UNION {Cells(log[i]) : i \in Unseen}
Restored == \E i \in Unseen : log[i] = Restore
Checked == verdict /= "idle"
FutureRejected == Checked /\ base > Len(log) => verdict = "invalid_request"
RestoreBarrier == Checked /\ Restored => verdict = "revision_conflict"
OverlapRejected ==
    Checked /\ Cells(request) \cap Changed /= {} => verdict = "revision_conflict"
DisjointAllowed ==
    Checked /\ base <= Len(log) /\ ~Restored /\ Cells(request) \cap Changed = {}
    => verdict = "pass"
=============================================================================
