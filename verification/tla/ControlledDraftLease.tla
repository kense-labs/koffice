----------------------- MODULE ControlledDraftLease --------------------------
EXTENDS Integers

\* One controlled room, actor, operation ID and stored human draft. The
\* cached grant is the last authenticated result, not current server policy.
\* The two clocks are samples relative to the grant start. A negative sample
\* blocks this call; no irreversible local clock fault is assumed.
CONSTANT TTL
Policies == {"disabled","viewer","allowed"}
Channels == {"CONTROL1","legacy","wrongActor","plainRoom"}
Samples == (-1)..TTL
VARIABLES policy, grant, wall, mono, online, phase, stored, writes, ack,
          began, sealed, checked, committed
vars == <<policy,grant,wall,mono,online,phase,stored,writes,ack,
          began,sealed,checked,committed>>
Clock == [wall |-> wall, mono |-> mono]
Check == [role |-> grant, clock |-> Clock]
EmptyCheck == [role |-> "init", clock |-> [wall |-> 0, mono |-> 0]]
EmptyAuth == [auth |-> "init", binding |-> "init"]
Live == grant /= "disabled" /\ grant /= "viewer"
        /\ wall >= 0 /\ mono >= 0
        /\ wall < TTL /\ mono < TTL

Init ==
    /\ policy = "disabled" /\ grant = "disabled" /\ online = TRUE
    /\ wall = 0 /\ mono = 0 /\ phase = "empty" /\ stored = FALSE
    /\ writes = 0 /\ ack = FALSE
    /\ began = EmptyCheck /\ sealed = EmptyCheck /\ checked = EmptyAuth /\ committed = FALSE

ChangePolicy ==
    /\ policy' \in Policies
    /\ UNCHANGED <<grant,wall,mono,online,phase,stored,writes,ack,
                   began,sealed,checked,committed>>

Network ==
    /\ online' = ~online
    /\ UNCHANGED <<policy,grant,wall,mono,phase,stored,writes,ack,
                   began,sealed,checked,committed>>

\* Permit asymmetric changes, e.g. a sleeping device, exact expiry or rollback.
Sample ==
    /\ wall' \in Samples /\ mono' \in Samples
    /\ UNCHANGED <<policy,grant,online,phase,stored,writes,ack,
                   began,sealed,checked,committed>>

Refresh ==
    /\ online /\ phase = "empty"
    /\ grant' = policy /\ wall' = 0 /\ mono' = 0
    /\ UNCHANGED <<policy,online,phase,stored,writes,ack,
                   began,sealed,checked,committed>>

BeginPrepare ==
    /\ phase = "empty" /\ Live
    /\ phase' = "preparing" /\ began' = Check
    /\ UNCHANGED <<policy,grant,wall,mono,online,stored,writes,ack,
                   sealed,checked,committed>>

\* room_prepare validates again after serialization and before returning bytes.
FinishPrepare ==
    /\ phase = "preparing"
    /\ LET publish == Live
       IN /\ phase' = IF publish THEN "stored" ELSE "empty"
          /\ stored' = publish
          /\ sealed' = IF publish THEN Check ELSE EmptyCheck
    /\ UNCHANGED <<policy,grant,wall,mono,online,writes,ack,
                   began,checked,committed>>

\* room_resume uses a new authenticated pull; an expired *local* grant
\* cannot discard a saved record. A prior append may have lost its reply.
Resume(channel) ==
    /\ phase = "stored" /\ online
    /\ LET valid == channel = "CONTROL1" /\ policy = "allowed"
           found == writes = 1
       IN /\ phase' = IF ~valid THEN "stored" ELSE IF found THEN "done" ELSE "checked"
          /\ grant' = IF valid THEN policy ELSE "disabled"
          /\ checked' = IF valid THEN [auth |-> policy, binding |-> channel] ELSE EmptyAuth
          /\ ack' = (valid /\ found)
          /\ stored' = ~(valid /\ found)
    /\ wall' = 0 /\ mono' = 0
    /\ UNCHANGED <<policy,online,writes,began,sealed,committed>>

\* Simulate a disconnect or revocation after pull but before durable append.
AppendDraft(lost) ==
    /\ phase = "checked"
    /\ LET accept == online /\ policy = "allowed"
       IN /\ writes' = IF accept THEN writes + 1 ELSE writes
          /\ committed' = IF accept THEN (online /\ policy = "allowed") ELSE committed
          /\ ack' = (accept /\ ~lost)
          /\ stored' = (~accept \/ lost)
          /\ phase' = IF accept /\ ~lost THEN "done" ELSE "stored"
    /\ UNCHANGED <<policy,grant,wall,mono,online,began,sealed,checked>>

Next == ChangePolicy \/ Network \/ Sample \/ Refresh \/ BeginPrepare \/ FinishPrepare
        \/ (\E channel \in Channels : Resume(channel))
        \/ (\E lost \in BOOLEAN : AppendDraft(lost))
Spec == Init /\ [][Next]_vars

DefaultDeny == began.role /= "init" => began.role /= "disabled"
EditorRequired == began.role /= "init" => began.role /= "viewer"
NoWallRollback == began.role /= "init" => began.clock.wall >= 0
NoMonoRollback == began.role /= "init" => began.clock.mono >= 0
WallExpiry == began.role /= "init" => began.clock.wall < TTL
MonoExpiry == began.role /= "init" => began.clock.mono < TTL
RecheckBeforeOutput == sealed.role /= "init" =>
    sealed.role = "allowed" /\ sealed.clock.wall \in 0..(TTL-1) /\ sealed.clock.mono \in 0..(TTL-1)
FreshPull == checked.auth /= "init" => checked.auth = "allowed"
ControlledBinding == checked.auth /= "init" => checked.binding = "CONTROL1"
GrantAtAppend == writes > 0 => committed
AtMostOnce == writes \in 0..1
DraftRetained == stored = (phase \in {"stored","checked"})
ConfirmedOnly == (ack = (phase = "done")) /\ (ack => writes = 1)
TypeOK == /\ policy \in Policies /\ grant \in Policies /\ wall \in Samples /\ mono \in Samples
          /\ phase \in {"empty","preparing","stored","checked","done"}
          /\ online \in BOOLEAN /\ stored \in BOOLEAN /\ ack \in BOOLEAN
=============================================================================
