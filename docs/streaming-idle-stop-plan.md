# Stop an unattended live stream (issue #326)

## Problem

A Console left streaming to a creature keeps that creature locked indefinitely.
`CreatureManager`'s 50 Hz `EventLoop` sends a stream frame on every tick while a
creature is streamed, whether or not anyone is touching the joystick. On the
server, a stream nobody is driving looks exactly like one someone is driving, and
the streaming-priority guard (creature-server #73/#74) refuses every animation
with a track for that creature. On 2026-12-13 a forgotten stream to Mango
silenced all four birds in Creature World for hours.

## Design

### Idle detection: `JoystickIdleDetector` (CreatureAppSupport)

A pure value type, tested with `swift test`, no hardware needed.

- **Activity** means a meaningful change in the input:
  - an axis moving more than a deadband (8 of 255) away from where it was at the
    last activity, or
  - a button press (the down edge; a held button is not activity).
- Axes are compared against an **anchor**, the values at the last activity, not
  against the previous frame. Noise or slow drift never adds up to activity; a
  deliberate slow movement does once it leaves the deadband.
- A change in the number of axes (a joystick connecting or going away) only
  re-anchors. A flapping USB link must not keep a stream alive.
- `observe` returns what counted (`axis 2 moved 40`, `button 1 pressed`), for
  the log.
- **A stop is always warned first.** The first time a warning is due,
  `evaluate(at:timeout:)` returns `.warn(remaining:)` and sets a stop deadline at
  least `warningLead` (30 s) away. This holds even when the timeout has already
  passed (the setting was lowered, or the app was suspended). It returns
  `.stop(idleFor:)` only once that deadline has passed.
- Activity, `reset`, or the setting being turned off or raised withdraws the
  warning (`isWarning` turns false). The owner then ends what it shows.

### The setting: `StreamingIdleStop` (CreatureAppSupport)

- One `Int` key, `streamingIdleStopMinutes`. The default is 10; 0 means off (for
  filming). The picker offers Off, 2, 5, 10, 15, 30 and 60 minutes.
- `storedMinutes(in:)` reads it:
  - A missing key gives the default (not 0, which is Off).
  - A value outside `0...1440` also gives the default, so a damaged value can't
    crash the event loop or quietly switch the safety off.
- `timeout(minutes:)` clamps to a day, so it can't overflow.
- The picker (`StreamingIdleStopPicker`) is shared by `JoystickSettingsView`
  (macOS/iOS) and `TVSettingsView`. Its explanation text takes the 30 s from
  `StreamingIdleStop.warningLead`.

### Wiring: `CreatureManager`

- **One start, one stop.**
  - `beginStream` and `clearStream` are synchronous. Every path goes through them:
    live control, recording, and the TV (which now uses `toggleStreaming` like
    the Console and storyboards).
  - A `streamGeneration` counter tells awaited work whether the stream it was
    deciding about is still running.
- **The activity is cached** by an `AppState` subscription, so the 50 Hz tick
  never waits on `AppState` to read it.
- **Capturing activities are exempt.** `.preparingToRecord`, `.recording` and
  `.countingDownForFilming` (`Activity.isCapturing`) reset the idle clock and end
  any warning: someone is there.
- **Every other activity is not.** That includes a stream left running under
  `.idle` (an orphan): it is warned and stopped like a live-control session.
- **Stopping** is `clearStream`, then `AppState.transition(from: [.streaming],
  to: .idle)`, then ending the warning.
  - The compare-and-set means a recording or filming countdown that started
    meanwhile keeps its activity.
  - An orphan is ended without touching the activity.
  - Every subscriber (UI, joystick lights) reacts as usual. Nothing touches
    hardware directly.
- **The creature's name** is looked up from the SwiftData mirror when the stream
  starts (`CreatureModel.name(for:in:)`), off the tick.
- **Starting live control** is refused during a capture
  (`LiveControlToggle.refused`). The detail screens show the reason; storyboards
  report it as a failure.

### Telling the operator

- **Warning, 30 s before a stop:**
  - an `AppState` notice: "Streaming to Mango stops in 30 seconds unless the
    joystick moves."
  - the DualSense warning (below).
- **After the stop:**
  - a notice ("Stopped streaming to Mango: no joystick input for 10 minutes.");
  - an `IdleStopRecord` in `AppState`. The creature's detail screen shows "Live
    control ended at 14:32 after 10 minutes without joystick input." until that
    creature streams again, because the banner is gone after 8 s and the point is
    that nobody was there.
- **Log** (OSLog, `notice` or above so it is kept on disk; names and ids are
  `privacy: .public`):
  - live control started (creature, universe, for what);
  - ended (creature, how long it ran, why);
  - warning given (idle time, time left, timeout, whether a DualSense is
    connected);
  - averted (why: the input that did it, the stream restarted, the setting
    changed, or a recording started);
  - an orphan stop logs at `warning`.

### Warning on the controller (April's request)

A stop that was unwanted (someone deliberately holding a pose) must be easy to
prevent, so the warning is hard to miss:

- `SixAxisJoystick.runIdleStopWarning(lasting:)`:
  - flashes the DualSense light bar amber at 2 Hz;
  - buzzes hard and sharp (audible across the room), every 3 s and then every
    second for the last 10 s.
  - It is a plain async function: it stops when its task is cancelled, checking
    before every write, and releases the haptics engine on the way out.
- `JoystickManager` owns the warning task.
  - `cancelIdleStopWarning()` cancels the task and **awaits it**, so nothing
    touches the controller afterwards. Then it gives the DualSense light back to
    the current activity.
  - While the warning runs, the activity-light subscription leaves the DualSense
    alone. It also now repaints only on activity changes, not on every notice.
- **With April's own (ACW) joystick active,** the DualSense still warns, and its
  input counts as activity too (`JoystickControlSample.idleAxes`/`idleButtons`).
  Nudging the buzzing controller always keeps the stream. The ACW has no light
  or haptics.
- **Haptics robustness:**
  - The haptics engine is released when the controller changes, or after a
    failed pulse, so the next pulse starts a fresh one.
  - It is shared with the recording countdown. The two never overlap, because
    captures end the warning.

### Orphaned streams fixed at the source (`RecordTrack`)

- Sound preparation failing now stops the stream it started.
- Leaving Record Track mid-recording abandons the recording:
  - stops the stream;
  - moves `.preparingToRecord`/`.recording` back to `.idle`.

## Not in this change

- **A server log entry, and server-side visibility.** creature-server has no
  endpoint for a client to write to its log. Its refusal spans don't carry the
  blocking creature as an attribute, and `streamingStarted` carries no client
  identity. Those are creature-server issues.
- **Console telemetry to Honeycomb.** The Console exports no OpenTelemetry yet;
  live-control spans are a separate follow-up.
- **The shared default-preferences list.** The two app entry points still each
  keep their own copy, as they already did. This change adds no key to either:
  `storedMinutes` supplies the default.
- **The seven per-view creature id → name lookups.** The new
  `CreatureModel.name(for:in:)` is the shared one for code with a
  `ModelContext`. Moving the views onto a shared helper is a separate cleanup.

## Tests

- `CreatureAppSupportTests/JoystickIdleDetectorTests` (Swift Testing):
  - deadband: noise, the anchor, slow drift, both directions;
  - buttons: press, held, held at start;
  - re-anchoring when a joystick comes or goes, and a flapping joystick still
    goes idle;
  - warning before stop, an overdue stop still warned for the full lead, and
    withdrawal by activity, a button, a raised timeout, Off, or a reset;
  - the setting: missing, valid, and damaged values (`Int.max`, `Int.min`,
    negative, over a day, wrong type), and clamping.
- `AppStateTests` (app target): `Activity.isCapturing`, `transition(from:to:)` in
  both outcomes, and the idle-stop record being kept per creature. These use
  their own `AppState` instances, not the singleton.
