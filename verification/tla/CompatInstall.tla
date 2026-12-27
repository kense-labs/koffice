------------------------- MODULE CompatInstall -------------------------
EXTENDS Naturals

\* A single managed path, two sequential requests. "current" means the
\* executable image matches this build and its mode is valid. The explicit
\* provider is checked separately and is never copied into the managed path.
\* Rename is the only operation that can publish a staged file. Each retry
\* may see a different policy, explicit configuration or external corruption.
CONSTANT Attempts
VARIABLES phase, request, policy, provider, disk, stage, writes, prior, result
vars == <<phase, request, policy, provider, disk, stage, writes, prior, result>>
Policies == {"allow", "disabled", "malformed"}
Providers == {"managed", "explicitGood", "explicitBad"}
Images == {"missing", "stale", "unsafe", "current", "wrong", "partial"}

Init ==
    /\ phase = "start"
    /\ request = 1
    /\ policy \in Policies
    /\ provider \in Providers
    /\ disk \in {"missing", "stale", "unsafe", "current"}
    /\ stage = "missing"
    /\ writes = 0
    /\ prior = [image |-> disk, count |-> writes]
    /\ result = "pending"

MayStage ==
    /\ provider = "managed"
    /\ policy = "allow"
    /\ disk \in {"missing", "stale"}

Resolve ==
    /\ phase = "start"
    /\ ~MayStage
    /\ result' = CASE provider = "explicitBad" -> "rejected"
                    [] provider = "explicitGood" -> "explicit"
                    [] disk = "current" -> "reused"
                    [] OTHER -> "rejected"
    /\ phase' = "done"
    /\ UNCHANGED <<request, policy, provider, disk, stage, writes, prior>>

Prepare ==
    /\ phase = "start"
    /\ MayStage
    /\ stage' \in {"wrong", "partial", "current"}
    /\ phase' = "prepared"
    /\ UNCHANGED <<request, policy, provider, disk, writes, prior, result>>

Finish(renameSucceeded) ==
    LET ok == stage = "current" /\ renameSucceeded IN
    /\ phase = "prepared"
    /\ disk' = IF ok THEN stage ELSE disk
    /\ writes' = IF ok THEN writes + 1 ELSE writes
    /\ stage' = "missing"
    /\ result' = IF ok THEN "published" ELSE "failed"
    /\ phase' = "done"
    /\ UNCHANGED <<request, policy, provider, prior>>

Retry ==
    /\ phase = "done"
    /\ request < Attempts
    /\ request' = request + 1
    /\ phase' = "start"
    /\ policy' \in Policies
    /\ provider' \in Providers
    /\ disk' \in IF disk = "current" THEN {"current", "stale"} ELSE {disk}
    /\ prior' = [image |-> disk', count |-> writes]
    /\ result' = "pending"
    /\ UNCHANGED <<stage, writes>>

Next == Resolve \/ Prepare \/ (\E success \in BOOLEAN : Finish(success)) \/ Retry
        \/ (phase = "done" /\ request = Attempts /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"start", "prepared", "done"}
    /\ request \in 1..Attempts /\ writes \in 0..request
    /\ policy \in Policies /\ provider \in Providers
    /\ disk \in Images /\ stage \in Images
    /\ prior \in [image : Images, count : 0..Attempts]
    /\ result \in {"pending", "rejected", "reused", "explicit", "published", "failed"}

Unmodified == disk = prior.image /\ writes = prior.count
PrivateStage == (phase /= "done" => Unmodified) /\ (phase /= "prepared" => stage = "missing")
ExactImage == result = "published" => disk = "current" /\ writes = prior.count + 1
FailureRollback == result \in {"failed", "rejected"} => Unmodified
PolicyEnforced == policy \in {"disabled", "malformed"} => Unmodified
ExplicitOnly == provider /= "managed" =>
    Unmodified /\ (phase = "done" => result = IF provider = "explicitBad" THEN "rejected" ELSE "explicit")
Idempotent == (prior.image = "current" /\ provider = "managed") =>
    Unmodified /\ (phase = "done" => result = "reused")
ProtectLinks == prior.image = "unsafe" => Unmodified
=============================================================================
