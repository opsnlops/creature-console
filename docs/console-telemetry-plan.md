# Live-control sessions in Honeycomb (issue #328)

## Why

On 2026-12-13 a Console left streaming to Mango locked him out for hours (#326).
The server refused every scheduled animation on the streamed creature. Nothing in
Honeycomb showed which Console held the stream, when it started, or why it ended,
because the Console and Creature TV exported no telemetry at all. #326 stops an
idle stream and logs it to the unified log. This change makes the same story
searchable in Honeycomb.

**Honeycomb is throttling the team** (about 1 event in 10 accepted since
2026-12-11). The persisted OSLog `notice` lines from #326 stay the dependable
record. The spans add searchability; they don't replace the logs.

## Exporter: one setup for every GUI app

- `CreatureAppTelemetry/AppTelemetry.swift` holds the setup shared by
  Information Bridge (`information-bridge`), the Console (`creature-console`) and
  Creature TV (`creature-tv`). The switch and endpoint live in defaults
  (`telemetry.on`, `telemetry.endpoint`); each app passes its own `TelemetryKey`.
  `BridgeTelemetry` is now a thin wrapper over it.
- `CreatureAppTelemetry` is Apple-only, which keeps the Keychain out of
  `Observability`, the module the Linux services share.
- **Gotcha:** swift-otel 1.4 depends on swift-configuration, whose
  `Configuration` module adds `UUID.init?(configString:)`. Extension members leak
  from every loaded module, so once an app links telemetry, a bare `UUID.init`
  matches two String initializers and is ambiguous. In `AnimationTable`'s large
  builder, that made the type checker give up ("unable to type-check this
  expression in reasonable time") instead of reporting the ambiguity. Write
  `UUID.init(uuidString:)` or `UUID(uuidString: $0)`.
- **A key per product**, in `CreatureAppSupport/TelemetryKey.swift`. Each is a
  synchronizable item in the shared `io.opsnlops.CreatureApps` group, so iCloud
  Keychain carries it to the user's other devices, like the proxy API key.
  - `TelemetryKey.console` (`io.opsnlops.CreatureConsole.telemetry`) is shared
    by the Console and Creature TV: a key entered on the Mac reaches the Apple TV.
  - `TelemetryKey.informationBridge` (`io.opsnlops.Information-Bridge.telemetry`)
    stays where the Bridge has always kept it.
  - The two never cross: the Console doesn't read the Bridge's key, and the
    Bridge doesn't read the Console's.
- Creature TV joins the shared Keychain group: a `keychain-access-groups`
  entitlement plus `Creature-TV-Info.plist`, which carries
  `CreatureSharedKeychainAccessGroup`. Before this, the TV's proxy-key field
  never saved either.
- Console and TV: telemetry is **on by default** (`ConsoleTelemetry`), so a
  device with the key reports without setup. Network Settings has a Telemetry
  card (switch, endpoint, key). Changes apply at the next launch. Under the test
  runner, the apps log locally only.
- **Which device?** swift-otel detects no resource attributes on its own, so
  `AppTelemetry` sets them: `host.name`, `service.instance.id` (a UUID made once
  per installation and kept in defaults, because an iPhone's or Apple TV's
  hostname can be generic), `service.version` (marketing version and build), and
  `os.version`.
- **Offline-tolerant:** swift-otel's batch processor keeps a bounded queue (2048
  spans). It retries 429 and 5xx responses with backoff, within the 30 s export
  timeout, and drops a batch it can't send. A laptop that goes offline loses
  those batches and nothing else; the app never waits on Honeycomb.

## The span: `CreatureManager.liveControlSession`

`CreatureAppSupport/LiveControlSession.swift` defines the span; it is tested
with the shared in-memory tracer. Each session is a root span (a trace of its
own), from `beginStream` to `clearStream`. Those are the two places #326 lets a
stream start and end. There are no per-frame spans: the event loop runs at 50 Hz.

| Attribute | Value |
| --- | --- |
| `creature.id`, `creature.name` | the name arrives once the SwiftData lookup returns |
| `streaming.universe` | the stream's universe, or the active one |
| `joystick.kind` | `six_axis` / `acw` / `none` |
| `app.platform` | `macOS` / `iOS` / `tvOS` |
| `streaming.end_reason` | `manual` / `idle_timeout` / `recording_end` / `creature_switch` / `superseded` |
| `streaming.idle_stop.timeout_s` | the idle-stop timeout when the stream ended; 0 = off |
| `streaming.idle_ms` | how long the joystick had been idle when the stream ended |
| `streaming.idle_stop.warned` | whether the 30 s warning ever ran |
| `streaming.duration_ms` | the length of the session |

Events:
- `idle_stop.warning_started`, with `streaming.idle_stop.remaining_ms`.
- `idle_stop.averted`, with `streaming.idle_stop.averted_by`: joystick input, a
  recording starting, or the setting changing.

`clearStream` now takes a `LiveControlEndReason` plus a free-text detail for the
log, so every path that ends a stream names its reason:
- the operator's toggle → `manual`
- Record Track's `stopStreaming` → `recording_end`
- `stopIdleStream` → `idle_timeout`
- `beginStream` over another creature → `creature_switch`; over the same creature → `superseded`

A span is exported only when it ends. If the app quits while a stream is
running, that session never reaches Honeycomb; the unified log's
"Live control started" line is the record of it.

## Queries

- Who is streaming, or streamed, to Mango? In `creature-console` / `creature-tv`:
  `name = CreatureManager.liveControlSession`, `creature.name = Mango`, grouped
  by `host.name`, `service.instance.id` and `streaming.end_reason`.
- How often does idle stop fire? `COUNT` grouped by `streaming.end_reason`.
- Warnings that were averted: spans with `streaming.idle_stop.warned = true`
  whose `streaming.end_reason != idle_timeout`.

The server half (`streaming.blocking_creature.id` on refusal spans, and client
identity on `streamingStarted`) is separate creature-server work.
