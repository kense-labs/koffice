----------------------- MODULE NativeWindowLifecycle -----------------------
EXTENDS Integers

VARIABLES winState, winW, swapW, imeComposing, frameCount, presentedAfterClose

vars == <<winState, winW, swapW, imeComposing, frameCount, presentedAfterClose>>

Init ==
    /\ winState = "uninit"
    /\ winW = 1280
    /\ swapW = 1280
    /\ imeComposing = FALSE
    /\ frameCount = 0
    /\ presentedAfterClose = FALSE

OpenWindow ==
    /\ winState = "uninit"
    /\ winState' = "open"
    /\ swapW' = winW
    /\ UNCHANGED <<winW, imeComposing, frameCount, presentedAfterClose>>

ResizeWindow ==
    /\ winState = "open"
    /\ winW' = IF winW = 1280 THEN 900 ELSE 1280
    /\ UNCHANGED <<winState, swapW, imeComposing, frameCount, presentedAfterClose>>

SyncSwapchain ==
    /\ winState = "open"
    /\ swapW /= winW
    /\ swapW' = winW
    /\ UNCHANGED <<winState, winW, imeComposing, frameCount, presentedAfterClose>>

StartIme ==
    /\ winState = "open"
    /\ ~imeComposing
    /\ imeComposing' = TRUE
    /\ UNCHANGED <<winState, winW, swapW, frameCount, presentedAfterClose>>

CommitIme ==
    /\ winState = "open"
    /\ imeComposing
    /\ imeComposing' = FALSE
    /\ UNCHANGED <<winState, winW, swapW, frameCount, presentedAfterClose>>

PresentFrame ==
    /\ winState = "open"
    /\ swapW = winW
    /\ frameCount < 3
    /\ frameCount' = frameCount + 1
    /\ presentedAfterClose' = (presentedAfterClose \/ winState = "closed")
    /\ UNCHANGED <<winState, winW, swapW, imeComposing>>

CloseWindow ==
    /\ winState = "open"
    /\ winState' = "closed"
    /\ imeComposing' = FALSE
    /\ UNCHANGED <<winW, swapW, frameCount, presentedAfterClose>>

Idle == UNCHANGED vars

Next ==
    \/ OpenWindow
    \/ ResizeWindow
    \/ SyncSwapchain
    \/ StartIme
    \/ CommitIme
    \/ PresentFrame
    \/ CloseWindow
    \/ Idle

TypeOK ==
    /\ winState \in {"uninit", "open", "closed"}
    /\ winW \in {900, 1280}
    /\ swapW \in {900, 1280}
    /\ imeComposing \in BOOLEAN
    /\ frameCount \in 0..3
    /\ presentedAfterClose \in BOOLEAN

NeverPresentAfterClose == ~presentedAfterClose

ImeOnlyWhileOpen == imeComposing => (winState = "open")

Spec == Init /\ [][Next]_vars
=============================================================================
