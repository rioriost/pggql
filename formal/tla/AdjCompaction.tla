----------------------------- MODULE AdjCompaction -----------------------------
\* SPDX-License-Identifier: MIT
EXTENDS Integers

CONSTANTS EdgeIds, MaxCommits
ASSUME /\ EdgeIds \subseteq Nat \ {0}
       /\ 1 \in EdgeIds
       /\ MaxCommits \in Nat

VARIABLES head, versions, allocated, pending, pin
vars == <<head, versions, allocated, pending, pin>>

Idle == [replacement |-> {}, picked |-> [id |-> 0, present |-> FALSE]]
NoPin == -1
DeltaRows == [id : EdgeIds, present : BOOLEAN]
View == [live : SUBSET EdgeIds, base : SUBSET EdgeIds, delta : SUBSET DeltaRows]
Plan == [replacement : SUBSET EdgeIds, picked : DeltaRows]
Current == versions[head]

Init ==
    /\ head = 0
    /\ versions = [i \in {0} |-> [live |-> {1}, base |-> {1}, delta |-> {}]]
    /\ allocated = {1}
    /\ pending = Idle
    /\ pin = NoPin

Commit(view) ==
    /\ head < MaxCommits
    /\ head' = head + 1
    /\ versions' = [i \in DOMAIN versions \cup {head + 1} |->
                       IF i = head + 1 THEN view ELSE versions[i]]

WriteDelta(rows, e, present) ==
    {d \in rows : d.id # e} \cup {[id |-> e, present |-> present]}

InsertEdge(e) ==
    /\ e \notin allocated
    /\ Commit([Current EXCEPT !.live = @ \cup {e},
                              !.delta = WriteDelta(@, e, TRUE)])
    /\ allocated' = allocated \cup {e}
    /\ UNCHANGED <<pending, pin>>

DeleteEdge(e) ==
    /\ e \in Current.live
    /\ Commit([Current EXCEPT !.live = @ \ {e},
                              !.delta = WriteDelta(@, e, FALSE)])
    /\ UNCHANGED <<allocated, pending, pin>>

BeginCompact ==
    /\ pending = Idle
    /\ Current.delta # {}
    /\ LET d == CHOOSE row \in Current.delta :
                   \A other \in Current.delta : row.id <= other.id
           candidates == Current.base \cup (IF d.present THEN {d.id} ELSE {})
       IN pending' = [replacement |-> candidates \cap Current.live, picked |-> d]
    /\ UNCHANGED <<head, versions, allocated, pin>>

Publish ==
    /\ pending # Idle
    \* An ID is never reused, so (id, present) identifies the picked row version here.
    /\ Commit([Current EXCEPT !.base = pending.replacement,
                              !.delta = @ \ {pending.picked}])
    /\ pending' = Idle
    /\ UNCHANGED <<allocated, pin>>

AbortCompact ==
    /\ pending # Idle
    /\ pending' = Idle
    /\ UNCHANGED <<head, versions, allocated, pin>>

PinSnapshot ==
    /\ pin = NoPin
    /\ pin' = head
    /\ UNCHANGED <<head, versions, allocated, pending>>

ReleaseSnapshot ==
    /\ pin # NoPin
    /\ pin' = NoPin
    /\ UNCHANGED <<head, versions, allocated, pending>>

Reclaim ==
    /\ DOMAIN versions \ {head, pin} # {}
    /\ versions' = [i \in DOMAIN versions \cap {head, pin} |-> versions[i]]
    /\ UNCHANGED <<head, allocated, pending, pin>>

Next ==
    \/ \E e \in EdgeIds : InsertEdge(e)
    \/ \E e \in EdgeIds : DeleteEdge(e)
    \/ BeginCompact
    \/ Publish
    \/ AbortCompact
    \/ PinSnapshot
    \/ ReleaseSnapshot
    \/ Reclaim

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ head \in 0..MaxCommits
    /\ head \in DOMAIN versions
    /\ DOMAIN versions \subseteq 0..head
    /\ versions \in [DOMAIN versions -> View]
    /\ allocated \subseteq EdgeIds
    /\ pending \in Plan \cup {Idle}
    /\ pin \in (0..head) \cup {NoPin}

PinnedSnapshotRetained == pin = NoPin \/ pin \in DOMAIN versions

DeltaIds(rows, present) == {d.id : d \in {r \in rows : r.present = present}}

Visible(view) == (view.base \cup DeltaIds(view.delta, TRUE)) \cap view.live

AdjacencyAgrees ==
    \A i \in DOMAIN versions : Visible(versions[i]) = versions[i].live

StaleBaseHasTombstone ==
    \A i \in DOMAIN versions :
        versions[i].base \ versions[i].live \subseteq DeltaIds(versions[i].delta, FALSE)

=============================================================================
