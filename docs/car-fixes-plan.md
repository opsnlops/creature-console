# Car fixes over the phone's (#310)

Refs #303 (Hopper's contract, `docs/hopper.md`) and #248 (places).

## Why

The phone's fixes are often 30–60 m unsure, so places close together can't be told apart. Hopper's
GPS is good to a few meters. The contract already says the World trusts the car's fixes while
driving; this builds it, and the car can then switch `send_locations` on.

## The rules

All judged by `occurred_at`, never by arrival order.

1. **Whose fix.** A `person.located` whose `source.kind` is `car` is the car's. It becomes
   `location.car_gps` on April (no lifetime: the park fix stands until the next). The phone's
   stays `location.gps`, as before. Both are world-only.
2. **Driving.** `car.trip_started` makes `car.driving = true` on the car's id, `car.parked` makes
   it `false` (world-only). A car's facts and its fixes share an `origin` (`car:hopper`); that is
   how the World knows which car's state goes with April's car fix.
3. **Which fix says where she is**, at a moment `t`:
   - The car is driving: the car's.
   - The car's last fix is at most **2 hours** old (it parked recently): the car's, unless a
     phone fix is well away from it (farther than both fixes' doubt and 150 m more): she walked
     off, or someone else drove her.
   - Otherwise: the phone's. The car has been off a while, so after a flight the phone teaches
     and places her again.
4. **Driving past is not arriving.** A car fix while driving can end a place (she drove out of
   it) but never start one. Arriving comes from the park fix: a car fix up to 2 minutes before
   `car.parked`, whichever of the two arrives first.
5. **Stale fixes.** A fix that arrives more than 15 minutes after its `occurred_at` (a backlog
   sent when the car gets home) is recorded with its true time but places no one and ends
   nothing.
6. **Teaching uses the same choice.** "I'm at the dentist" pins the dentist at the fix rule 3
   picks.
7. **Smaller hand-placed pins.** April may place a pin as small as 30 m. A pin learned from a fix
   keeps its 75 m floor.

## Code

- `WorldCore/WorldFacts.swift`: `location.car_gps`, `car.driving`, `CarEvents`.
- `WorldCore/WorldKnowledge.swift`: both new predicates are world-only.
- `WorldCore/WorldAPIContracts.swift`: `PlacePlacement.reach` 30...500.
- `CreatureWorld/HouseReducers.swift`: a car's fix becomes `location.car_gps`; a `CarReducer`
  keeps `car.driving`.
- `CreatureWorld/PlaceFixes.swift` (new): the pure choice of rule 3, and the store lookups.
- `CreatureWorld/PlaceInferenceRule.swift`: rules 3–5, and hearing `car.parked`.
- `CreatureWorld/PlaceTeachingRule.swift`: rule 6; the taught floor stays 75 m.

## Tests

Pure: the choice in every case (driving, parked recently, walked away, off a while, no car).
MongoDB: drive past a pin (nothing), park at it (there, whichever of the fix and `car.parked`
lands first), phone fixes held while parked, the phone counting after 2 hours, a walk away, a
stale backlog, and teaching from the car's fix. Placement at 30 m.

## Rollout

World 0.76.0. Then tell the car side that `send_locations` may go on.
