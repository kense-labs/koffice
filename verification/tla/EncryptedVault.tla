--------------------------- MODULE EncryptedVault ---------------------------
EXTENDS Integers

VARIABLES
    state,          \* "PLAIN" | "SEALED" | "OPENED" | "REJECTED"
    tampered,       \* BOOLEAN: whether ciphertext/AAD/tag was modified in transit
    keyCorrect,     \* BOOLEAN: whether decryption passphrase matches encryption key
    sigTampered,    \* BOOLEAN: whether Ed25519 signed payload or signature was modified
    sigVerified     \* BOOLEAN: result of Ed25519 verify

vars == <<state, tampered, keyCorrect, sigTampered, sigVerified>>

Init ==
    /\ state = "PLAIN"
    /\ tampered = FALSE
    /\ keyCorrect \in {TRUE, FALSE}
    /\ sigTampered \in {TRUE, FALSE}
    /\ sigVerified = FALSE

SealVault ==
    /\ state = "PLAIN"
    /\ state' = "SEALED"
    /\ UNCHANGED <<tampered, keyCorrect, sigTampered, sigVerified>>

TamperBlob ==
    /\ state = "SEALED"
    /\ ~tampered
    /\ tampered' = TRUE
    /\ UNCHANGED <<state, keyCorrect, sigTampered, sigVerified>>

OpenVault ==
    /\ state = "SEALED"
    /\ IF (~tampered /\ keyCorrect)
       THEN state' = "OPENED"
       ELSE state' = "REJECTED"
    /\ UNCHANGED <<tampered, keyCorrect, sigTampered, sigVerified>>

VerifyEd25519 ==
    /\ ~sigVerified
    /\ ~sigTampered
    /\ sigVerified' = TRUE
    /\ UNCHANGED <<state, tampered, keyCorrect, sigTampered>>

Idle ==
    UNCHANGED vars

Next ==
    \/ SealVault
    \/ TamperBlob
    \/ OpenVault
    \/ VerifyEd25519
    \/ Idle

\* Fail-closed AEAD security invariants
TamperedNeverOpens ==
    tampered => (state /= "OPENED")

WrongKeyNeverOpens ==
    (~keyCorrect) => (state /= "OPENED")

TamperedSigNeverVerifies ==
    sigTampered => (~sigVerified)

TypeOK ==
    /\ state \in {"PLAIN", "SEALED", "OPENED", "REJECTED"}
    /\ tampered \in BOOLEAN
    /\ keyCorrect \in BOOLEAN
    /\ sigTampered \in BOOLEAN
    /\ sigVerified \in BOOLEAN

Spec == Init /\ [][Next]_vars

=============================================================================
