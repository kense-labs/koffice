------------------------ MODULE WorkspaceRoomAccess ------------------------
EXTENDS Naturals

\* One member projection of the ACL checked in room_host.respond. Other
\* actors and the unique owner are implicit. A removed member has no key,
\* and an unreadable or malformed file has no valid snapshot. Tokens stand
\* for distinct credential identities, not cryptographic material.
Roles == {"owner", "edit", "comment", "view"}
Tokens == {1, 2}
Absent == [role |-> "absent", key |-> 0]
Members == [role : Roles, key : Tokens] \cup {Absent}
Files == [ok : {TRUE}, member : Members] \cup {[ok |-> FALSE, member |-> Absent]}
Reads == {"fetch", "sync"}
Operations == Reads \cup {"comment", "edit", "restore"}
Packets == [key : Tokens, op : Operations]

\* Assume a well-formed packet on the correct session. "pass" means only
\* that authorization passed. Deduplication and journal checks happen later.
VARIABLES file, cache, packet, result
vars == <<file, cache, packet, result>>
Init ==
    /\ cache = [role |-> "edit", key |-> 1]
    /\ file = [ok |-> TRUE, member |-> cache]
    /\ packet \in Packets
    /\ result = "pending"

\* An administrator may replace the file even after a packet was queued.
ChangeFile ==
    /\ result = "pending"
    /\ file' \in Files
    /\ UNCHANGED <<cache, packet, result>>

Can(role, op) ==
    CASE op \in Reads -> TRUE
      [] op = "restore" -> role = "owner"
      [] op = "comment" -> role \in {"owner", "edit", "comment"}
      [] OTHER -> role \in {"owner", "edit"}

\* Linearize authorization at the file read. On read failure the previous
\* in-memory members may remain, but cannot authorize this packet.
Respond ==
    /\ result = "pending"
    /\ LET loaded == IF file.ok THEN file.member ELSE cache
       IN /\ cache' = loaded
          /\ result' = CASE ~file.ok -> "access_denied"
                         [] file.ok /\ packet.key /= loaded.key -> "access_denied"
                         [] OTHER -> IF Can(loaded.role, packet.op)
                                     THEN "pass" ELSE "permission_denied"
    /\ UNCHANGED <<file, packet>>

\* Requests (including retries with an old token) reuse the same host.
Receive ==
    /\ result /= "pending"
    /\ result' = "pending"
    /\ packet' \in Packets
    /\ UNCHANGED <<file, cache>>

Next == ChangeFile \/ Respond \/ Receive
Spec == Init /\ [][Next]_vars
TypeOK ==
    /\ file \in Files
    /\ cache \in Members
    /\ packet \in Packets
    /\ result \in {"pending", "pass", "access_denied", "permission_denied"}

\* Check against the current directory, independently of the cached role.
Rights(r) == CASE r = "owner" -> Operations
               [] r = "edit" -> Reads \cup {"comment", "edit"}
               [] r = "comment" -> Reads \cup {"comment"}
               [] r = "view" -> Reads
               [] OTHER -> {}
Decided == result /= "pending"
CurrentMember == file.ok /\ packet.key = file.member.key
FreshDirectory == Decided /\ file.ok => cache = file.member
FailClosed == Decided /\ ~file.ok => result = "access_denied"
TokenRequired == Decided /\ file.ok /\ ~CurrentMember => result = "access_denied"
RoleRequired ==
    Decided /\ CurrentMember /\ packet.op \notin Rights(file.member.role)
    => result = "permission_denied"
CurrentRightsGranted ==
    Decided /\ CurrentMember /\ packet.op \in Rights(file.member.role)
    => result = "pass"
=============================================================================
