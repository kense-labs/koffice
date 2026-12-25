--------------------------- MODULE DesktopMultiTab ---------------------------
EXTENDS Integers

CONSTANTS Tabs, MaxGen

VARIABLES openTabs, activeTab, dirty, contentGen, savedGen, saveInFlight, saveTab, saveGen, lastClosedClean

vars == <<openTabs, activeTab, dirty, contentGen, savedGen, saveInFlight, saveTab, saveGen, lastClosedClean>>

Init ==
    /\ openTabs = Tabs
    /\ activeTab = 1
    /\ dirty = [t \in Tabs |-> FALSE]
    /\ contentGen = [t \in Tabs |-> 0]
    /\ savedGen = [t \in Tabs |-> 0]
    /\ saveInFlight = FALSE
    /\ saveTab = 1
    /\ saveGen = 0
    /\ lastClosedClean = TRUE

SwitchTab(t) ==
    /\ t \in openTabs
    /\ t /= activeTab
    /\ activeTab' = t
    /\ UNCHANGED <<openTabs, dirty, contentGen, savedGen, saveInFlight, saveTab, saveGen, lastClosedClean>>

EditActiveTab ==
    /\ activeTab \in openTabs
    /\ contentGen[activeTab] < MaxGen
    /\ contentGen' = [contentGen EXCEPT ![activeTab] = @ + 1]
    /\ dirty' = [dirty EXCEPT ![activeTab] = TRUE]
    /\ UNCHANGED <<openTabs, activeTab, savedGen, saveInFlight, saveTab, saveGen, lastClosedClean>>

StartSaveActive ==
    /\ activeTab \in openTabs
    /\ ~saveInFlight
    /\ dirty[activeTab]
    /\ saveInFlight' = TRUE
    /\ saveTab' = activeTab
    /\ saveGen' = contentGen[activeTab]
    /\ UNCHANGED <<openTabs, activeTab, dirty, contentGen, savedGen, lastClosedClean>>

CompleteSave ==
    /\ saveInFlight
    /\ saveInFlight' = FALSE
    /\ savedGen' = [savedGen EXCEPT ![saveTab] = saveGen]
    \* Dirty clears ONLY if no newer edit happened on saveTab while save was in flight!
    /\ dirty' = [dirty EXCEPT ![saveTab] = (contentGen[saveTab] /= saveGen)]
    /\ UNCHANGED <<openTabs, activeTab, contentGen, saveTab, saveGen, lastClosedClean>>

CloseCleanTab(t) ==
    /\ t \in openTabs
    /\ ~dirty[t]
    /\ (~saveInFlight \/ saveTab /= t)
    /\ openTabs \ {t} /= {}
    /\ openTabs' = openTabs \ {t}
    /\ activeTab' = IF activeTab = t THEN CHOOSE x \in (openTabs \ {t}) : TRUE ELSE activeTab
    /\ lastClosedClean' = TRUE
    /\ UNCHANGED <<dirty, contentGen, savedGen, saveInFlight, saveTab, saveGen>>

ReopenTab(t) ==
    /\ t \in Tabs \ openTabs
    /\ openTabs' = openTabs \cup {t}
    /\ activeTab' = t
    /\ dirty' = [dirty EXCEPT ![t] = FALSE]
    /\ contentGen' = [contentGen EXCEPT ![t] = 0]
    /\ savedGen' = [savedGen EXCEPT ![t] = 0]
    /\ UNCHANGED <<saveInFlight, saveTab, saveGen, lastClosedClean>>

Idle == UNCHANGED vars

Next ==
    \/ \E t \in Tabs : SwitchTab(t)
    \/ EditActiveTab
    \/ StartSaveActive
    \/ CompleteSave
    \/ \E t \in Tabs : CloseCleanTab(t)
    \/ \E t \in Tabs : ReopenTab(t)
    \/ Idle

TypeOK ==
    /\ openTabs \subseteq Tabs
    /\ openTabs /= {}
    /\ activeTab \in openTabs
    /\ \A t \in Tabs : contentGen[t] \in 0..MaxGen /\ savedGen[t] \in 0..MaxGen

\* No tab can ever be closed while dirty without explicit discard.
NoSilentDirtyLoss ==
    \A t \in Tabs : (t \notin openTabs) => ~dirty[t]

\* Every open clean tab has savedGen == contentGen.
CleanMeansSaved ==
    \A t \in openTabs : (~dirty[t]) => (savedGen[t] = contentGen[t])

\* Save generation never exceeds live content generation.
SavedGenNeverAhead ==
    \A t \in Tabs : savedGen[t] <= contentGen[t]

Spec == Init /\ [][Next]_vars
=============================================================================
