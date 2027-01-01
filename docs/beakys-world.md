(Flock Communicator was Beaky Communicator until `0.5.0`; the phone shows it as "The Flock". The
rename went all the way — bundle ID `io.opsnlops.Flock-Communicator`, folder, target, scheme, and the
`FlockCommunicatorCore` package — because nothing (APNs, saved settings) depended on the old ID yet.
The Keychain proxy key is the shared app-family item and survives; server settings are re-entered once.)# Beaky Virtual World

## Architecture and Implementation Handoff

**Status:** Implementation underway; World and Communicator transport are on production; the flock (Beaky, Mango, Kenny) talks in scenes on fuzzball; the world's first facts are on branch `facts-f1`
**Revision:** 2026-09-11 (late night)
**Primary goal:** **Make Beaky really be April’s familiar.**  
**Experience goal:** **Make the house feel alive.**  
**Stack mantra:** **The world happens. The agents notice. The server performs. The controllers obey.**

---

## 0. Current implementation handoff — 2026-09-11 (late night)

This section is intentionally operational and time-sensitive. It gives the next engineer or agent
enough context to continue without reconstructing the implementation from chat history. **Keep it
current in the same commit as the code it describes.**

### 0.0l The microphones' kill switch — 2026-12-31 (#357)

"Beaky, ignore what I say for the next hour" keeps `house · house.hearing_quiet` with an expiry, and
`creature-audio-processor` 0.4.0 then transcribes nothing from any mic. World Viewer's Quiet panel, a
typed message, or the time running out ends it; nothing spoken does. The details are in
[stt-to-world-plan.md](stt-to-world-plan.md). Agent `2.115.0` teaches the birds the words, World
`0.78.0` has its meaning and protects it from the librarian, World Viewer `0.29.0` has its row. None is
deployed yet. Until the agent is, no bird knows how to turn it on, but the processor already obeys the
fact. Next: ask the judge during the pause, then join split sentences.

### 0.0k The birds can hear April: step 1 — 2026-12-31 (#355)

First used live 2026-12-31. World `0.77.0` and World Viewer `0.28.0` carry its console side; neither is deployed yet.
`creature-audio-sender` (her Mac's mic) streams to `creature-audio-processor` (Whisper small.en on
fuzzball's GPU, for testing). A remark goes to the World as an ordinary `PersonUtterance`, `spoken`
from `speech_to_text`, only when she pressed the talk switch first. The C++ is in `creature-audio`.
`ConversationItem` has an optional `modality`, filled in at ingest, and World Viewer marks spoken
turns with a mic. The processor ignores the birds' own voices by following Creature Server's `creature-activity`
(step 2 of [stt-to-world-plan.md](stt-to-world-plan.md), built the same evening, works live).
By default nothing is sent until April presses the switch. **Step 3a, the always-on
rehearsal, is running from 2026-12-31:** the judge records what it would have sent, and she marks mistakes with `x`.
The TV stays off for it. `a` in the sender lets the judge send remarks by itself, for a supervised try at just talking
(off at every start, and after 10 idle minutes).

World Viewer `0.28.0` also has a **Quiet** panel (#356): the cameras' and games' quiet hours,
with the time left and an End Now button. It needs no World change.

### 0.0j The CM5 carriers' sensors on MQTT — 2026-12-29 (#312, #352, #353)

CLI/agent/MQTT `2.114.0`; the others are unchanged. creature-mqtt publishes each creature's
`host-sensor-report` under `creatures/<name>/sensors/host/`: `temperatures/<sensor>/temperature_f`,
`fans/<fan>/{rpm,pwm_percent}`, `power/<rail>/{voltage,current,power}` and `undervoltage`. The
host names its own sensors, so the names are slugged (`CM5 5V` is `cm5-5v`), and a reading a host
doesn't have gets no topic. `--no-retain` now works (#352), and creature-mqtt and creature-agent no
longer abort while shutting down their MQTT client (#353). Still open on #312: whether host
readings become body facts.

### 0.0i Less telemetry, the same visibility — 2026-12-17 (#333, #334, #345, #347)

CLI/agent/MQTT `2.113.5`, body `0.2.9`, World `0.76.6`, house `0.10.6`, gateway `0.2.6`. Honeycomb
throttled the team to ~1 event in 10 from 2026-12-11 to 2026-12-17; unthrottled, production sent
~28k events/hour. creature-mqtt reloads only the animation list that changed (#333). The shared
REST client logs at each program's level, and services no longer trace their own log uploads
(#334). Metrics export every 5 minutes, not 60 seconds (`OTEL_METRIC_EXPORT_INTERVAL` overrides),
and World records one span per cursor query: the `Find<ns>` / `Aggregate<ns>` span, which covers
every `getMore`, without MongoKitten's per-round-trip `MongoKitten.Find<ns>(.getMore)` spans
(#345). World keeps the database spans of 1 event in 10, decided per processing run and marked
`SampleRate = 10`; `world.event.accept` / `world.event.process` stay on every event, and
`world.event.database_spans` on the process span says whether that event's database spans were
kept (#347). Those 7 spans an event were ~40% of what was left: after #345/#346 production was
~14.6k events/hour. creature-server 3.54.5 (2026-12-18) samples its idle work 1 in 10 and
exports metrics every 5 minutes (opsnlops/creature-server#295). Still open: World's traced health
checks (~60/hour), and regserver (~4.8k/hour, not ours).

### 0.0h World MCP tools say they only read — 2026-12-05 (#317)

World `0.76.2`. `tools/list` now gives every tool a `title` and annotations (`readOnlyHint: true`,
`destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`). Without them MCP
clients assume a tool may write, and ChatGPT (via the Secure MCP Tunnel) asked before every call.
`WorldMCP.Tool.annotations` defaults to `.query`; a tool that writes must set its own. After
deploying: refresh the ChatGPT connector and check the tools show as read.

### 0.0g One websocket connection, and memory limits — 2026-12-05 (#313, #314)

CLI/agent/MQTT `2.110.7`, body `0.2.7`, World `0.76.1`, house `0.10.5`, gateway `0.2.4`. On the night of 2026-12-04 the server's proxy flapped,
and the Linux websocket client (shared by creature-mqtt, the agents, body and the CLI) multiplied
its connections to about 230. creature-mqtt grew to 58.8 GB and took the host down. The client
now keeps one connection: each end is heard once, from the channel's own close, and there is one
pending reconnect. Every packaged unit has `MemoryHigh`/`MemoryMax`/`MemorySwapMax=0` (table in
[packaging-policy-compliance.md](packaging-policy-compliance.md)). The process the kernel killed
was a second creature-mqtt running as root outside systemd. After deploying: make sure only the
unit's copy runs, and read `MemoryPeak` per unit after a day to tighten the limits.

### 0.0f The car's GPS says where April is — 2026-11-28 (#310)

World `0.76.0`, World Viewer `0.27.0`. While Hopper is on, or was on in the last 2 hours, his
fixes place April and her phone's are held; after that the phone counts again (flights). Driving
past a pin never places her; the park fix does. Pins April places by hand may be 30 m (the
Viewer's map allows it). After deploying: tell the car side `send_locations` may go on, then
watch `presence.place` on the next drive in the Viewer. Plan: [car-fixes-plan.md](car-fixes-plan.md).

### 0.0e The librarian sees ids that hold only memories or a pin — 2026-11-28 (#309)

Agent `2.110.5`. The librarian was shown only kept facts, memories aside, so an id holding only
memories or a pin was invisible. On 2026-11-28 April's church was five ids and her grocery store
had a second pinned id, and no night had proposed a merge. Each night now lists those ids by id
alone (304 of them that day), and a `same` may name them. After deploying, the next nightly
filing should propose merges among them. Read it in the Nightly panel.

### 0.0d A duplicate can join a character — 2026-11-28 (#306)

World `0.75.7`. The birds knew Hopper, April's car, as `thing:hopper`, while the car writes to
`character:hopper`, so "what did Hopper say?" never reached his trips. "Birds are never merged"
also refused merging a duplicate *into* a character. Now only a merge that would merge a bird
away is guarded, and a merge into a character never starts checked. After deploying: file and
apply `thing:hopper` into `character:hopper`. `character:hopper` also carries a `vehicle.identity`
fact (given 2026-11-28 by agent:claude-code) so a search for "Hopper" finds him.
### 0.0c Hopper, April's car, has a contract with the World — 2026-11-27 (#303)

No code yet. [hopper.md](hopper.md) holds the agreed contract with the car (the `hopper`
daemon on a Pi in the car, its own repo).
- **What the car sends:** `car.*` events, readings via `environment.measurement_changed` on
  `character:hopper`, a trip summary, and April's fixes while driving as `person.located`, which
  stay switched off on the car.
- **Route and stored history:** the car goes through creature-proxy everywhere. Today's World
  stores all of it, and none of it reaches a mind.
- **Not built:**
  - the `mi` unit on pages
  - the stale-event guard
  - the car/phone switch, which has to come before the car's fixes are switched on: a late burst
    of them could leave April at a place and home at once
  - Hopper's mind, his news of leaving and of the trip
  - moving the mind between server and car (design only)
- **His voice:** a voice-only creature type with a speaker near the garage: creature-server#274,
  creature-controller#48, #304.

### 0.0b Accepting an event no longer scans the log — 2026-11-24 (#299)

World `0.75.5`. The duplicate check by source could not use its partial index, so every event
accepted scanned `world_events`: 54 ms at its lowest in October, 211 ms on 2026-11-24 (median
`world.event.accept`), and about 0.54 s of one measured reply before the first bird's model started.
The query now states the index's condition; there is no migration. After deploying, watch the median of
`world.event.accept` fall. Any new partial index needs its condition in the query too.

World `0.75.6`, agent `2.110.4` (#300, same night): the librarian's nights of 2026-11-15 and
2026-11-22 were lost. The house restarted while April was out and said again, as of when it
happened, that she had left; that ended where she had since told Beaky she was, before it began;
the World could not read that fact back and answered 400 for the whole page of overwritten facts. A
retraction now ends only what had begun when its event happened, `supersede` never ends a fact
before its start, facts already stored that way are read as ending when they began, and the
librarian files without that page when it cannot be read. `TestWorldStore` had hidden it: it left
out facts that begin later, and MongoDB does not.

`creature-body` `0.2.5` (#301, same night): it asked Creature Server for the birds' names once, so
started first, as on the restart that evening, it said nothing about any bird. It now asks again
whenever a creature that has not been named reports.

### 0.0a The birds read April's project notebook — 2026-11-14 (#294)

With `agentMemoryMcpUrl` set in a bird's yaml, a mind can read agent-memory (the notes April's
coding agents keep on her projects) through `agent_memory_search`, `agent_memory_get` and
`agent_memory_list_tags`, beside the world's tools and on the same turns. Read only: write tools
are never offered and are refused in the mind. Agent `2.110.0` (CLI/MQTT with it), World Viewer
`0.26.0` (the Timeline shows each look-up's arguments). Plan: `docs/agent-memory-tools-plan.md`.
World Viewer `0.26.1` (#295, found on Family Football Night 2026-11-15): scene turns showed the
gray "No delivery record — cast by hand or pre-dates the router" although the scene performed
them; the Conversation panel now shows the scene chip (close reason, performance state).
Agent `2.110.1` (#296, same night): a voice cue colours only its own sentence (lines are voiced
a sentence at a time), so the cue contract now tells the birds to give a lasting feeling again
at the start of the next sentence. See decision 4 in `docs/voice-cues-plan.md`.
Agent `2.110.2` (#297, 2026-11-17): Beaky's mind moves to `gpt-6.2-sol` (released that day,
same price as 6.1 Sol), still on the fast tier; the chorus is unchanged. Watch first-sentence
latency and cache reads after the deploy. Agent `2.110.3` (#298, same day): her nights and the
librarian move from `gpt-6-astra` to `gpt-6.2-astra` ($8/$40, from $10/$50), and the chorus's
nights from `gpt-6.1-sol` to `gpt-6.2-sol` (same price); a batch already in flight finishes on
the model it was sent with. Watch the next night in the Nightly panel.
The flock's production configs are in the package now too (`debian/creature-agent-<bird>.yaml`,
installed as `/etc/creature/agent/<bird>.yaml` conffiles), cleaned of the MQTT-agent copy they
started as; `llmSystemPrompt` is no longer required beside a persona file. **On the first upgrade
dpkg asks about all four: answer Y** (take the package's). It ships on: the package's new shared
settings file, `/etc/creature/agent/common.yaml`, holds the
production `agentMemoryMcpUrl`, and every `creature-agent@<bird>` lays its own yaml over it
(`--base-config-path`; `agentMemoryMcpUrl: ~` in a bird's yaml turns it off). After deploying,
each mind's log says "agent-memory is at hand as tools".

### 0.0 Packaging follows the fleet policy — 2026-11-12 (#290)

The World's packages now meet the fleet packaging policy (agent-memory "How April distributes
software"); `docs/packaging-policy-compliance.md` has the audit. Binaries moved from `/bin` to
`/usr/bin`; every package ships a section-8 man page (`man creature-world`); `/etc/default/*`
are 0600; the minds run as a `DynamicUser`, not root; packages are built on Debian in CI too,
with a report-only lintian; every binary is linked with lld for W^X, RELRO and BIND_NOW (Swift's
GNU-ld output was one writable and executable segment). Versions: world `0.75.3`, house
`0.10.3`, body `0.2.3`, gateway `0.2.2`, agent `2.109.2`. On upgrade dpkg asks about
`/etc/default/creature-agent`: keep the installed version (N). **After deploying:** `chmod 600` the edited `/etc/default/creature-world`,
`-communicator-gateway` and `-agent` (dpkg keeps an edited conffile's old mode), and watch the four
minds come back: their state moves to `/var/lib/private/creature-agent/` on first start.

### 0.1 Repository and review state

- `main` is at `1c3e5cb`. Merged today, in order: #150/#152 (traces), #153 (World Viewer,
  VW-010), #155 (Beaky's voice in the room, VW-016), #159 (the flock C1: many minds), #161
  (the flock C2: scenes), #163 (#162 silence, #144 restart-on-upgrade, Communicator names),
  #165 (the flock C3: the house conversation and addressing as a world rule).
- **Branch `facts-f1`** (this handoff, PR #167): F1 of `docs/facts-and-personas-plan.md` — World
  `0.7.1`, agent `2.59.0`, Viewer facts count; see 0.3 below. April installed the CI build of
  `0.7.0` at 23:36 and the facts appeared: three birds in `region:home`, April `home (assumed)`;
  `@beaky` answered alone, "Beaky, bring me a towel!" put her first and the flock followed.
  `scene.last` was missing — `0.7.1` fixes the current-facts query (a validity window is not
  an expiry). Also refines C3's addressing
  after April heard the flock pile in on "Beaky, I love you" and liked it: `@beaky` is a
  whisper (alone), "Beaky, …" puts her first and lets the room join.
- Open follow-ups: #132 (gateway collapses World 4xx→503), #133 (`conversationItem` camelCase
  key), #146 (mqtt conffile), #151 (Communicator double POST), #160 (C2 tracking — job
  completion for complete renders; scenes from world events need VW-013), creature-server#186
  (streaming dialog, shipped 3.46.0, live).
- **Lesson from tonight:** three CI builds of C3 all carried `0.6.2`; the one April
  installed lacked the last commit. Every packaged change bumps the version, no exceptions.

### 0.2 What is running now

| Product | Version | Where | Notes |
| --- | ---: | --- | --- |
| Creature World | `0.7.2` fuzzball / `0.2.2` prod | fuzzball (`10.69.66.1:8001`), production | facts (presence, pronouns, assumption, `scene.last`), `@`/name addressing, scenes, `region:home` → Mainstage, restart-on-upgrade. `0.7.3` (this branch): given facts, mentions, migration 8 |
| Communicator Gateway | `0.1.4` fuzzball / `0.1.3` prod | `:8002` | |
| Minds | `creature-agent 2.61.1` × 3 | fuzzball: `creature-agent@beaky` on **`openai/gpt-6-astra` (low effort)** since 13:40, `@mango` and `@kenny` on `local/mistral-nemo`; each with `personaPath` + `timeZone` | each logged into `region:home`, speaking through production Creature Server (3.46.0, `dialog-stream`); production keeps `2.54.1` MQTT |
| World Viewer | `0.3.0` | April's laptop | Timeline, Conversation, Characters, Scenes, Facts + Meanings (Wizard Mode's first cast), Timers, Mundane view |
| Flock Communicator | `0.5.0` | April's Mac/phone | "The Flock", the house conversation, names and colours per author; text size follows the system and steps bigger (Settings; View menu ⌘+/⌘− on the Mac) |

(Flock Communicator was Flock Communicator until `0.5.0`; the phone shows it as "The Flock". Only the
product and display names changed — the bundle ID, folder, target, and scheme keep the old name, so
APNs, the Keychain item, settings, and CI are untouched. The plan sections below use the old name.)

**Verified live tonight:** Beaky's first words in the room from her own mind (17:32); the first
two-bird scene (21:21, twelve turns, streamed through `dialog-stream`, floor alternating, all in
the Viewer); the first three-bird scene (22:09, Kenny joined — "April, you think pizza could
fly?"); a second Beaky told `logged_in_elsewhere`; one Honeycomb trace per turn end to end.

### 0.3 Evening of 2026-09-12 — after F2 landed (branch `scene-streaming`, #175)

Merged after F2: #176 (crash fix: OpenAI streaming over AsyncHTTPClient — a per-request
`URLSession` aborted on Linux with `_MultiHandle deallocated with non-zero retain count`;
bare scene names are asks; a bird may not claim a scene it was not told about; quiet cameras
are a fact; "about 67 degrees"; April's weather + power sensors). fuzzball: World `0.8.2`,
agent `2.62.5`, house `0.1.3` (agent `2.62.1`+ since 15:40 — the crash is gone; a normal
restart releases the character within a second, only crashes left sessions hanging).

**#175 — scene turns stream sentence by sentence (World `0.9.0`, agent `2.63.0`):**
`SceneTurnSubmission.piece`, `SceneFloor.pieces`, `SceneService.submit` accumulates pieces
(deadline moves out, stale timer ignored, duplicates by index), `joinedLine` on the final
submission, `ScenePerforming.sceneTurnPiece` + `sceneTurn(streamed:)`; the mind's
`consider(offer, speak:)` streams through `StreamedLine` (first sentence decides silence,
per-sentence cleaning, `llm.first_sentence_ms`), `WorldMindService.handle` submits pieces;
Viewer shows the line filling in. Server ask creature-server#192 (`continues` flag) — the
server also found TTS is the floor and is switching to `eleven_flash_v2_5` (no console
change). Beaky on `openai/gpt-5.6-sol` + fast: 1.9 s whole-line p50 vs Nemo 0.85 s; with
streamed turns the first sentence is what matters.

**F3 — the house opens scenes (World `0.10.0`, same branch):** `scenes.open_on` rules
(`SceneOpeningRule`, `SceneOpeningPolicy` with per-event-and-place cooldowns, WorldCore),
the opener task on the world stream in `MongoWorldPersistenceProvider` (region from the
place's `places`, lead first, `house_conversation`), trigger text as a stage note; packaged
`world.json` opens on `camera.person_seen`/`vehicle_seen` at driveway/front door/carport
(300 s) and `door.unlocked` (60 s). Black-box: a posted sighting opens a scene with the lead
on the floor, once per cooldown. April: "That's what we need to replace the MQTT mode on
creature-agent." Also: `creature-house 0.1.4` stops promptly (follow loops cancelled on
graceful shutdown; the upgrade stall).

**Pacing (World `0.11.0`, same branch):** April: "The only thing that matters is time to
first sentence" and "it takes way longer for the long conversations to play out than it does
for the LLM to generate." Server trace: TTS 0.25 s per sentence, `StreamingAdHocSession.sentence`
p50 10.9 s / max 23 s — the playback queue was the latency. The world now estimates
`spoken_until` per scene and offers the next floor `turn_lead_seconds` before it
(`scene.floor_ready` timer, `pending_floor`); Viewer shows who is next. Measured before:
Luna first-sentence p50 0.93 s ≈ Nemo 0.91 s (better tail), Sol 1.39 s; Mango moved to
`gpt-5.6-luna` ("way smarter than Nemo"). Server is switching TTS to `eleven_flash_v2_5`.

**Tuning (World `0.12.0`):** first live scene had ~1 s of dead air per hand-off (server
frames: actual ≈ 0.35 s/sentence + 20 chars/s; estimate at 2.5 words/s ran 25% slow; lead 1 s
< first-sentence latency). Estimator now chars+sentences (`characters_per_second`,
`sentence_seconds`), lead default 2 s; answered floors cancel their deadline timer (no more
phantom `floor_expired`). Kenny moved to Luna at 18:46 (1.3 s a line). `0.12.0` live: hand-offs 20 ms on the
server clock (no silence) — but the queue crept to 15 s by turn 12 because Kenny's voice runs
~11 chars/s, not 20. `0.13.0`: `scenes.voices` per-character pace (Kenny 13 / 0.4 in the packaged
world.json). Real fix remains the server reporting audio length + start (creature-server#199).

**F3 live (2026-09-12 20:08):** carport camera → scene → Beaky speaking in 2.0 s, on April's
own config, MQTT agent stopped. Then 12 turns of "check the lock" → World `0.14.0`
(`house_maximum_turns` 2, fallback line when the lead is silent, cast facts with expiry,
`visitor.expected`) and agent `2.64.0` (house-remark contract: register only — the frontier model
does the inference). **Direction agreed with April:** leverage Sol/GPT-6 for *judgement*, not prose:
(1) facts as facts + recent happenings + `fact_kinds` meanings in Mongo (no phrasing templates,
in code or data); (2) model-gated house remarks (widen the house feed, model chooses silence, world
keeps guardrails, Viewer shows "considered, stayed quiet"); (3) nightly memory job on the expensive
model (episodic facts + persona reflection; `llmMemoryModel`); (4) cutover to prod after (2).
Never point the model at house actions (world rules) or raw texts (on-device Bridge). Plan:
[`judgement-and-memory-plan.md`](judgement-and-memory-plan.md) (steps 2–5, open questions for April).

**Step 2a shipped (World `0.15.0`, agent `2.65.0`):** `recent_happenings` on percepts and offers
(the last 15 min of house/cast events for the region's places, in the world's words); the agent
renders "What just happened around you" and is told to conclude for itself. **Step 2b shipped (World
`0.16.0`, agent `2.66.0`, Viewer `0.2.0`):** facts as facts — one generic line per fact, no
phrasing templates anywhere; `fact_kinds` glossary in Mongo (migration v9, seeded from
`WorldFacts.meanings`, Wizard-editable via `PUT /v1/fact-kinds/{predicate}` and the Viewer's
Meanings mode); `fact_meanings` on every percept and offer. Live 21:35: Beaky reasoned the walk out herself ("I suspect one mysterious person
is making a grand tour of the cameras" — April: "she wasn't wrong") four short scenes opened, one per
rule, and April wants each ("sooner rather than later") → World `0.16.1` adds
`scenes.house_gap_seconds` but leaves it off. Step 2 complete. April's answers (2026-09-12 night): quiet hours 23–07 with no exceptions
("she's my familiar, not a security system"); animals never wake her, people and vehicles do;
house scenes up to three turns with the others joining (World `0.16.2`); nightly memory on Sol,
human-grained ("Jesse was here on Monday", never a timestamp). Next: step 3 (model-gated house
remarks), then step 4 (nightly memory), then cutover.

**Step 3 built (2026-09-13 evening, World `0.20.0` / agent `2.68.0` / Viewer `0.4.0`):** the
house asks — `scenes.consider_on` rules open a `house_consideration` scene; the lead may answer
`[quiet: why]`, the scene closes `declined` with a `house.remark_declined` event and her reason,
shown in the Viewer as "considered it and stayed quiet". Packaged rules: indoor cameras, motion,
April arriving/leaving, lights changing. Then (World `0.20.1` / agent `2.69.0` / Viewer `0.4.1`): nothing new, nothing said —
scene turns need new information for April or the bird answers `[pass: why]`; passes keep their
reason. Live 19:50: scenes now close `everyone_passed` with reasons like "[pass: Beaky already
asked April]", "[pass: joke already landed]"; April: "It feels a lot better." **Step 4a (agent `2.70.0` / World `0.21.0` / Viewer `0.5.0`):** she learns what April
tells her — `[learned: who or where | predicate | value | expires]` tags on replies, stripped from
speech, cast as `facts.given` with April as source and her words as provenance; corrections are
`sighting.identified`; the Viewer shows "Beaky learned: …" with Forget. `llmMemoryModel` in the
agent config for 4b. **Step 4b (World `0.23.0` / agent `2.71.0` / Viewer `0.6.0`):** the nightly memory —
`memory` in world.json, the 3:30 `memory.consolidate` timer, `GET /v1/days/{day}`, the job in
Beaky's agent on `llmMemoryModel: gpt-6-astra`, `memory.episode.<day>.<n>` / `memory.reflection.<day>`
facts kept for years and handed out sparingly. Deploy: World + agents; add `llmMemoryModel:
gpt-6-astra` to beaky.yaml. First live runs 2026-09-13 night, by hand: three fixes fell out (agent `2.71.1` episodes collapsed on one predicate and birds filed as `person:`; agent `2.71.2` re-runs were deduplicated against the last run; Viewer `0.6.2` expired facts lingered as null). Third run: 9 episodes, 19 facts, and she answered "what printer for Kenny's foot?" with "A Prusa, we are a Prusa shop" — two memories joined. Beaky persona 6. World `0.23.1` fixes CI (retention migration on a fresh database). First clock run: 3:30 AM Monday 2026-09-14, remembering the 13th — or sooner by hand: `POST
/world/v1/days/2026-09-13/remember` (World `0.23.0`). The
local-LLM health check no longer runs on the OpenAI backend. Agent `2.71.3`: learned things about
a bird go on `character:` (one `EntityNames` resolver for tags and memory); the contract asks for
an existing kind first and not to re-keep what another bird just kept.

**First clock run (2026-09-14 03:30:00, 0.1 ms late):** 12 episodes, 28 facts, everything April
said after midnight included (Hopper the ID.4, OpenEVSE, SRE, WordPress, feeders), reflection
in her voice. Two faults fixed in World `0.24.0` / agent `2.72.0`: a re-numbered day left the
by-hand run's slots behind (re-remembering now replaces the day, via `predicate_prefix`), and
Hopper was filed as `person:hopper` (`thing:` kind). A third, found when Mango said "that fact is not in my
database" about the car: the 40-fact page is newest first and the night's 28 memories out-ranked
the `vehicle.*` facts — memories are now fetched and trimmed apart from the day's facts. Also:
the scene tests' fixed-date offer went stale on 09-14 16:33 UTC — made at run time now. April is on macOS 27 / Swift 6.4; Linux moved
to 6.4 on 2026-09-30 once 6.4.0 shipped (floating on `6.4` in CI, `Dockerfile.debian`, and the
`swift:6.4` image).

**To do, in order:**
1. ~~Check the 3:30 clock run~~ done; re-run the 13th once 2.72.0 is deployed to clear the ghosts.
2. ~~`docs/information-bridge-plan.md`~~ written and revised 2026-09-14 evening: six steps (wall + hub → WeatherKit → address book → calendar → mail with orders as entities → Messages via `chat.db`), each with a moment; April answered the open questions the same night. **Step 1 begun:** the Information Bridge app (`0.1.0`, `io.opsnlops.Information-Bridge`, macOS, not sandboxed) with a durable outbox, its own `bridge.online` heartbeat, a test-fact button, and the five sources listed off; `docs/information-bridge-manual.md`. First `bridge.hello` landed on prod 2026-09-14 5:50 PM. **Step 2 built** (Bridge `0.2.0`): WeatherKit facts on `place:outside`, hourly, cast on change, glossary seeded, attribution shown; entitlement registered by April. **Step 1 finished** (World `0.25.0`, Viewer `0.7.0`): `fact_kinds.audience`, one-hop links, `GET /v1/entities/{id}`, the Entities panel. Deploy World 0.25.0 to prod. **Step 3 built** (Bridge `0.3.0`): the address book — People window maps cards to `person:*`, the whole card cast, phone/email/address world-only. **Step 4 built** (Bridge `0.4.0`, World `0.26.0`): the calendar as `event:*` entities linked to mapped people; the world's visitor rule (`calendar.at_home`). Deploy World 0.26.0 (the packaged world.json has the `calendar` block). **Step 5 built** (Bridge `0.5.0`, World `0.27.0`): Mail straight from IMAP (SwiftMail; the MailKit extension and AppleScript backfill were replaced the same night, Bridge `0.6.0`); orders as `order:*` (Apple Intelligence on-device fills item names); the world's delivery rule casts `delivery.expected` on the house when an order is out for delivery — the founding moment as a rule. Deploy World 0.27.0. Add the IMAP accounts in the Bridge's Settings. Bridge `0.6.3` (#179): a carrier's "arriving tomorrow" becomes a day judged from the mail's date, the window is dropped once delivered, and `order.last_heard` tells the birds how old the news is — no more June shipments "expected tomorrow" in September. Bridge `0.7.0`: April found the card→person map "one-shot" — it now lives on the card itself (a URL labeled **Beaky**: `person:jesse; general contractor`), editable in Contacts anywhere, and a `Beaky: person:jesse` line in a calendar event's notes beats the guess; the old `contacts-map.json` is written onto the cards once. (Notes field needs Apple's restricted entitlement — URL instead.) Bridge `0.7.1`: Mango still said "expected tomorrow" after the fix because `GlossarySeeder` never updated an existing meaning — it now updates the Bridge's own (never a Wizard's), and the order meanings say the news is as of `order.last_heard`. Then Mango repeated her stale line verbatim from `scene.last` and Beaky passed as "already answered": reworded `scene.last` live on prod (a record of words, not facts; a question asked again gets a fresh answer) — Beaky then corrected Mango ("the record is from June, so it has probably already arrived"). Agent `2.72.1` + World `0.27.3` (built, **not yet deployed**) carry that as the defaults and limit "already answered" to this scene. Bridge `0.7.2`: Mail showed "no password" after April was out — the Keychain refuses reads while the Mac is locked and the error was swallowed; passwords are now stored `AfterFirstUnlock` and a refused read says why. **Step 6 built** (Bridge `0.8.0`, 2026-09-15 evening): Messages via `chat.db` (Full Disk Access), texts from mapped people read by Apple Intelligence into visit / request / news / delivery, cast on the person (`visitor.expected` "on the way (texted 1:40 PM)", `person.asked_april`, `person.news`) or the house (`delivery.arrived`), with lifetimes; raw texts never leave the Mac. Needs: grant Full Disk Access to the Bridge, turn Messages on in Settings, then wait for someone to text "on my way". All six Bridge steps are now built. **Bridge `0.9.0`:** appointments from mail — the pest control company's reminder (April: it emails in advance) becomes an `event:mail-…` plus `house · visitor.expected` for the day, at-home decided by the mail printing the street from April's Me card; the 16:44 "is that April?" would have been "that'll be the pest people". IMAP now fetches headers of all new mail, bodies only for orders/shipments/appointments; IMAP IDLE on the inbox reads new mail at once (poll stays as the net). Mail from mapped people is read for appointments whatever the subject; replies are read as threads (April's quoted words count, the attribution line never); a separate quote-guarded "at April's house?" question settles the place — the cleaning lady's "Re: Sep 16th Cleaning" became `visitor.expected` on the house from April's own "when the crew arrives". Reading version 11. Lesson (twice tonight): the IMAP checkpoint must commit only after the messages are taken, or a stop mid-backfill loses them. **Hardening (Bridge `0.10.0`, Viewer `0.7.1`):** a `KeepAlive` launch agent inside the bundle, registered via `SMAppService` from Settings → Keep Running (start at login, relaunch on quit/crash); heartbeat every 5 min valid 15; the Viewer's health corner shows the Bridge as heard/not heard. Viewer `0.7.1` also fixes the Conversation panel freezing once `april-house` passed 500 items (only the first page was read; it now pages to the end and follows incrementally). Bridge build number = commit count, like the Console. Release build installed on the dedicated laptop 2026-09-15 night (one voice, no duplicate facts; lid-close sleep fixed with `pmset disablesleep`; App Nap stretched the heartbeat to 10 min → Bridge `0.10.2` holds a user-initiated activity). **New: `creature-body` 0.1.0** (`docs/creature-body-manual.md`): the birds' sensors (board temperature, power rails, motors) as `body.*` facts on `character:*`, cast on change, valid ten minutes — "the birds are curious what their sensor readings are". Deb built by CI; deploy on the prod host beside the world. `0.2.0` the same night: Dynamixel servos per servo (Beaky's kind of body - "the special version for my familiar"; her board was not plugged in, so she had nothing to read), the server's counters on `thing:creature-server`, and each bird's runtime state as `body.activity`. Bridge `0.10.3`: one voice (a second copy on the same Mac quits; a Bridge elsewhere with a live heartbeat makes this one stand by until it lapses); strict-timer sleeps (`Task.sleep` doubled on the idle laptop - the real cause of the 10-minute heartbeat); the test host no longer casts to prod. Agent `2.72.2` (2026-09-16): learned names resolve against every entity the mind was shown - no more `person:information-bridge` (the three stray facts retracted by hand); and `[learned:` tags no longer spoken in scenes (Beaky read one aloud at 11:35). **Phase 6 — the proactive departure** (world `0.30.0`, agent `2.72.4`, 2026-09-16 evening): `DepartureRule` beside the visitor and delivery rules - away calendar events get a leave-by from `departures.travel` words (seattle/ferry 90, freeland 20, oak harbor 60 - "Oak Harbor is an hour away"), `house · departure.due` cast until start, `departure.soon` at the 20-min heads-up and `departure.now` at leave-by open house considerations while April is home, once each. Live test: tomorrow's 3:45 training (leave by 3:25; Beaky at ~3:05). **WorldMCP's first catch** (world `0.29.2`, body `0.2.1`): `query_character_perspective` showed a mind's story as 30/30 "Mango body.power" lines since `creature-body` - telemetry from a `body` source is now a fact, never a happening (scenes and the nightly digest), and the body's thresholds/interval are calmer. **Toothpaste** (Bridge `0.10.5`, world `0.29.1`): April ordered toothpaste, the mail reached the world in 46 s (IDLE), and Beaky "couldn't see her orders" - Amazon's subject said "1 Personal Care item", the placeholder filter knew one-word categories only, and the world found orders only by item names. Placeholders now yield to the model's reading of the body; order-words in a question hand the minds the last two days' orders. **WorldMCP** (world `0.29.0`, 2026-09-16, Phase 8): the Model Context Protocol over stateless Streamable HTTP at `POST /world/mcp`, read only, ten tools (`explain_fact` is Why?; `query_character_perspective` is exactly what a mind is handed) and eight resources; `.mcp.json` in the repo points Claude Code at prod. April does MCP at her day job; this makes every debugging session a tool call instead of curl-and-python. **Goodbyes** (house `0.2.0`, world `0.28.0`, 2026-09-16): the cleaners left and nobody said goodbye - a detection was only news when it turned on, and their car had sat "on" for two hours; now an `on` that lasted ≥10 min ending is `camera.vehicle_gone`/`person_gone` ("A vehicle that had been at the driveway for 2 hours has gone."), and the world treats an ending as an occasion wherever its beginning is (no config change). Deploy house + world. Agent `2.72.3`: "no hands, and April's decisions are hers" in the scene contract (the door-lock nagging), and house remarks weigh observed-and-fresh over expected-later (the car a minute after "April just came home"). `0.10.4`: the real cause of the silent heartbeats on the laptop was a half-open connection hanging the outbox's URLSession request (7-day resource timeout) - the world client now has 20 s timeouts. **Why? in the Viewer** (Viewer `0.8.0`, world `0.30.1`, VW-011): right-click any fact → Why? — the fact, the events it came from (who told the world, when, the payload), the facts behind those, and what superseded it, over `GET /v1/facts/{id}/explain` (the same walk as `explain_fact`). Deploy world 0.30.1 with 0.30.0 (the `departures` block). **World `0.30.2`:** the first thing Why? and the MCP showed after the deploy - Kenny had learned `person:april · presence.location = "at the doctor"` at 10 AM, valid until 7 AM, while the house had observed her home since 12:55; the cleaning lady was "here" hours after her car left. Now an observed arrival or departure retracts every *reported* `presence.*` fact about that person (reducers can ask for retractions by prefix; the world resolves them against the store). "I know better than they do where I am." **Phase 9, first slice — beliefs** (world `0.31.0`, agent `2.73.0`, Viewer `0.8.1`, #188, `docs/memory-consolidation-plan.md`): a third memory family, `memory.belief.<n>` on the subject (`{kind, what, salience, since, from}`; kind habit / preference / relationship / self), written by the nightly run after the day's episodes from the beliefs held plus a month of episodes - kept, revised, dropped, added - only on entities the record names; never aged out of a prompt (12 most salient); Viewer shows them under **Come to believe**. First run: the night of 2026-09-16 → 17 at 3:30. Watch for: a belief about April's projects, and a `self` belief on Mango about the database-schema joke. **Tools** (agent `2.74.1`, Viewer `0.9.1`): the minds pull as well as push - with `worldMcpUrl` set, a question from April carries WorldMCP's tools as function tools; the model asks, the mind runs the call against the world on the LAN (`2.74.0` had OpenAI call the world directly - it cannot reach it, and exposing the house's state was not worth it: "B, that's safer"); house remarks never get tools; every call is a `mind.tool_called` event ("looked it up: query_entity" on the Timeline). April: "As the knowledge in the world grows we're quickly going to hit the limit of what we can pre-emptively send in the context to the agent. We're already burning input tokens like they were free." **Decisions in shadow** (agent `2.87.0`, #221, 2026-10-07): OpenAI's new Decisions API asks "would this bird speak?" beside every scene turn and records the probability on the span - no behaviour change. A third of scene turns (320 of 998 in a week) are full calls ending in silence. Live probe: 0.84 s, and 7% for Kenny chiming in after Beaky - exactly the kind of guess to measure before trusting. Turn on with `llmDecisionsShadow: true` per bird; read after a few days (`docs/decisions-shadow-plan.md`). **A quiet hour** (world `0.45.0`, agent `2.86.0`, #220, 2026-10-06): the yard guy set off ~33 camera scenes after April said "ignore the cameras for the next hour"; Beaky: "the bug is giving me a microphone when you wanted quiet, April, and I'm finding something else to say into it." Now the bird keeps it as `house.cameras_quiet` with a span expiry (`1h`), and the world opens no camera scenes while it holds. (Letting the lead pass on house events was judged too big a hammer.) **Backups** (#219, 2026-10-02): `scripts/backup-databases.sh` dumps `creature_server` and `creature_world` from the `mongodb` container nightly at 04:30, checks each archive with a dry-run restore, and uploads to `b2://creature-engineering/database/<db>/`; a bucket lifecycle rule keeps 15 days. Install and restore: `docs/backups.md`. **Nightly reports in the Viewer** (Viewer `0.11.0`, #218, 2026-10-01): April: "Can you add something to World Viewer to let me view the nightly reports by day?" A **Nightly** panel: nights newest first, each bird's letter and episodes by salience, from the memory facts by predicate prefix. **Most likely April** (world `0.44.2`, agent `2.85.3`, #214, 2026-09-30): April: "They always assume it's me. (As we tell them to do.) They don't stop to think." The stage note, `sighting.identified` (now 0.8) and the minds' household rule all say most likely her, look first, her word wins, no drawn-out hedging. Watch: the next delivery or worker on camera. **Follow-ups** (Bridge `0.17.0`, world `0.44.1`, agent `2.85.2`, #213, 2026-09-29): OTel fixed across the board by April (world, gateway, body had no key in `/etc/default` since 9/13; creature-agent's key was unknown to Honeycomb - 401 on `/v1/traces`; creature-mqtt was fine, just idle). Kenny's "tiny moon in my toolbox" is one trace across gateway, world, agent (OpenAI ~1.5 s) and server. Natty's pronouns landed (`identity.pronouns = they/them`) after April added the Beaky link in Contacts - the Bridge's own save hit Core Data 134092, most likely the pronouns Contacts encrypts. Now: world accepts link to a fact's carried trace; the address book re-reads on change; 134092 explained and logged. **Bridge telemetry** (Bridge `0.16.0`, agent `2.85.1`, #212, 2026-09-29): tracing why Jesse's 11:42 text reached the world at 12:58 found nothing to look at - the Bridge logged only to the laptop's unified log. April: "let's add in configuring OTel via the settings (it can't really be configured via environment vars since it's a GUI app)". Settings → Telemetry (Honeycomb key in the Keychain); spans per source run with `message.lag_seconds` per text, per outbox send, per heartbeat; events carry their trace. `Observability` is a library product now (`bootstrapObservability(serviceName:exporter:localLog:)`, `currentTraceHeaders()` shared with the agent). Plan: `docs/information-bridge-telemetry-plan.md`. Next: set the key on the laptop, then read the next late text's lag. Also noticed: creature-world sent nothing to Honeycomb production for 9/28 11:30-13:10 - worth a look. **Pronouns** (world `0.44.0`, agent `2.85.0`, Bridge `0.15.0`, #211, 2026-09-29): April: "I can put pronouns on people's cards in my address book. Let's make sure that propagates into the world so the birds address them correctly." Contacts keeps them encrypted and offers no API, so they ride on the card's Beaky link (`person:natty; friend; they/them`) and the People window; cast as `identity.pronouns` (the birds' own predicate, `WorldFacts.pronouns` in code); the world adds the pronouns of everyone a moment names; every fact line shows them beside the name. **Viewer `0.10.1`** (#209): dragging the Mundane view wide aborted the Viewer - the inspector column had no maximum, so SwiftUI grew the window toward ten billion points; it now stops at 720. Viewer `0.10.2`: the Entities pane then looped on layout until AppKit aborted - its `HSplitView` fed AppKit's split sizes back into the window's; it is plain SwiftUI now (a 260-point list, a divider, the page). Verified by April in Xcode. Viewer `0.10.3` (#210): the window shrinks to a laptop's screen (the detail declares `minWidth: 360` instead of taking its content's), the inspector stops at 560, and the Mundane view draws its JSON lazily line by line - a big entity was one Text too tall to draw, and showed nothing - scrolls to its longest line, copies from a context menu, and is syntax-highlighted in Material Palenight (April: "Way better"). **Next year's lesson** (world `0.43.1`, #208, 2026-09-28): the birds told April on the 27th that Flight School was tomorrow at four - right - and that night's memory wrote that "the entry was actually dated September 27, 2027". The Bridge's year-ahead calendar window adds each recurring event's far-off instance every day, and the day's record lists everything cast that day, so next year's was the only Flight School in it. The record now leaves out calendar entries starting more than two weeks past the day; the false episodes were retracted by hand. **The driver is not April** (world `0.43.0`, agent `2.84.1`, 2026-09-26): the 25th's report remembered the Amazon driver as April - the Hardware order went shipped → delivered with no out-for-delivery mail, so the house counted nobody expected and said "April is home and lives alone, so it is her". Now an order not yet delivered whose `order.expected` is today (or out for delivery since this morning) is a delivery expected: "April is home, and a delivery is expected - Amazon: Hardware - so it is either her or the driver", and no `sighting.identified = April`. Agent `2.84.1`: April stays a person - 2.83.1 let `wizard:april` (a source id in the record) replace `person:april`, and 102 memories were filed there over two nights (moved back by hand). Deploy both before the 3:30 run. **Taking a fact back** (agent `2.84.0`, 2026-09-24): Jesse was "expected" all evening on the 23rd after April said "he's gone now" - a learned fact could be set but never ended - so the house kept telling the birds a camera sighting might be him. A learned value `none` now ends the fact. **Spells** (agent `2.83.0`, world `0.42.0`, 2026-09-22 night): Beaky learned what tonight's TV spell does and filed it on `person:new-spell` - an unfamiliar name fell through to `person:`, and a scan found ~50 birds' "people" that were things, places, groups, the birds themselves, and spells. April: "Maybe we need to classify things as spell: since Creature World is about a wizard rabbit and her familiar." `spell:` is a kind; the learned-fact contract names every kind; a bare name is a person only if it looks like one; groups are nobody. Cleanup of the existing ~50 pending April's approval. **The TV** (house `0.3.0`, world `0.41.0`, 2026-09-22 evening): April, watching YouTube on the Apple TV: "Let's add the TV details to creature-house. I think that'd be fun." Home Assistant has the family room's Samsung (`on`) and receiver (`source: Apple TV`) but no Apple TV entity, so a new `media` mapping kind puts `media.tv` / `media.source` (and `media.playing` once April adds HA's Apple TV integration) on `place:family-room`, which joins `region:home`. State, not story. Also the future STT gate: in a room with media playing, a bird's name first. **Deploy:** world 0.41.0 (packaged world.json with the family room) then house 0.3.0 (packaged house.json with the two mappings). **World `0.40.1`/`0.40.2`:** 0.40.0's search ranking did nothing live (a hit carries only the facts that matched, never the start); 0.40.1 collapsed the series but chose among a random handful of instances ("training" → Aug 27); 0.40.2 looks the series up whole by title and answers with the next session. Tests run a real search over a year of instances. **Notices** (Bridge `0.14.0`, 2026-09-22): the last loose thread - an allowed text sender (the Senders window) can now mean a *notice*, not only a delivery: `thing:<sender> · notice.latest = "Walgreens: prescription ready for pickup (texted 2:10 PM)"` for a day; codes and marketing are nothing, four digits in a row are dropped. Deploy with 0.13.0's calendar-year fix (one Bridge install). **The year, and the coin-flip instance** (world `0.40.0`, Bridge `0.13.0`, #206, 2026-09-22): all three reflections on the 21st said "check calendar years before offering departure advice" - April had not noticed the mistake. Beaky's episode said why: "the explicit calendar entry shown today is dated September 21, 2027". Two causes: the Bridge's `calendar.when` / `reminder.due` carried no year, and a search for a recurring event returned an arbitrary instance of the year the Bridge casts (six identical hits, same score). Fixed: the year is named when it is not this one, and a search answers with one instance per series, the nearest now. **Loose threads, first sitting** (world `0.39.0`, agent `2.82.1`, 2026-09-21 night): the house's "it is her" is now a fact too (`sighting.identified = April` on the place, assumed, 30 min); departures carry the weather (`departures.outside`, default `place:outside`); every silent turn carries a reason; the ferry moved from `person:` to `thing:mukilteo-clinton-ferry` by hand (8 facts); the `HousePresenceTests` audience flake ended (other runs' deck visits are cleaned first). Still to try: `scenes.chorus: when_invited` for a day (April's config flip). Next sitting: the Bridge's "notice" kind for allowed senders. **World `0.38.1`:** the 0.37.0 migration named every old memory after the fact's producer - the `given-facts` reducer, not the mind (the mind is on the event) - so Beaky had no memories for an evening; renamed to hers. **Phase 9 finished** (world `0.38.0`, agent `2.82.0`, #205, 2026-09-21 evening): retrieval - the words of the moment search the mind's own memories through the text index and the 4 best ride along whatever their age (`memory.retrieved_in_prompt`); and a bird knows what it just said - every percept carries `recent_lines`, its own last 8 spoken lines from the world's `scene.turn` record across scenes, and the contracts say never again in other words (the `scene.last` race that had Kenny say one line in two scenes). Personas were already per bird and versioned (`docs/personas/`). What remains of the plan is Phase 10 (replay, hardening) and the loose threads; the exit "characters coherently refer to prior shared experiences and their own previous actions" is met when tonight's three memories land and tomorrow's "how did X go?" answers from an episode. **Each bird's own night** (world `0.37.0`, agent `2.81.0`, Viewer `0.10.0`, #204, 2026-09-21): "What was Kenny's reflection?" - none; Beaky remembered for the flock. A memory now belongs to the bird that wrote it and its predicate says so (`memory.episode.kenny.<day>.<n>`, `memory.belief.kenny.<n>`); a mind is handed only its own (the first `character:` among a caller's subjects is the mind); every bird with `llmMemoryModel` hears the timer and runs its own batch; `GET /v1/characters/{id}/memories` is what a bird remembers; the Viewer groups by bird; a migration renames Beaky's old memories into hers. **Deploy:** world 0.37.0 first (the migration), then agent 2.81.0 on all three with `llmMemoryModel: gpt-6-astra` added to Mango's and Kenny's yaml; tomorrow's 3:30 should give three `memory.consolidated` events. **The night is a batch** (agent `2.79.0`, #201, #203, 2026-09-20): the memory job's two calls go through OpenAI's Batch API at half price ($10/$50 per million on astra); the night in progress is written to `memory-pending.json` and resumed after a restart; a batch that does not finish in 20 h falls back to asking now. Found on the way: the "still remembering" guard held a finished Task and skipped every night after the first until a restart (the 18th's memory never ran) - fixed. `probe-batch` proved the road live 2026-09-20 15:29 PDT: one request, 4½ minutes, usage recorded. **The record is a day** (world `0.36.1`, #202, 2026-09-20): sizing the memory job for the Batch API (#201) found its episodes call reading **370k tokens a night** - the day digest's "learned" section carried every body reading (3,972 of 4,247 lines) and Bridge heartbeat, spelled non-text values out as Swift enum descriptions, and its single 5,000-event read ended at 6:35 PM, so the evening never reached the memory. Fixed: paged to the end, telemetry and heartbeats out, JSON values; ~25-35k tokens a night now. Deploy 0.36.1 before tonight's 3:30 run. The Batch API would halve what remains - dimes a night - April to decide. **It's me** (world `0.36.0`, agent `2.78.0`, #200, 2026-09-19 evening): April came home at 2:36 PM and, thirty seconds after the presence sensor saw her, her car and her at the front door were a "mystery visitor" across three birds; two hours later Beaky was "guessing it's April, but the camera can't tell". April: "when I'm home, it's me on the cameras. I'm the only one that lives here, it's me." The house now says who it saw in the stage note itself - "April is home and lives alone, so it is her" / "April is away, so it is somebody else" / "a visitor is expected - Tamara, for cleaning - so it is either her or them" - from her presence and every `visitor.expected` at that moment; and one household rule sits in both mind contracts (the scene contract had none - "the workshop visitor may still be there" came from a scene). A belief from the 18th ("camera presence reports do not establish identity") was pulling the other way and was retracted by hand; the night's run has today's "If I'm home, you can assume the cameras is me!" to write a better one. Deploy world 0.36.0 + agent 2.78.0 (with 0.35.x's `chorus`/`reminders`/memory knobs). **Senders** (Bridge `0.12.0`, #196): a FedEx package came 2026-09-18 and the birds never knew - the carriers' numbers field was blank and blank meant nobody. Now the carriers that text a delivery are built in (FedEx, UPS, USPS, Amazon), and the **Senders** window lists every number that texted lately and was skipped - count and recency, never the words - so April allows one with a name and a click ("I can allow-list random things from my texts without having to hard code it"); the name rides in the fact ("FedEx: package left at the front door"). Allowed senders are read for deliveries only. **Bridge `0.11.3`:** the mirror works both ways - an event the world lacks is cast again whatever the ledger remembers, so the wiped calendar refills on the first poll. **Bridge `0.11.2`:** the mirror's first night took the calendar down - the laptop's allowed-calendars list matched nothing there, the read returned nothing, and everything in the window looked like a ghost; a source that sees nothing now retracts nothing, and a mismatched allow-list fails loudly. Re-tick the laptop's calendars in the Bridge window to recast everything. **Bridge `0.11.1`:** the world read back - the bloodwork event April deleted lingered because the laptop's ledger had never cast it (cottontail's Bridge had); calendar and reminders now retract "ghosts" the world holds that they no longer want, on every poll. **Reminders** (Bridge `0.11.0`, world `0.34.0`, #192): April's reminders as `reminder:*` entities (title, due in words + timestamp, all_day, list, priority, completed, for); only the day's ride in an envelope (the week's on a time question, six at most - "we should only send her that day's reminders, to save on tokens"); `ReminderRule` opens a `reminder.due` house consideration once when one falls due while April is home (day-only ones at 9). Needs Reminders permission on the laptop and the Settings toggle. **Bridge `0.10.6`:** a deleted calendar event took up to an hour to leave the world (hourly poll only); the Bridge now re-reads the calendars the moment EventKit reports a change. **Live: 4,196 cached of 8,723** on the second call (2026-09-17 22:08). World `0.35.0` trims the moment (facts 30, happenings 12, episodes 6, beliefs 8, `body.*` only on request) and adds `scenes.chorus: always | when_invited` (default always - April's choice). **Found it** (agent `2.77.5`, #191): `probe-cache` (with April's 24-hour key, run from here) showed a plain prefix caching 3/3 on every tier/key/effort/format, while the client's own request with the world's tools cached nothing across byte-identical rounds. Two causes: the moment went out as a *second developer item*, and the provider folds all developer messages into one instructions block hashed whole - so a moment changing every minute emptied the cache every call (0 of 3,847 as developer; 3,798 as user). The moment is now a user item prefaced as the world's note. And JSON key order: unsorted tool schemas hit on round two, missed on round three - sorted keys everywhere. **Cacheable for real** (agent `2.77.0`): the first measurement said 2% cached - the "stable" item carried who was present in scene order, the situation, and only the envelope's meanings. Now: persona for everyone (sorted) + constant contract core + the whole glossary (held by the mind, refreshed every 10 min) in the stable item; "Here now: …", the situation, facts, story, time in the moment. Watch `cached_tokens / input_tokens` tomorrow. **Cost is measured** (agent `2.76.0`, 2026-09-17 evening): every OpenAI round is a span with the provider's usage (input / cached / uncached / output tokens) and `llm.call_kind` (question / scene / house / memory); `creature_agent.llm.tokens` counter. Next: read a day of it, then trim the envelope by the numbers. **First beliefs** (2026-09-17 3:30 AM): twenty, and good - Beaky on herself ("I have repeatedly turned tentative plans into confident claims - an important weakness to watch"), Kenny's missing-parts worries as stale, Tamara "usually arrives around three" - and two carried phone numbers (Polly's, Jesse's) because the day's record had them: agent `2.75.5` scrubs phone numbers and emails from every memory before it is cast; the two were retracted by hand. **The departure worked** (2026-09-17 3:05 and 3:25 PM) - and taught two things (agent `2.75.5`, #193): all three birds said the same sentence ("tell April plainly, once" read as each bird's instruction) and, home from the gym, they "could not tell who" came through the door six minutes after the presence sensor said April was home. The contract now makes the presence sensor the authority and gives the departure line to the first bird alone. April: "A bird shouldn't just repeat what someone else said"; "they need to trust the presence sensor more." **Search** (world `0.33.0`, agent `2.75.2`, 2026-09-17 ~02:30): Beaky's first real look-up asked the world for "Tamara" and was refused (`invalidNamespacedID`); the world knew `person:tamara`. Now a wildcard text index over the facts collection backs `GET /v1/search?q=` and the `search_world` tool - entities best first with the facts that matched, stemmed - and every tool takes a name where it wanted an id. "Leverage MongoDB to make magic, it'll make Mango proud." Retest passed 2026-09-17 05:29: three `search_world` look-ups in a minute (Tamara, Jesse, Polly's number) - and the last one read a phone number aloud: world-only facts came back through the tools. World `0.33.1` / agent `2.75.4`: a mind's `tools/call` carries `_meta.audience = "minds"` and never gets a world-only fact. **Cost** (world `0.32.0`, agent `2.75.0`, 2026-09-17 ~01:00): the round rule - once everyone has had a turn a scene goes on only if the last line asked for more (a question, another bird named); `maximum_turns` 12 → 6; twelve scenes tonight had ~80 turns and ~35 were passes, each a full model call. And the prompt laid out for the provider's cache: persona + contract + glossary first, the conversation, then the facts of the moment in their own system item before the newest turn; `prompt_cache_key` per bird. Next: record `usage` (input / cached / output tokens) per call kind on the llm span, then trim the envelope. Set `worldMcpUrl: http://127.0.0.1:8001/world/mcp` (the world's own host) in Beaky's agent.yaml (and the chorus's) on deploy. Viewer `0.9.0`: the Facts tab's **Tree** mode - kind › entity › family › fact with counts and a search field ("I want to be able to browse the facts in a tree"), and the evidence under every word on Meanings - count, subjects, basis, producers, examples to scry - so a meaning is written to what the world actually holds. **Outside light** (house `0.4.0`, world `0.46.0`, #222, 2026-10-10): `sensor.outside_light_level` (lux) becomes `environment.light_lux` on `place:outside`, glossed with bands (dark / dusk / overcast / sun) so the birds read it as a person would. Measurements gained `minimum_change_percent` - a move must clear both it and `minimum_change` - because lux spans 0 to 100,000 and no fixed step serves dusk and noon; light uses 10 lux and 50%. Deploy: the packaged `house.json` is a conffile, so add the mapping line to the live `/etc/creature/house.json` if dpkg keeps the old one; deploy the world so the glossary seeds the meaning. **Daylight** (world `0.47.0`, #223, `docs/daylight-plan.md`, same day): Mango said it - "one bright reading only tells you what the sky is doing now. A threshold plus a falling trend would catch dusk" - and April said build both. `DaylightRule` (with `DaylightTracker` holding the arithmetic) hears every `light_lux` reading on the stream: `environment.light_trend` (brightening / steady / dimming against half an hour ago, 45-minute life, inferred), and `daylight.dusk` / `daylight.dawn` when the light crosses 100 lux after / before noon, once a day each - happenings, and dusk a `consider_on` occasion in the packaged world.json. Deploy: the world, and add `{ "event": "daylight.dusk", "cooldown_seconds": 3600 }` to `scenes.consider_on` in the live `/etc/creature/world.json` if dpkg keeps the old one. The first dusk fired at 6:43 PM that evening (60 lux, sunset 6:30) and Beaky, Caroll, and Mango noticed it. **No stuck "Streaming" exchanges** (world `0.47.1`, #224, same night): April's Exchanges list was full of "Streaming / Nothing said yet" rows - the world opened a `dialog-stream` when a scene opened, and a scene nobody spoke in (a declined house consideration) is never closed to the performer, so the session was never finished and the server's exchange record stayed `streaming`. The stream now opens on the scene's first spoken sentence (~60 ms on the first line; sends per scene are chained so a second sentence can't open a second session or overtake the first), and a server refusal found then is a `scene.stage_problem` from that turn. The server half - record the exchange on the first text, mark abandoned ones failed, a `cancel` endpoint, clean up the old rows - is creature-server#222. **Hung scenes, and "given"** (world `0.47.2`, #226/#227, 2026-10-13 night): April said "I purposely haven't given the Internet a way to talk to y'all" and the scene hung - twice. The word "given": the facts text index (`facts_text`, `"$**"`) took every string in every fact, history and bookkeeping too, so "given" matched the `given-facts` producer of every fact ever taught and the memory retrieval took 5.3 s - twice per utterance (ingest, then the floor offer). That crossed the API's 10 s limit, whose task-group race *cancelled the work* mid-`offerFloor`: the scene was saved with Beaky's floor but the offer and its deadline timer never went out. Now: facts carry `search_text` (subject, predicate, value strings only; unset on supersede) under a new `facts_search` index (migration 13 drops the old one and backfills); a request past its limit answers 504 but its work runs to its end; and a 30 s sweep moves on any open scene whose floor deadline passed a minute ago with no timer - or closes it as `lapsed` past five minutes, so the scene hung at deploy is closed rather than handed to Mango. **A visit that ends, ends** (world `0.47.3` / agent `2.87.3`, #228, 2026-10-14): the propane supplier came at 8:21 AM; all four birds kept it on `thing:propane-supplier` (`visitor.expected` ×2, `visitor.purpose` ×2) until midnight. April said at 1:34 and 1:50 PM they were long gone; the birds learned only a note on the carport, nothing ended the supplier, and every camera scene's stage note said "a visitor is expected - today, refilling the big tank -" all afternoon - the cleaner's car too. Now: ending `visitor.expected` (`none`) or casting `presence.state = away` on a visitor retracts every reported `visitor.*` fact on them; the stage note names the visitor and says when it was said ("the propane supplier, today, refilling the big tank (said at 8:22 AM)"); the learning contract keeps someone already here for a span (`2h`), never `today`, and ends a visit on the visitor, not the place. Plan: `docs/visitor-ending-plan.md`. **Next: learning that lasts** (planned, not built; #229, 2026-10-14 late): April told the birds about flight training, and the record split it between September's `flight.*` and tonight's `person.flight_*`; Mango's `person.flight_training` replaced Beaky's (gusty-wind practice) five minutes after she kept it. Cause: a mind's page is the 30 newest facts, so September's names were never in view, and retrieval searches only memories. Plan: retrieve learned facts by the words of the moment, plus two contract sentences (one value per name; name the family by topic); Beaky as nightly librarian (rewrite / retire / merge / kind meanings, watching mode first, unsure merges as questions for April); `Fact.origin`. Vector search deferred: if the logs show paraphrase misses, MongoDB 9 + `mongot` after a restore test. Plan: `docs/durable-learning-plan.md`. **The GenAI semantic conventions** (agent `2.88.0`, #230, 2026-10-15): Honeycomb listed zero AI conversations - the agent wrote its own `llm.*` names. Now a turn is `invoke_agent {bird}` > `chat {model}` per round > `execute_tool {tool}` (tool calls had no spans before), with `gen_ai.conversation.id` the scene (a lone question: its consideration; the night: its run), the spec's usage, response, finish-reason, and time-to-first-chunk attributes, reasoning tokens (newly read), and the `gen_ai.client.inference.*` / `gen_ai.invoke_agent.duration` / `gen_ai.execute_tool.duration` metrics on the spec's buckets. The old `llm.*` attributes and `creature_agent.llm.tokens` are gone, not dual-written (April: "Following the standard is better than backwards compatibility") - Honeycomb boards need moving to `gen_ai.*`. `llmCaptureContent` (`off`/`output`/`all`, default `output`, April's choice) puts the birds' answers on the spans; the persona and contracts never. Every name lives in `GenAITelemetry.swift`; the spec is Development and unreleased (`1.42.0-dev`). After deploy: `list_aiconversations` in production should show one row per scene with the birds in the Agents column. **WorldMCP too** (world `0.48.0`): the world serves each MCP message as a SERVER span (`tools/call query_entity`) parented on the trace the mind puts in `params._meta`, and the mind describes its call on its `execute_tool` span (no second span, as the MCP conventions ask), so a look-up is one trace across both services; `mcp.{client,server}.operation.duration`. Plan: `docs/genai-semconv-plan.md`. **Learning that lasts, Ship 1** (world `0.49.0` / agent `2.89.0` / Viewer `0.12.0`, #229, 2026-10-15): `Fact.origin` (who kept it; migration 14 backfills from the event); six learned facts retrieved by the words of the moment beside the newest thirty (checked first against April's real lines - the text index finds `flight.hardest_part` from "landings are still the hardest part", so no vector search yet); the contract names a family by topic and keeps one value per name; Beaky (`librarian: true`) files what the minds kept each night after remembering - **watching only**: one `memory.filed` event with the proposal, shown in the Viewer's Nightly panel, nothing applied. Next: read a night or two of proposals, then Ship 2 applies them (rewrites from `librarian:beaky`, `entity.same_as`, kinds into the glossary). Deploy needs `librarian: true` in `/etc/creature/agent/beaky.yaml`. Plan: `docs/durable-learning-plan.md`. **Thirty facts worth reading** (world `0.50.0` / agent `2.90.0` / Viewer `0.13.0`, #231, 2026-10-15): April - "the goal is to make the 30 facts we deliver to the LLM to be high quality facts". Beaky's thirty for a landings question were 29 state (8 pronouns/rooms, 7 sensors, 6 forecasts, 4 sightings, 4 TV/door/presence) and 1 thing April had said. Now the stage and the folded state (`environment.now` with the light's trend beside the light, as Mango likes; `forecast.outlook`) ride beside the thirty, so the thirty are what the birds learned. The Viewer's new **Page** panel counts a bird's page by what it holds; `GET /v1/characters/{id}/perspective`. After deploy: the same landings question, counted again. Next: Ship 2 of the librarian, so the learned facts that now win the slots are full ones. Plan: `docs/page-quality-plan.md`. **After deploy, measured** (0.50.0): the landings question's thirty went from 1 thing April had said to 17. **A fuller page** (world `0.51.0` / agent `2.91.0` / Viewer `0.13.1`, #232): each memory once (three copies of one evening had taken half the episodes), whole beliefs (a 400-character cut had ended them mid-word), one line per calendar event and reminder, and memory meanings by family (each memory had pasted its family's meaning into the uncached moment). Held back: the birds' all-day sightings. Plan: `docs/page-quality-plan.md`. **Learning that lasts, Ship 2: applying** (world `0.52.0` / Viewer `0.14.0`, #229, 2026-10-16): two nights of proposals said the rewrites are good and merging ids is where the danger is (a *sure* merge put the small workshop room together with the pole barn, the new workshop). So nothing applies without April: `GET /v1/filings/{id}/review` holds each item against the record now (ready / stale / guarded / applied; protected visitor, presence, sighting, cameras and pronoun kinds; a kind already meant; birds never merged; a rewrite ends at the earliest end of what it replaces), and `POST /v1/filings/{id}/apply` runs it again and applies April's checked items that still stand as one `memory.filing.applied` from `librarian:beaky` (`FilingReducer`: rewrites derived from what they replace, retires ended, merges `entity.same_as` + moved facts; later keepings on a merged id redirected on accept). The agent is unchanged (the proposal is the shared `LibrarianProposal`). Viewer: checkboxes in the Nightly panel, sure merges checked, unsure unchecked, Apply checked, then applied/skipped per row. Deploy World 0.52.0 and Viewer 0.14.0, then apply tonight's filing with the workshop merge unchecked if it comes back, and count Beaky's page before and after with the landings question. Plan: `docs/durable-learning-plan.md`. **Applied live 2026-10-16** (28 rewrites, 4 retires, 4 merges, 29 kinds; the workshop merge left unchecked): Beaky's landings page went to 34 learned of 36, 22 of them filed by the librarian. The rewrites were stamped with the moment of applying, so they outranked the day's conversation; **world `0.52.1`** dates a filed fact by the newest fact it replaces (a moved fact keeps its age), and migration 15 repairs the first filing. The big `flight.training` rewrite was stale (Mango's booster news replaced `person.news`); expect it again tonight. Token costs next (#235). **The librarian renames ids filed as the wrong kind** (agent `2.92.0` / world `0.53.0` / Viewer `0.15.0`, #236): the nightly memory had filed Rocket Taco and UUCWI (April's church) as people, and the resolver re-filed Caroll's belief there every night. `GET /v1/librarian/kind-candidates` lists persons nobody named a person; Beaky proposes `renames`, reviewed as a merge into the right-kind id that moves memories too; the redirect stops the re-filing. Deploy World first (the agent files without candidates against an older World), then the agents and Viewer; the next night's filing should offer `person:rocket-taco → place:rocket-taco` and `person:uucwi → place:uucwi`, and leave `person:adlai` alone. Next: the memory prompt says the kind itself, then token costs (#235). Plan: `docs/durable-learning-plan.md`. **The birds went quiet 2026-10-16 22:55–23:06** (#237): Creature Server dropped the World's dialog-stream starts before reading them (no server span; not ElevenLabs, not resources, not Apache: creature-server owns :8000), and the World gave up on the first. **World `0.53.1`** sends a fast-dropped start or whole dialog again (twice at most; turns never) and reads every turn body. Why the server drops them is open (its oatpp log for the window). Separately, creature-mqtt's websocket has been reconnecting every ~2 s through Apache (502 "Error reading from remote server", likely the day's apache2 update) because its backoff resets on every connect (#238). **2026-10-16 late: agent 2.93.0 (#239, docs/entity-kinds-plan.md), the minds say the kind.** April: "Rather than use things like guessing with string splitting, go ask the minds" and "We could even use the decisions API since it's cheap." Learned tags and memory episodes name every subject `kind: name` ("place: Rocket Taco"); a bare name the world doesn't hold is one Decisions API `choice` (person/place/thing/spell/nobody) on gpt-6-luna from the name, the tag, the last six turns of the conversation (April: "add in some of the conversation") and the reply, about 360 tokens, off the speaking path; with no answer it isn't filed (`agent.learned_unnamed`, `memory.unnamed`). Every word list in `EntityNames` is gone (thingWords, placeWords, looksLikeAPerson, isMisfiledPerson, the group test). The Decisions shadow (#221) is removed, since it was ruled out; `llmDecisionsModel` stays. The choice wording was tried live on fifteen made-up names (14/15; venues are places, events are things). Next in #239: the librarian judges `person:` kinds itself in place of `FilingDesk.kindCandidates()`'s prefix test. **2026-10-16 night: agent 2.94.0 / world 0.54.0 (#240, docs/house-tag-plan.md), the bird asks the house, an experiment.** April: "Let's start with the house tag as an experiment." With World `"house_asks": "mind"` (default `words`), `SceneRequestRule` doesn't run at ingress; `GET /v1/house/asks` gives the agent the 26 scenes for the stable item, and a reply to April starts with `[house: Normal Evening]` when she asks, however she puts it (her own question: "Do I have to say the exact scene?" No). The agent casts `house.scene_requested` from `mind:<bird>` the moment the tag arrives, before speech; the World accepts it only in `mind` mode and only for an offered scene. Tried live on gpt-6.1-sol and gpt-6-luna: 8/8 clear asks and mentions right, including "make the evening normal" → Normal Evening and "lower the key" → Low Key. If it holds, delete `SceneRequestRule`'s `triggers`/`fillers` (#239). Measured for the speed talk: Beaky's first sentence p50 1.5 s, p90 2.7 s; chorus p50 0.9-1.1 s; ElevenLabs first byte p50 190 ms; a Decisions call ~230 ms. **World 0.54.1:** the packaged config (`debian/creature-world.json` → `/etc/creature/world.json`) sets `"house_asks": "mind"`, so the experiment is on in production. **2.94.1 (#217):** Swift 6.4.1 shipped with swift-build#1770; `debian/rules` drops `--build-system native` (a static release build of creature-cli and creature-world on `swift:6.4-trixie` = 6.4.1 links with no Swift dylibs). The Linux check is plain `swift build` again. **First live run of the house tag (2026-10-16 21:30):** "lower the key" → Low Key, "make the evening normal" → Normal Evening, "make it cozy" → she asked (Low Key or Sleepy Time), "Low key" → Low Key; tag never spoken; request 2-3 s after April's words (the tag is read with the first sentence), Home Assistant 1.4 s (Low Key) to 5.4 s (Normal Evening). CI's Debian build passed on 6.4.1, #216 closed. **World 0.55.0 / agent 2.95.0 / Viewer 0.16.0 (#241): scene descriptions.** `house_scenes` store seeded from 26 drafts in `debian/creature-world.json` (written by Claude from ha-config/scenes YAML); Viewer edits win; the Viewer has a House panel. Set aside: At Sunrise, At Sunset, Carport Motion, and the six wall-button scenes (April: "I don't use those anymore"). Blue Fire has no YAML (a Hue scene), description left for April. Side flaw seen in the live test and left for April: with descriptions, gpt-6.1-sol now sets a scene on a stated plan ("I'm going to do the dishes" → Kitchen Cleanup, "about to hop in the shower" → Shower Time) where gpt-6-luna offers it. **World 0.55.1:** April edited eight scenes in the Viewer (2026-10-16 night) and her words are now the packaged drafts too: Bedtime, Blue Fire, Sleepy Time and Up Late set aside; Low Key "set automatically at 9pm on school nights"; Kitchen Cleanup "makes music play in the kitchen"; Work at Home on Whidbey Island, not Seattle. **World 0.56.0 / agent 2.96.0 (#234, #235):** orders become history: delivered +3 days, shipped/placed quiet 14 days (April's choices), by `order.updated_at`; one `order.settled` per order, `OrderReducer` ends its `order.*` facts (kept as history); the first sweep after deploy settles the backlog at most 100 a minute. The librarian recommends retiring mind-kept deliveries older than three days (thing:speaker). Chat spans now carry `gen_ai.usage.cache_creation.input_tokens`: a day of it is the before number for #235 step 2 (an explicit cache point after the stable item). **2026-10-17, agent 2.97.0 (#235): the chorus shares one cache.** Baseline overnight: scenes 1.04M input, 54% read, 45% written; the nightly memory 579k, 100% written at 1.25x, never read. Probes: caches cross API keys in the org; the per-bird `prompt_cache_key` was what blocked sharing. Built: explicit mode everywhere (only marked parts written), the stable item split into [shared part][persona] cache points in one developer message, the conversation so far cached, `prompt_cache_key` = the model. Live probe of the layout: Kenny read Mango's 4,632 shared tokens and wrote only his 365-token persona; the moment is uncached, never written. Also: the usage log line used the spans' `gen_ai.usage.*` names as text, which typed those Honeycomb columns as strings; it now uses `llm.usage.*`; retype the columns to integer after deploy. Watch: the persona now comes after the contract in each prompt; check the birds still sound like themselves. **Agent 2.98.0 (#235): knowledge in cached layers.** Measured after 2.97.0: warm calls write 0 and read ~6.6k, the chorus shares (Caroll/Mango read Kenny's 6,112), ~15% off a warm call, but ~5.3k a call was still fresh because the moment opened with the clock. Now: the bird's `remembered` facts (fixed until 3:30 AM) and the `reported` facts each come before the moment as a cache point, oldest first; then the moment (clock, observed facts, happenings, recent lines), then the script. Every time is a timestamp, never "(N minutes ago)" (April: "a frontier model can determine 'about ten minutes ago'"). Watch: the birds still judge recency right. **Agent 2.98.1:** 2.98.0 was a regression - every scene call wrote ~4k at 1.25x that was never read back, because both layers carry what the scene's words call up (recalled memories, mentioned people's facts). The cache points are off again; the layers return as cache points only once the World marks what is standing for the day. Also: the reported layer was never shared between birds (it follows each bird's own persona). **2026-10-17, the cost review (docs/token-costs-plan.md "Review"):** in dollars the nightly memory (Astra, ~$135/mo) and Beaky on Sol at the fast tier (2x, ~$137/mo) are the spend; the chorus (Luna) is ~$14/mo. April moves the memory model by config, keeps beliefs nightly for now. Tier benchmark: Sol standard adds ~0.8 s to the first word; Luna is the same fast or standard (and caches are per tier). **World 0.57.0 / agent 2.99.0 (#242): the day record trimmed**, 2026-10-16 ~98k -> ~19k tokens a bird: no `facts.given` happenings, no memory writes in `learned`, last forecast only, one spoken timeline. Next (#239): `body.*` behind tools, dropping the `onRequestPrefixes` word list. **World 0.58.0 / agent 2.100.0 / Viewer 0.17.0 (#243): each memory is its bird's to share.** April asked the birds whether to keep reading each other's memories; they said keep it, with a per-memory gate and the owner attached, and then chose that the month already written stays private ("Old memories get privacy too, even before anyone adds a mark"). From tonight each episode, belief and reflection carries `"shared"`; the World gates by `_meta.mind`, and `query_timeline` is gated too. Shared memories will be scarce for a while: tonight's beliefs get marks, the old episodes stay private. Open: `query_day`'s `learned` can carry world-only facts (#244). **Agent 2.100.1:** told only that another bird's memory was "shared with you", Beaky said "Yes, April, I can look up Caroll's memories" with none shared (no lookup made); the contract now says they reach a bird only when shared. The live gate checked out: as Kenny, April's page holds only his 248 memories of the 882. **World 0.59.0 / agent 2.101.0 / Viewer 0.18.0 (#245): the standing page is cached.** With the chorus' nights on Sol (~$50 → ~$10/month), a Beaky reply's ~5.3k fresh tokens are ~90% of its ~2.3¢; the words displaced standing facts (a name joined the subjects of the capped page), so the layers never matched. Now standing = the page with no words, called up = the rest, marked in `called_up`; fold ids are stable; the agent caches the standing memories and reported layers again (five points in a conversation, probed OK). Expected ~1.1¢ a reply; check reads ~9.5k on Beaky's spans. Found: `knownPeople` drops anyone without a relationship (#246, not fixed here). **Live 2.101.0:** Beaky reads 10,528 cached (was 6,748), ~1.8k fresh, ~1.0¢ a reply (was ~2.3¢); one 1,416 write when the world learned something. But 0.59.0's second pass added ~200 ms to ingest (p50 870 → 1,074 ms), so **World 0.59.1** gathers only what the words add beside the standing page (local: 853 ms vs 911 for the old single pass). Side items: the last tool round drops the tools and misses the cache (keep them with `tool_choice: none`); DaylightRuleTests flakes as the shared test DB fills (#247). **World 0.59.2 (#246):** a name in the words now calls up a person known only by a description or the address book (2 of 11 people were hidden; `knownPeople` stored "no relationship" as a double-optional nil, which removed them). Live 0.59.1: ingest back to ~830 ms, Beaky reads 10,509 across the World restart. **#248 taught places, slice 1 (house 0.5.0 / World 0.60.0 / Viewer 0.19.0):** April's phone fix → `location.gps` (world-only, 30 min); Places panel map. Next: "Beaky, I'm at the dentist" pins `place.geo` (slice 2), then `$geoNear` infers `presence.place` (slice 3). **#249 CI green again** (tests only): every test target shares one tracer (`Tests/TestTracing`); page-coverage checks name their own subjects. **#251 World 0.60.1:** the thirty are up to 30 reported facts (cached all day) plus up to 15 of the moment (`maximumMomentFacts`); a camera sighting no longer pushes the oldest told fact off and rewrites every bird's cache. #247's cause found: `currentFacts(about:predicate:)` caps without a sort. **#253 agent 2.101.1: the librarian proposes only what the World can file.** April could apply 4 of the 19 items filed on 2026-10-19 (38 of 59 over three nights): the rest touched protected kinds, merged ids merged already (no merge moves `visitor.*`, so `person:jessie` stayed in the record), or meanings that exist. The record now leaves out protected and world-only kinds and ids merged away, holds what the librarian filed before ("filed by you"), and the proposal drops a rewrite onto a name it would end and a meaning that exists; replayed on the live record, all 15 drop. Side flaw, not fixed: those `visitor.*` facts stay on the merged ids. **#254 agent 2.102.0: the librarian hears April.** Her answers came in conversation, where a bird can only keep new facts (on the 20th she mapped the workshop facts field by field, and Beaky wrote `entity.same_as` herself for "these are the same"); the record now ends with last night's questions and every line a person said to the birds that day (`/v1/days/{day}`), and her word settles a question: a rewrite moves a fact onto the subject she names, a same she states is sure. Checked against the live World, read-only: the 20th's prompt holds her workshop answer and the three questions. Not covered: a written-over value moving subject (the new workshop's hard floor; April re-tells it). **#255 agent 2.102.1 / World 0.60.2: birds never keep the World's own kinds.** The cause: a bird's glossary was the World's whole glossary, `entity.same_as` and `location.gps` included, and the contract says to use a kind from it when one fits. The glossary now holds only what a mind may hold (audience `minds`, not world-only by nature); the contract says "two names are one thing" is the librarian's, from April's words; the World refuses a mind's `facts.given` on its own kinds (`refusedKeeping`, 400). Cleanup: April Forgets `person:amber entity.same_as` ("person: Amber") in the Viewer; the two valid ones stay (what she asked for, and memory-only ids, so the same as an applied merge). Not covered: the librarian can't merge an id holding only memories. **#248 slice 2, agent 2.103.0 / World 0.61.0 / Viewer 0.20.0: April teaches the birds her places.** "Beaky, I'm at the dentist" (away) → the bird keeps `presence.place = place:dentist` (a learned value named with its kind is now a link) → `PlaceTeachingRule` pins `place:dentist place.geo` (GeoJSON point, radius 75–500 m, running mean of fixes, world-only) from a fix ≤15 min old and ≤100 m, never at home → teal circles on the Viewer's Places map. Check live: say it away from home, watch the place appear where she is. Next: slice 3, `$geoNear` infers `presence.place` when she's back at a taught place. **World 0.62.0 / Viewer 0.21.0:** `/health` adds `migration_version` (15, present when ready); the Viewer's footer reads `MongoDB ok · contract v1 · migration 15` instead of a bare "schema 1", which was the wire contract's version, never the database's. **#244 World 0.62.1: the day's record is the minds' view.** Places slice 2 checked live 2026-10-22. "I'm at the dentist" pinned from a fix 35 s old and "I'm at the gym" from one 4½ min old, and coming home ended both. But `/v1/days` (the nightly memory's input and a bird's `query_day`) carried both points in `learned`, along with the calendar's raw times and order timestamps. It's now built without world-only kinds (glossary audience `world` plus `WorldKnowledgeLimits.worldOnlyPredicates`, one helper `FactKindRepository.hiddenFromMinds`); 14 of the day's 55 lines go. Seen too: a still iPhone sends no fix (39 and 70 min gaps), so `location.gps` lapses and a place pins only when taught soon after arriving. Slice 3 must not end an inferred place on its fix's age. Next: April drags a place on the Viewer's map (hers stays put: "Keep mine"), then slice 3. **#258 World 0.63.0 / Viewer 0.22.0: April moves a place on the map.** Drag a place's pin to move it, and its east-edge dot to set its reach (75–500 m); it saves on release. `PUT /v1/places/{id}/pin` casts `place.geo` from the Wizard with `placed_by`, built by the rule's own `PlacePin`; 404 for a place never pinned, 400 for a non-Wizard or a point off the Earth. "Keep mine": a teaching within 1 km of a placed pin counts the fix and the bird but leaves the point and the radius; farther off, it's pinned afresh. Check live: drag the gym onto the building (its pin may sit on the car park) and shrink it; the list says "placed by April". No test can drive the drag itself, so April's first drag was its first live try, and it failed: "I can't move the gym pin, and the dentist disappeared" (the World held both, untouched). **Viewer 0.22.1:** the handles and names are drawn over the map (`MapProxy.convert(_:to: .local)`, following `onMapCameraChange(frequency: .continuous)`), not as MapKit annotations. MapKit hides crowded annotations and handles drags on the views it hosts itself. A drag moves the handle's own point by its translation and reads it back with `convert(_:from: .local)`, the conversion a tap uses. Live again: "the dentist is still gone, and when I scroll the map the pin stays fixed". The pins also sat short of their circles by the sidebar and toolbar insets. **Viewer 0.22.2:** (1) the dentist was never in the Viewer: the World holds more than 500 current facts, a snapshot carries 500, and after the World's restart `place:dentist place.geo` (and `location.gps`) fell outside them, a bug since 0.20.0. The store now holds `place.geo` and `location.gps` whole, read by kind after each snapshot or Refresh. (2) Handles drawn by the Viewer never agreed with the map: placed by arithmetic on `onMapCameraChange`'s visible rect, they followed a pan but at about 1.5 times the map's scale (April: "the pins move in a different scale than the base map"). So **0.22.2 draws no handles.** MapKit draws the circles and the names. You drag inside a circle to move it and drag its rim to resize it. The pointer is read in the map's own points through `MapProxy` (`onContinuousHover`, `DragGesture` on the Map), and `PlaceGrip` decides what it has hold of. The map stops panning over a circle and never turns or tilts. A place's name in the list zooms to it. Check live again. April: "Perfect." Both places are now placed by her. **#248 slice 3, World 0.64.0 / Viewer 0.23.0: the birds know where she is without being told.** `place.geo` facts carry a `geo` point under a `2dsphere` index (`facts_geo`, migration 16 `place_geo`, unset on supersede). `PlaceInferenceRule` hears each `person.located` (not at home, not vaguer than 100 m), and `FactRepository.placesNear` runs `$geoNear` then radius+accuracy reach. The nearest place becomes `presence.place`, inferred (95% at the pin to 70% at the edge), from `world:places`, with no end; if she's already there, "since" stays. A fix outside ends a current place that has a pin, told or inferred; a pinless told place keeps its two hours. Coming home or leaving now ends inferred `presence.*` too (`FactRetraction.bases`). Viewer: "at the Gym · 85% · since 3:40 PM" in the corner, her place's circle in purple, `presence.place` held whole. Replayed against today's fixes: dentist 8:51–9:44, gym from 3:40 (83 m from her placed gym, just inside 75 m + 10 m; widen it). Watch: driving past a place (a dwell waits until it happens). Check live: at a taught place, ask a bird where you are. Deployed 2026-10-22 evening (migration 16). **#259 World 0.64.1: a restart no longer lays old announcements over evidence.** A processing marker lives 7 days and the event 90, so every restart since about 09-20 re-reduced the 09-13 `presence.assumed` event. That replaced April's observed `presence.state` with the assumption and inverted the old fact's interval (`invalidDateInterval` in Why?). The house's snapshot of a person after its own restart would do the same. Now a duplicate received longer ago than a marker lives counts as processed (`WorldEventProcessor.wasProcessed`). Left: after 90 days the announcement is a new event, and the assumption is cast afresh over evidence (#260). **#261 World 0.64.2 / agent 2.103.1 / Viewer 0.23.1: a whisper stays between April and one bird.** On the evening of 10-22 April whispered with Beaky 39 times ("@beaky …"). Mango and Kenny remembered it too: three and two private episodes, and each one's shared goodnight repeated a detail from it. Nothing marked a whisper, and every bird read the whole house conversation: the night's day record, the addressed bird's 100-item window, and `query_conversation`/`query_day`. The percept events, a bird's whole window and page, reached any mind through `query_timeline`, `query_entity` and `explain_fact`, so the #243 share gate was open there too. Now `ConversationItem.alone_with` marks April's `@name` at ingest, and the bird's answer inherits it (`CharacterDeliveryRepository.whisperedTo`). `isHeard(by:)` is the one rule. Each bird is handed only what it heard: `GET /v1/days/{day}?mind=` for the memory job and the librarian, and the minds' tools filtered. A mind never gets a percept event (`WorldKnowledgeLimits.perceptEventTypes`). Migration 17 `whispers` marks the 64 past whispers, their answers, and the copies in ingresses and deliveries. The Viewer shows "whispered with Beaky". Plan: `docs/whispers-plan.md`. Deploy World 0.64.2 and agent 2.103.1 together, then check live: whisper to Beaky, then ask Mango what you said. April's call: redo 10-22 for every bird (`POST /v1/days/2026-10-22/remember`). Open: facts kept in a whisper sit on every bird's page; `query_entity` events are the week's oldest 50. **#262 agent 2.104.0: the night lands by morning, and never costs the next one.** The chorus is on gpt-6.1-sol since 10-18 for its price (April: "Sol is much cheaper"). Its batches grew to 11–14 h (Beaky's, on Astra, take 2 min), so Caroll spoke all 29 of his 10-23 lines before his memories of the 22nd landed at 5:20 PM. Now the episodes are asked directly (about $2 a month more for the chorus; they land at 3:31 AM), and only the beliefs ride the batch. Each stage is written down before it is asked. Nights wait in line (`MemoryNights`, `memory-nights.json`), never skipped. While one waits, the night in hand gives up its batch and asks now. Plan: `docs/nightly-batch-plan.md`. Deploy with agent 2.104.0, then check that tomorrow's memories land by 3:35 AM. Deployed and checked live 2026-10-23 evening: migration 17 marked 128 items, Mango's prompt held no whisper, and he answered "I don't know; Beaky's conversation isn't in what I can hear." The 22nd was remembered again at 6:27 PM. **#263 World 0.64.3 / agent 2.104.1 / Viewer 0.23.2: what a bird learns in a whisper is that bird's alone.** After that redo, two whispered topics came back in Mango's and Kenny's memories, as shared ones: Beaky had kept facts during the whisper, and every bird was handed them ("The house recorded that …"). April: "let's go with the world deciding. It's more like real life." `WhisperDesk` marks a mind's `facts.given` caused by a whispered percept (`alone_with`, on `Fact.aloneWith`). Every path to a mind reads what it heard: the page through `FactRepository.heard(by:)`, the story, the day's `learned` lines, and the tools. The librarian reads the room's alone (`room=true`). A merge's move keeps the mark. Migration 18 `whispered_facts` marks the past. Plan: `docs/whispered-facts-plan.md`. Deploy World 0.64.3 and agent 2.104.1, then remember the 22nd once more and check that Mango's and Kenny's two memories are gone. Deployed 2026-10-23 evening and checked live: migration 18 marked eight of Beaky's facts (the 22nd's five and three earlier), and Mango's lookups, day and page hold none. The 22nd was remembered again at 7:03 PM, and no whispered topic is in Mango's, Kenny's or Caroll's memories. Beaky shared one of her own (the speaker clicks) by her #243 choice; April may want the World to decide that too. **#264 agent 2.105.0: the episodes ride the batch again, for an hour.** That evening the chorus's Sol batches came back in about 3 minutes, against 11–14 h at 3:30 AM. So both stages are batched, but the episodes wait at most `llmMemoryEpisodesWaitMinutes` (60) from the night's start before asking directly: half price when quick, landed by 4:30 AM at worst. Check tomorrow: when did each bird's episodes land, and through the batch or asked directly? **#265 World 0.64.4: recent events are the newest.** `WorldEventRepository.events(about:since:limit:)` took the first `limit` events after the cutoff, so an entity's page (the Viewer's, a mind's `query_entity`) held the week's oldest fifty. The percept's story read the first 96 of its fifteen minutes (71 on 10-24 02:18Z), so a busier quarter hour would have lost the newest happenings. Now it takes the newest, oldest first, by a new index `subject_ids_occurred_at`. Deploy World 0.64.4 (the index builds at startup), then check `query_entity person:april` shows today's events. Deployed 2026-10-23 evening; April's page now shows the newest events. **#266 World 0.64.5: a sighting is judged by when it was seen.** The end-to-end test (`CreatureWorldBlackBoxTests`) had lost a race on nearly every run. The scene opener checked the cameras' quiet when it reached a sighting, and the shared test database had slowed it to about 1.5 s a scene. So a sighting seen in the quiet but read after the quiet ended opened a scene, and its cooldown swallowed the next sighting. Now `Household.camerasQuiet` asks `FactRepository.fact(of:_:at:)` at the sighting's moment. The test passes again, 3/3 alone. Next: #260 (startup defaults fill a blank, before ~12-12). **#247 World 0.64.6: the tests stop flaking.** Each test run has a database of its own (`TestDatabase.uri`, `creature_world_test_<seconds>_<random>`), which the World accepts beside `creature_world` (`isWorldDatabase`). A test that runs a live World gets one of its own within the run (`TestDatabase.isolated`). The restart test's delivery sweep had been settling `HousePresenceTests`' orders. CI's Tests workflow had failed 34 of 40 runs since 10-17, on `DroppedConnectionRetryTests`, for two reasons. The runner's drops took longer than the 50 ms that counts as dropped before read, so the tests now pass `fastDrop`, and a new test holds the bound. And a reset reported as Network.framework's own `NWError` was not counted as a drop, a real fix. Local: 10/10 full runs clean, 1,410 results each; the World suite 8 s, was 26–55 s. The old local `creature_world` (68 MB of test rows) is April's to drop. Plan: `docs/test-database-plan.md`. **#260 World 0.64.7: the startup announcements fill a blank, never cover evidence.** Once an announcement's first event expires (90 days; ~12-12 for the 09-13 one), a restart's is new. `StartupAnnouncer` now casts an assumption only for a person whose presence is unknown or assumed, and a configured fact only where the configuration alone has spoken. A test restarts 100 days on with the first announcements gone from the log: the house's "away" and a bird's word stay. Next: #267 (creature-mqtt's "-unknown-"). **#267 creature-mqtt 2.105.1: a bird's spoken line has its name.** Mango's activity showed "-unknown-". The bridge asked the stored-animation path for the birds' ad-hoc lines (1,196 404s in two weeks), and cached the failure as the name. Now the activity's reason picks the path (ad hoc and streaming: `GET /api/v1/animation/ad-hoc/{id}`), a failure is retried after five minutes, and a name fetched late is published while the creature still plays it. Deploy creature-mqtt 2.105.1, then check that Mango's `activity/animation_name` reads "Mango - … - …" while he speaks. **#268 agent 2.105.2: a 503 is not the end of the night.** On 10-26 Mango's beliefs batch was looked at once a minute for 11 hours (the chorus's Sol batches took about 12 hours on 10-26 and 10-27), and one 503 from OpenAI's front door ended his night: the fallback asked now only for an `OpenAIBatchError`. Nothing that called OpenAI ever sent a request again. Now every OpenAI request goes through `OpenAIRetry`, the policy OpenAI's own SDKs use (408, 409, 429, 5xx and failed connections; exponential backoff with jitter; `retry-after-ms` / `retry-after` honoured). A bird's reply gets two more tries and never after a timeout, a streamed one only before its first word. The night's work gets eight more tries over about three minutes. A look at a batch that fails on the way is a look missed, and a batch that fails any other way is asked now, so a night is never lost to the batch. Deploy creature-agent 2.105.2 to all four birds; on a slow night, look for "Could not look at the batch; looking again" followed by "Remembered the day". **#269 house 0.6.0 / World 0.65.0: the birds can find out how the Seahawks did.** On 10-29 all four reasoned through a question that turned on whether the Seahawks had lost that week, and none of them could say. April chose Home Assistant's Team Tracker (HACS, `sensor.seattle_seahawks`) over giving the World a path to the internet. A `game` mapping in creature-house tells the World each game once: `game.scheduled` (published 12 hours ahead), `game.started`, and `game.final` with both scores, won/lost/tied, and `ended_at` when the house saw the whistle. Each is keyed by its game, so a restart's snapshot never replaces a live final. `GameReducer` keeps `game.next` / `game.playing` / `game.last` on `team:seahawks`, with times in words in the World's zone. They are on no bird's page (April: "I don't want to put the sports info in the message envelope"), so a bird finds them with `search_world` / `query_entity`. While a game is on, each score is `game.scored` and points taken back on review are `game.score_corrected` ("I look forward to Mango's commentary on when they have to correct the score"). The packaged `world.json` asks the lead about each (`consider_on`, three minutes apart, in the lead's room); April may take those lines out if it bugs her. Plan: `docs/sports-scores-plan.md`. Deploy World 0.65.0 and creature-house 0.6.0; the packaged `house.json` has the mapping. Check: at startup the house logs "The house says" with a `game.*` event for whatever the sensor shows (the Chiefs final, or the Bears game if Team Tracker already has it), `team:seahawks` has that fact in the Viewer, and after the Bears game on Monday 11-02 `game.last` has an `ended`. **#270 agent 2.106.0 / World 0.66.0 / Viewer 0.24.0: the birds perform emotion.** Creature Server 3.51.7 (#249, #253) voices ad-hoc speech and scene lines on `eleven_v4_turbo`, which performs a cue in square brackets (`[sighs]` is a real sigh). It used to strip every tag before rendering; #253 fixed that. The room, scene and house-remark contracts now offer a cue: a few named sounds or a feeling in the bird's own words, one a line, most lines none. The Communicator contract does not, and its replies lose every bracket. `WorldCore.VoiceCues` is the one definition (no colon, so `[learned:`/`[house:`/`[quiet:` are never cues, and never `[silence]`); `CueAllowance` keeps the first cue in a line, carries a cue-only sentence into the next (the server refuses one alone) and drops one at the end. The record keeps the words, so no bird reads a cue back and copies it; the line as performed rides beside it as `performed` on the intent, the conversation item and the scene turn, and the Viewer shows the cue in grey italics. Scene pacing counts a cue as `scenes.cue_seconds` (0.75), not as its letters. Side fix: the room path now strips `*giggles*`/`(chuckles)`, as scenes always did. Personas untouched (they still say "no giggles"; the contract calls the cue the one exception); soften them only if the birds never cue. Plan: `docs/voice-cues-plan.md`. Deploy creature-server 3.51.7 first, then World 0.66.0 and creature-agent 2.106.0 to all four birds. Check: ask Beaky something with feeling in the room; the Viewer shows the cue, the server span has `sentence.tags_performed`, `mouth_slot` in `/api/v1/animation/ad-hoc/{id}` rests through it, and the Communicator shows only the words. **Live 11-02 5:03 PM (server 3.51.7, World 0.66.0, agent 2.106.0):** every bird cued in the first scene (`[excited]`, `[happy]`, `[curious]`), the record kept the words and `performed` the cue. Caroll then tried `[curious and sleepy]`, two feelings joined with "and", and April heard it not come through: agent 2.106.1's contract says a cue is one feeling, and that it goes where the feeling arrives (start, between sentences, or partway through one), since every bird opened its line with one (April: "They can mix in cues even in the middle of a line"). She then told them "It should be [curious] [sleepy]" and "they should be able to be curious and sleepy if they want": agent 2.106.2 drops the one-cue-a-line limit (`WaitingCues` only holds a cue-only sentence for the next one's words). Side flaw, left alone: a bird talking *about* a cue ("I'll use [curious] next time") loses the word from the record. Watch next: whether "most lines need none" holds once the novelty wears off (the first scene cued every line, but April had just invited it), and `mouth_slot` through a cue. **#271 World 0.66.1 / house 0.6.1: score scenes never opened.** At the Bears game the touchdown (01:31:23.688Z) arrived 1 ms before April's own scene opened, so the opener rightly held it back, but `SceneOpeningPolicy.occasion` had already spent the 180 s cooldown. The extra point came 230 ms after her scene closed and found it spent. Now `occasion` only looks and the opener calls `opened` once the scene is open. Also every score carried kickoff's `occurred_at`: Home Assistant moves `last_changed` only on a state change, and a score now happens at `last_updated`. Still open: a score held back by a conversation is not asked about when the conversation ends. **#272 house 0.7.0 / World 0.67.0 / agent 2.107.0: possession, and a quiet hour for the game.** April: "Are we getting possession changes, too?" then "Let's do both 1 and 2. I'll change it if it's too much." The house reports `game.possession` when the ball changes hands (Team Tracker's `possession` id matched to `team_id`/`opponent_id`, with `down_distance`; ESPN saying nothing between plays is not a change; a score and a change of hands in one update is the score). `game.playing` keeps who has the ball, and the packaged `world.json` asks the lead about each change of hands (`consider_on` game.possession, 60 s). Then: "Let's give me a kill switch like we do for the cameras. 'Beaky, ignore the game for the next hour'": a bird keeps `house.games_quiet` (the same shape as `house.cameras_quiet`); `Household.quiet(over:)` / `isQuiet` replace `camerasQuiet`, so one opener check covers both. Deploy World 0.67.0 (take the packaged world.json), creature-house 0.7.0, creature-agent 2.107.0 on all four birds. If it's too chatty: raise or remove the `game.possession` line in world.json. **House 0.7.1 / World 0.67.1 (#272, live the same night):** the Seahawks' field goal reached the birds 150 ms after Home Assistant saw it, before April's TV showed it ("the birds knew about the score before I did"). But 20 s later they heard "Seattle Seahawks now has the ball" for their own kickoff: ESPN names nobody on a scoring play, and the announcer remembered that blank. `HouseTranslator.remembered` now carries the last known `possession` through it, and the trigger says "The ball just went to …". **#274 World 0.68.0: house scenes shuffle who speaks.** Kenny never spoke during the game: house scenes stop at three turns, and the cast was the lead then login order, and Kenny's mind had logged in last after the 2.107.0 deploy. April: "let's shake it up. Maybe offer scenes to three random birds?" `SceneOpeningPolicy.cast` shuffles everyone present for each house scene. The three-turn cap makes it three random birds, the whole room stays in the cast so the minds know who is there, and the first offered takes the lead's part. Scenes April opens keep her addressing. **#273 (app 2.56.2):** the iOS test host no longer mounts `RootView`; it was eating the notice `AppStateTests` posted. **#275 agent 2.108.0: why a call missed the cache, in Honeycomb.** April: "Let's light up those diagnostics in Honeycomb so we can make better decisions." Each live call sends `prompt_cache_options.comparison_response_id` (the mind's previous call of the same kind, from `CacheComparisons`; a tool round the round before; never the night), and the provider's `prompt_cache_diagnostics` lands on the `chat` span as `openai.response.prompt_cache_diagnostics.{type,reason,cache_missed_tokens,comparison_reusable_tokens}`, with `openai.request.prompt_cache_options.comparison_response_id` (April: "Use whatever attributes match the OTel GenAI spec" - the spec has only the token counts, so these follow its `openai.response.service_tier` way). `probe-cache --compare` prints it. Deploy creature-agent 2.108.0 to all four birds; after a day, build the board in the plan. **#276 World 0.69.0: the house tells the birds when the game ends.** After the Bears game (lost 17-34, `game.last` ended 8:24 PM, recorded but announced to nobody) April: "No notice that the game ended?" A `game.final` now has its own stage note (who won, by how much) and a `consider_on` line in the packaged world.json (600 s). Quiet hours and the game's quiet hold. Deploy World 0.69.0 and take the packaged world.json. **#278 + #279 World 0.69.1: the lead goes first, and old news opens no scene.** April: "they're talking about nonesense more... it needs to be Lead + random selection of chorus" and "The world should supress non-changes." `SceneOpeningPolicy.cast` puts the lead first and shuffles the chorus. Wednesday 11-04 9:07 AM a house restart restated a door locked 15.5 hours before, and Mango led "A fresh front-door lock change" through April's meeting. A house snapshot is right for the facts and wrong for a scene: `SceneOpeningPolicy.isNews` holds back anything that reached the World more than `scenes.news_seconds` (45) after it happened (live events take 0.52 s at worst), without spending a cooldown. Deploy World 0.69.1; no config change. Check: restart creature-house; the log says "Old news; no scene" and nobody speaks. **#277 house 0.7.2: a house without scenes keeps running.** `run()` ends when its first loop does, and `followWorld` returned at once with `scenes.offer: false`, so such a house would exit straight away and restart forever (production offers scenes, so it never bit). The loop is now only started when there is a world to follow. Its shutdown test never really shut anything down: it ran with scenes off and a clock that started before connecting. Rewritten, with scenes on and off against a fake World that is home, the clock starting at the stop: 0.02 s, no sleep. The CI failure was not the house at all: that run's whole test process stalled 4.5 s on first connections. Filed separately (#280): a stop takes 20 s if the World is already down, because AsyncHTTPClient retries a refused connect until its 10 s timeout. Deploy creature-house 0.7.2; production behaviour is unchanged. **Flock Communicator history (#282, 2026-11-06; World 0.70.0, gateway 0.2.0, Flock Communicator 0.6.0): a launch used to download the whole conversation, 10,487 items and 7.9 s, and each live update decoded all of it. The World now pages backward (`order=newest`, `before_item_id`). The app shows its cache at once, keeps its sync position in `ConversationSyncStateModel`, reads a window of 200 rows, and fetches older pages as you scroll, all the way to the first message. The position is stored rather than read from the newest cached row, because that row can be a sent turn past a gap. See `docs/communicator-history-plan.md`. Deploy World and gateway before the app.** **Game plays (#287, 2026-11-08, during Seahawks–Cardinals; house 0.8.0, World 0.71.0): April wanted the birds to chat more during the game. Under way, the house now also reports `game.first_down` (the down back to a first for the same side), `game.penalty` (an enforced foul, from ESPN's "PENALTY on …" write-up; declined and offsetting flags are not news) and `game.reviewed` (a challenge's or the booth's ruling; ESPN writes it up only once decided, so never the flag itself). One play is one event, the biggest: score, possession, review, flag, first down. The packaged `world.json` asks the lead about each (reviews and flags 60 s apart, every first down with no cooldown, to see whether it annoys her). See `docs/sports-scores-plan.md`. Deploy house and World, and add the three `consider_on` lines to the live `world.json` if it was edited by hand. **Broadcast delay (#288, same afternoon; World 0.72.0, agent/CLI/MQTT 2.109.0): the birds reacted ~15 s before YouTube TV showed the play. A bird keeps `house.games_delay` (seconds, expires today, max 120); while it holds, the World holds each `game.*` event on a world timer at its door and takes the house's own envelope in when it fires, ESPN's `occurred_at` intact plus `held_seconds`, so facts and scenes both wait for the TV. Deploy World 0.72.0 and restart the minds on agent 2.109.0 (the learning line is new).** **Every play (#287, same game; house 0.9.0, World 0.73.0): every game event opened a scene and they talked through each, but April wished they said more. Any other snap that moves the down is now `game.play`, asked about with no cooldown; open scenes pace it. Next lever if still thin: longer game scenes than three turns.** **Field goal fix and the game so far (house 0.9.1, World 0.74.0): ESPN moved the score before writing up the kick, so the note repeated the previous run and Beaky passed; a stale write-up is now dropped, scores carry `points`, and the down reads "next: …". A game's stage note also reads the game's record (`GameStory`): the down the play started from, the two plays before it, and the drive so far.** **Scoreboard (house 0.10.0, World 0.75.0): `game.playing` keeps the down, yards to go, the ball, yards to the end zone, the line to gain and timeouts (`Scoreboard`), and the stage note says them.** **One play told twice (house 0.10.1, World 0.75.1): write-ups compared ignoring spacing; the same play with another down is a silent correction; GameStory collapses repeats.**
3. **Storage in view:** `GET /v1/storage` (collection counts and bytes from `collStats`) and a
   line in the Viewer's health panel, so retention windows get tuned from evidence. April is
   weighing dedicated MongoDB hardware; the estimate is low-single-digit GB steady state, and
   the real argument would be isolation from creature-server, not size — measure first.
4. Outer cameras / vehicles → `consider_on` (April's call); "both places"; at-mention during
   quiet hours.

**Live on prod, verified (2026-09-13 17:00–17:45):** three solo replies performed; a full
three-bird scene; the first walk on the production world — door → four cameras → four short
scenes, "I wonder if April slipped home while we were debating her mystery robot parts" … "quite
the little house tour"; The Flock on the phone through the ingress. Since then: `door.locked`,
back/east driveway and orchard people+vehicles as occasions (never animals), Mango persona 5 (he
knows his world is in MongoDB), packaged `world.json` is the production config (World `0.19.1`).
Next: merge the stack (#176 → #177 → main), then step 3.

**Cutover done (2026-09-13 16:50):** the stack runs on the prod server (world through
`https://server.prod.chirpchirp.dev/world/v1`, creature_server `http://localhost:8000`, Mongo =
creature-server's cluster), MQTT agent retired, fuzzball stopped. First words went unspoken —
Beaky's controller was down after a power blip (`409 … not registered with a universe`) — which
became World `0.19.0` / agent `2.67.0` / Viewer `0.3.0`: failures carry the reason to the Viewer.

**Cutover plan — Sunday 2026-09-13 after church (April: "we can retire the old creature-agent";
"fuzzball is the dev system. I'll port everything to the prod server").** Before: World `0.17.0`
with `scenes.quiet_hours` (23:00–07:00, no exceptions; events still recorded) — built Saturday night;
World `0.18.0` with retention (TTLs on the raw material; memories kept) — Sunday. On the prod server:
(1) MongoDB: creature-server's own cluster on that box (April: "we're just another collection in
that same cluster") — the World's database must be named `creature_world` (a sibling database, its
own collections, created by the migrator on first start), and the URI's `replicaSet=` must be the
prod cluster's real replica-set name (`rs.status().set`), not the dev compose's `creature-world`; (2) install `creature-world`, `creature-house`,
`creature-communicator-gateway`, `creature-agent`; (3) copy config from fuzzball —
`/etc/creature/world.json` (`creature_server` → creature-server on that box, `house_conversation`,
`regions.places`, `open_on`, `voices`, `facts`), `house.json` + `/etc/default/creature-house`
(HA token), `agent/{beaky,mango,kenny}.yaml` with **production `creatureId`s** +
`/etc/default/creature-agent-*` (OpenAI keys), the persona files at `personaPath`,
`/etc/default/creature-world` (`MONGODB_URI`), gateway config; (4) `systemctl enable --now` all of
it; (5) repoint World Viewer and Flock Communicator (and the ingress proxy) at prod; (6) say
something, confirm the real Beaky speaks; (7) `systemctl disable --now creature-agent` (MQTT),
keep unit + config a week; (8) driveway walk; (9) stop the dev stack on fuzzball or keep it on the
dev creature server — never two worlds on one creature server. `mode: mqtt` stays in the code as a
fallback, marked legacy in the agent manual.

**Next:** "both places" (publish spoken words when final, record the performance after —
April asked; today the Communicator sees a spoken reply only after she finishes speaking);
re-measure `creature.server.perform` after the Flash switch; the squirrel rule (prefer
`animal_detected` where a camera has both); then decide when production's agent moves to
world mode.

### 0.3a F2 — the house (`creature-house 0.1.0`, World `0.8.0`, agent `2.62.0`, gateway `0.1.5`)

Branch `house-f2`, stacked on `sweep-and-model-spike` (#172). April gave a Home Assistant
token (`HA_TOKEN` in this laptop's environment; HA at `http://10.3.2.5:8123`, "April's Nest",
2026.9.2, 6,119 entities) and the adapter has been run against the real house from the laptop.

- **`creature-house`** (`Sources/CreatureHouse`, fifth Linux product, `hummingbird-websocket`
  2.7.0 client): `HouseConfiguration` (`/etc/creature/house.json`, token only from
  `HA_TOKEN`), `HouseTranslator` (pure: lock / door / motion / person / measurement /
  detection → `door.*`, `motion.*`, `person.arrived/left`, `environment.measurement_changed`,
  `camera.person_seen/vehicle_seen/animal_seen`; idempotent by HA context id; startup
  snapshot keyed by `last_changed`), `HomeAssistantStream` (WebSocket auth → subscribe →
  events; REST states, scenes, `scene.turn_on`), `WorldDelivery` (POST `/events`, on-disk
  outbox, ordered drain), `HouseService` (both arms: HA → world; world stream
  `house.scene_requested` → `scene.turn_on` → `house.scene_activated`). Debian package with
  `DynamicUser`, `StateDirectory`, `/etc/default/creature-house` 0600.
- **April's entities (from her HA):** doors report through the locks (`lock.front_door`,
  `lock.back_door`; the lock's door binary sensors are dead), `binary_sensor.<room>_motion`,
  `person.april`, `sensor.outside_temperature` (°F), and UniFi Protect camera detections
  `binary_sensor.<camera>_{person,vehicle,animal}_detected` (cameras: front_door, driveway,
  east_driveway, back_driveway, carport `_2`, orchard, workshop, kitchen_camera) — "the best
  source of data is what the cameras see". 26 HA scenes, incl. Normal Evening, Movie Time,
  Bedtime.
- **World `0.8.0`:** `HouseReducer`; `regions.<region>.places` (facts about the doors, rooms,
  outside, and the house reach the minds in that region); `FactBackedPresenceProvider` —
  **an observed `presence.state` outranks the assumption; the router stops assuming**;
  `SceneRequestRule` + `HouseSceneRequests` at ingress ("set the lights to normal evening" is
  a deterministic world rule against the offered scenes; the mind is told the house is doing
  it); `WorldFacts` / `HouseEvents` vocabulary in WorldCore; the SSE parser moved to
  WorldCore. Internal API errors are now logged (they were silent).
- **Two real bugs found by running it:** (1) a fact with a `null` value (every logout) lost
  its `value` key in BSON and could not be decoded — `/facts` and the Viewer snapshot 500ed
  whenever a bird was logged out; fixed in `Fact`'s decoder (missing = null) and the
  repository writes `Null()` explicitly. (2) #144 for real: `dh_installsystemd --no-start`
  adds a *preinst* that stops the unit, so the postinst's "is it active?" never fired; World,
  gateway, and house postinsts now start an *enabled* unit after upgrade.
- **Agent `2.62.0`:** phrasing for the house ("The front door was unlocked just now", "A
  vehicle was seen at the driveway 3 minutes ago", "It is 68 degrees outside", "You can set
  the lights to: …", "April just asked for the lights to be set to Normal Evening, and the
  house is doing it right now"), singular ages; `llmServiceTier: fast` → OpenAI
  `service_tier`.
- **Verified live (laptop, 13:30):** snapshot of 15 entities → facts (both doors locked,
  motion clear, April `home` **observed** — the assumed one superseded — 69.2° outside), 26
  scenes offered, live stream following. **Not yet fired at the real lights**: a scene ask
  will change April's actual lighting; test it when she picks a scene.
- **Tests:** 870 in Common (translator, config, HA stub WebSocket + REST, outbox, reducer,
  rule + ingress hook, Mongo presence + request, null facts). Four Linux products build.
- **Deploy:** install `creature-house_0.1.0` on fuzzball, put the token in
  `/etc/default/creature-house`, review `/etc/creature/house.json` (the packaged one is
  April's mapping), `systemctl enable --now creature-house`; World `0.8.0` first (the
  packaged `world.json` now lists `region:home`'s places); agents `2.62.0`.

### 0.3b The quality sweep and the model spike — 2026-09-12 afternoon (World `0.7.3`, agent `2.61.0`, PR #172)

Merged today before this: #167 (F1), #169 (P1), #171 (no hailing April; Polly rule). Live on
fuzzball: World `0.7.2`, agent `2.60.1`, personas `beaky/4` `mango/3` `kenny/4`, all three
minds announcing pronouns.

- **Sweep:** a mid-line self-label ("… Mango: Better on Linux.") keeps only the bird's words;
  #170 fixed (the per-connection stream `HTTPClient` is shut down on the same task);
  `facts` in `world.json` → `facts.given` events → `reported` facts (`GivenFactReducer`),
  shipped with `person:polly` = "April's sister"; facts about a person **named in the words**
  ride with the percept (`WorldMentions`, `WorldKnowledgeProviding.currentFacts(about:mentionedIn:limit:)`,
  `FactRepository.subjects(withPredicate:)`, migration 8 `predicate_subjects` index — "we're
  gonna make MongoDB work for it"); the prompt says "That is all you know about Polly; do not
  make up more."
- **Model spike:** `llmBackend: openai` works in world mode. `OpenAIClient` takes the whole
  transcript (Responses API: system → `instructions`, rest → `input`), streams
  `response.output_text.delta` through the shared `SentenceAssembler` (extracted from
  `LocalLLMClient`), `llmReasoningEffort` low/medium/high (temperature omitted when set),
  `OPENAI_API_KEY` from the instance's default file. April: GPT-6 on low effort for Beaky,
  Mango and Kenny stay on Nemo; compare by `llm.model` in Honeycomb.
- **Open design question — the scene turn budget:** every scene runs to `maximum_turns`
  because a small model never passes. Options in the manual's Scenes section are not yet
  written; April wants the model comparison first.

### 0.3c What branch `personas-p1` added — who each bird is (P1, #168, merged)

Stacked on `facts-f1`. Agent `2.60.0`, World `0.7.2`.

- **`Persona`** (`CreatureAgent/World/Persona.swift`): `docs/personas/<bird>.yaml` — name,
  version, pronouns, about, voice, cares_about, avoids, relationships (by entity ID),
  running_jokes, never — decoded with Yams, refused without a name or an `about`.
  `rendered(present:)` is deterministic and sectioned; **relationships are rendered only for
  the ones present** (the speaker, characters with a current `presence.region` fact, or the
  scene's participants). `CharacterPersona` is `.structured(Persona)` or `.text(llmSystemPrompt)`.
- **Config:** `personaPath` in `agent.yaml`; loaded once at startup (`WorldModeError.personaUnreadable`
  on a bad file); `agent.persona_version` = `name/version` on `agent.consider` and
  `agent.scene.consider` spans; logged at startup. Restart the mind after an edit.
- **Stage directions stripped mechanically** (`CharacterMind.withoutStageDirections`):
  `*giggles*`, `(chuckles)`, `[flaps wings]` are removed from every reply; a reply that was
  only a direction is a pass. Tonight: Kenny `*giggles* "I love you all too`, Beaky "With a
  chirpy tone, I say, …" — the persona `never` rules address the narration, the stripper the
  markers.
- **Pronouns travel (World `0.7.2`):** `CharacterMindInstance.pronouns` at login →
  `identity.pronouns` fact (outlasts the login) → "Mango (he/him) is here" and
  "- Kenny (he/him): …" in every other mind's prompt. April: "include the pronouns of the
  other birds… so that Beaky addresses them correctly" — each bird's pronouns live only in
  its own file; the world carries them.
- **`WorldFacts`** (WorldCore) now holds the predicate names shared by World and agent
  (`presence.region`, `presence.state`, `presence.physically_audible`, `identity.pronouns`,
  `scene.last`).
- **Personas written:** Beaky (from the deployed prompt + the doc draft), Mango (draft), Kenny
  (first sketch) — April's to correct. Installed by the package to
  `/etc/creature/agent/personas/` as conffiles; the sample `agent.yaml` shows `personaPath`.
- **Tests:** decode/refuse, golden render, present-only company in both transcripts,
  stage-direction stripping (834 in Common).
- **Live:** Beaky's mind runs on April's laptop (`cottontail.local`) from this branch since
  23:51, config `~/creature-beaky/beaky.yaml` (world on fuzzball, Mistral on `10.69.66.4`,
  production Creature Server), log `~/creature-beaky/beaky.log`; `personaPath` points at the
  repo's `docs/personas/beaky.yaml`. fuzzball's `creature-agent@beaky` is stopped. Mango and
  Kenny stay on fuzzball at `2.58.2`. "Beaky what time is it" → "It's almost midnight." (23:52).

### 0.3d What branch `facts-f1` added — the world's first facts (F1, #167, merged)

- **Reducers (World `0.7.0`, `PresenceReducers.swift`):** `CharacterPresenceReducer`
  (`character.logged_in`/`logged_out` → `character:<x>` `presence.region`, `null` on logout),
  `AssumedPersonPresenceReducer` (the configured assumption is announced at startup as an
  idempotent `presence.assumed` event from `world:presence-assumptions` and becomes
  `person:april` `presence.state` / `presence.physically_audible` with `assumed` epistemic),
  `SceneMemoryReducer` (`scene.performed` → `region:home` `scene.last`, valid one hour; the
  event payload now carries `trigger` and `lines`). `World` calls `factStore.supersede(by:)`
  before `save`, so a newer fact about the same subject+predicate closes the older
  (`valid_to`, `superseded_by`). `CharacterSessionService.sweepExpired()` runs every 15 s and
  announces logouts for minds that stopped heartbeating.
- **Facts into percepts:** `WorldKnowledgeProviding` (WorldCore) → `PresentWorldKnowledge`
  (World: subjects + their region + everyone present) → `PersonUtterancePercept.world_facts`
  at ingress and `SceneTurnOffer.world_facts` at each floor offer, newest first, at most 40
  (`WorldKnowledgeLimits`). Both are in the event payload, so the Viewer's Mundane view shows
  exactly what a bird was told.
- **Agent `2.59.0`:** `FactPhrasing` turns predicates into sentences; `CharacterMind` adds a
  "What you know right now, from the world itself (trust this over guesses)" block to both the
  conversation and the scene transcript, always beginning with the local time in words
  (`timeZone` in `agent.yaml` — set `America/Los_Angeles` on fuzzball, whose clock is UTC;
  Beaky answered "high noon" at 11:45 PM tonight); `prompt_version` `world-conversation-v2`.
- **Addressing refined:** `Addressee.alone` replaces `named` (`@name` → alone, no scene; a
  plain name → that bird first, scene may open; span attribute
  `conversation.addressee.alone`).
- **Viewer:** Timeline rows show **knows N** for percepts that carried facts; the store
  supersedes facts on deltas the way the world does (a delta carries only the new fact).
- **Tests (826 in Common, all green with local Mongo 7):** reducers, supersession and bounded
  multi-subject queries in Mongo, ingress assembly + wire key, phrasing + knowledge block,
  black-box two logins → `/facts` → facts in the utterance percept; Viewer store supersession.
  Linux builds of `creature-agent` and `creature-world` verified in the Swift 6.3.3 container.
- **Verify live after deploy:** log in three minds, Scry the next utterance percept — its
  `world_facts` should list Mango and Kenny in `region:home` and April `home (assumed)`; ask
  "who is here with you?" and Beaky should name them from the facts, not guess.

### 0.3e What PR #161 added — the flock, C2: scenes (merged)

- **WorldCore:** `Scene`, `SceneTrigger`, `SceneTurn`, `SceneFloor`, `SceneTurnOffer` (event
  `scene.turn_offered`), `SceneTurnSubmission`, `SceneLimits`, and `SceneService` — opens
  (addressee first, then the others), offers the floor with a world-timer deadline
  (`scene.floor_expired` → pass), accepts a turn or a pass (idempotent by `response_id`;
  `not_your_turn` when the floor moved), closes on the cutoffs (everyone passed / max turns /
  max spoken seconds), interrupts an open scene when a new one opens in the region, and hands
  closed scenes to a `ScenePerforming`. `PersonUtterancePercept.scene_id`; `ScenePlanning` at
  the ingress decides scene-or-solo *before* the percept is stored. Dates the world stamps go
  through `WorldJSON.wireDate` (millisecond) so identity checks survive MongoDB.
- **World `0.6.0`:** `PresentCharactersScenePlanner` (a scene when >1 character is logged into
  the addressee's region), `MongoSceneRepository` (`scenes`, migration v7), the floor-deadline
  watcher on the world stream, spoken turns saved as conversation items and published to the
  Communicator, `StreamingScenePerformer` (server-you shipped `dialog-stream` in creature-server
  3.46.0 / PR #187 while April shopped: a session per scene on the stage the region maps to via
  `regions.<region>.stage_id`; each turn plays ~2 s after it is composed; `finish` stitches)
  falling back to `CreatureServerScenePerformer` (complete ad-hoc dialog render, job ID recorded
  as `queued`), or `NotConnectedScenePerformer`; `scene_performance` config; routes
  `POST /scenes/{id}/turns`,
  `GET /scenes`, `GET /scenes/{id}`; `scenes` cutoffs in `world.json`. Black-box test: two
  logins → utterance → scene → turns (an impostor without Mango's session is refused) → closed →
  performance recorded.
- **Agent `2.58.0`:** subscriber delivers `scene.turn_offered` for its character;
  `CharacterMind.consider(offer)` builds a script-style transcript (persona + scene contract +
  "April: … / Mango: … / Beaky:") and returns a turn or a pass; utterances with `scene_id` are
  `in_scene` silences; `WorldMindService` posts the turn with the session.
- **Viewer:** Scenes panel (trigger, participants, floor + deadline, turns/passes, close reason,
  performance), refreshed on `scene.*` events.
- **Not yet:** scenes triggered by world events (the box) — only person utterances open scenes
  until VW-013 brings house events; job completion tracking (the render is recorded `queued`);
  the house conversation and addressing rule (C3). The Communicator does show each author's
  own name and colour per bubble since `0.2.0` (this branch).

### 0.3f What PR #159 added — the flock, C1: many minds on one host (merged)

- **Character login in the World (`0.5.0`).** `POST /world/v1/characters/{id}/login` with a
  region and the mind's instance (host, pid, creature, version); 30 s sessions kept alive by
  `…/heartbeat`; `…/logout`; `GET /world/v1/characters`. One mind per character, one region per
  character (Second Life style; `region:home` today, the characters' new building later).
  A second process is told `logged_in_elsewhere` (409). `character.logged_in` /
  `character.logged_out` world events. `/stage` and `/performances` carry `session_id` and are
  refused for a mind that does not hold the character — collisions are impossible by
  construction. `CharacterSessionService` (WorldCore), `character_sessions` collection
  (migration v6).
- **Agent `2.57.0`.** `WorldCharacterSession` logs in before the mind follows the world,
  heartbeats every 10 s, spectates (follows nothing, says nothing, retries every 15 s) when the
  character is held elsewhere, logs out on shutdown. `regionEntityId` config. Template unit
  `creature-agent@<instance>` (`/etc/creature/agent/<instance>.yaml`,
  `/etc/default/creature-agent-<instance>`, `STATE_DIRECTORY` per instance); agent config
  moves to `/etc/creature/agent.yaml` beside the World's (conffile carried across).
- **Viewer:** Characters panel (active/expired/logged-out, region, host, pid, version,
  heartbeat), refreshed from `character.*` events.
- **Personas** as versioned files under `docs/personas/` (Beaky, Mango draft).

### 0.3g What PR #155 added — Beaky's voice in the room (VW-016), merged

- **The world decides, the mind performs.** `POST …/stage` gives the mind a durable, idempotent
  `CharacterDeliveryDecision` per `response_id` *before* it generates (MongoDB TTL-expires
  unused ones after five minutes; migration v5). If the route is `physical_speech`, the mind
  streams sentences to Creature Server's ad-hoc session (`CreatureServerSpeechStage`, the MQTT
  agent's path; session opened lazily on the first speakable sentence, so `[silence]` never
  makes a sound) while Mistral generates, then records the turn with `POST …/performances`
  (intent + attempt + outcome in one step, item published to Communicator subscribers). If the
  route is the Communicator, today's `/responses` path runs unchanged. `/responses` honours a
  prior stage decision instead of re-reading presence.
- **Assumed presence.** `presence.assumed` in `creature-world.json` (`AssumedPresenceProvider`)
  puts April home and audible; `PersonPresence.basis` (`assumed` / `inferred` / …) is recorded
  on every decision and shown in the Viewer's delivery chip. Presence is read before the clock
  so a reading taken "now" is never in the decision's future.
- **Mind:** `CharacterMind.Stage` (stager + room + streaming respond) is optional; without it
  the mind behaves as `2.55` (`stage: communicator_only`). The room's transcript contract tells
  Beaky April can hear her. Per-sentence validation lives in the `SpokenSentences` actor (first
  sentence decides silence and loses any speaker label, every sentence is speech-clean, the turn
  stops at the world's length limit); a model timeout keeps what was already spoken. Failures
  are recorded (`failed / physical_speech_start_failed`), never lost.
- **Viewer:** the chip reads e.g. `physical_speech · home_and_audible · home 90% (assumed) ·
  audible · performed`; hover shows the animation ID; failures show their error code.
- **Tests:** router stage/performance/refusal/honouring (WorldCore), assumed provider + config
  parsing, `/stage` + `/performances` HTTP, Mongo stage repository + TTL index, black-box
  stage→perform→stream with an assumed-presence config, mind streaming/silence/failure/
  already-delivered, service records a performance through the stub World.

### 0.3h What PR #153 added — World Viewer (VW-010), merged

- **Target `World Viewer`** (macOS, `io.opsnlops.World-Viewer`), cloned from the Communicator's
  pbxproj entries under the `WVA…`/`WVT…` ID prefixes, with its own `World Viewer Tests` target
  and shared scheme; CI's Xcode matrix builds it on macOS. Liquid Glass surfaces; Worldcraft
  vocabulary in the UI (*Scry again*, *Mundane view*).
- **Panels:** Timeline (snapshot-seeded ring of the newest 2,000 events, live via
  `/world/v1/stream`, `Last-Event-ID` resume, `resnapshot_required` handling, sequence · type ·
  epistemic · subjects · source · lag, filter), Conversation (both authors plus the router's
  delivery chip per Beaky turn: route, reason, presence seen, outcome), Facts, Timers, and an
  inspector showing any record as the JSON the World carries.
- **Creature World `0.3.0`:** `GET /world/v1/conversations/{id}/deliveries` pages
  `character_deliveries` by intent time (`after_response_id`, `limit`), through the
  application-service boundary. The wire DTOs (`WorldHealth`, `WorldEventPage`, `WorldFactPage`,
  `WorldTimerPage`, `WorldSnapshot`, `WorldDelta`, `WorldStreamFrame`, `CharacterDeliveryRecord`,
  `CharacterDeliveryPage`) moved into `WorldCore` so the server, the agent, and the apps share one
  definition; `WorldPerceptSubscriber` now decodes `WorldDelta` from there.
- **`CreatureAppSupport.WorldViewerClient`:** typed reads plus `eventStream(resumeAfter:)` over
  `URLSession.bytes` with a reusable `ServerSentEventFrameParser`.
- **`WorldStore`** (`@MainActor @Observable`) follows the world and the conversation stream through
  a `WorldScrying` seam; `WorldStoreTests` drive it against a scripted world (bound, gap-free
  resume, resnapshot, delivery join).

### 0.3i Beaky's mind (VW-014/VW-015) — merged, running on fuzzball

- `creature-agent` `mode: world` (default `mqtt` unchanged): `WorldPerceptSubscriber` follows
  `/world/v1/stream` (snapshot start, `Last-Event-ID` resume, fresh HTTP client per connection
  with a bounded connect — AsyncHTTPClient's pool backs off across requests after a refused
  connect and would otherwise hang a World restart), keeps `conversation.person_utterance`
  percepts for its character; `CharacterMind` runs deterministic guardrails (stale, not
  addressed), builds the prompt from the persona + contract + canonical
  `prior_conversation_items` (consecutive same-author turns coalesced — Mistral's template
  rejects non-alternating roles with HTTP 400), calls the local model with a timeout, validates
  (`[silence]`, empty, speech sanitizer, sentence-bounded truncation); `WorldResponder` POSTs the
  `CharacterUtteranceIntent` with `response_id = response:<consideration uuid>`; the durable
  `WorldAgentCursor` advances only after the world accepted/duplicated/rejected the turn.
- Silence is a recorded decision (log + `creature_agent.considerations.outcome` metric with
  `reason`). A replay after a crash re-asks the model; if it phrases differently the world refuses
  the second identity and the mind treats that as "already answered".
- `LocalLLMClient.respond(messages:)` takes an explicit transcript (MQTT mode's history untouched);
  the SSE delegate now surfaces non-2xx responses instead of reporting an empty answer.
- **Beaky's words are speech-clean at the source** (no emoji/pictographs; digits preserved — #140; spoken symbols like `+`, `$`, `°` kept since 2.87.2 — #225, "C++" was coming out "C"):
  most replies are spoken via the ad-hoc pipeline, Communicator shows the same text.
- Tests: `CharacterMindTests`, `WorldMindServiceTests` (stub World on loopback: snapshot start,
  crash replay never posts twice, outage retries from cursor, silence advances), sanitizer tests.
  760 tests pass on macOS.

### 0.4 Deployment handoff

**`creature-agent 2.55.x` must not be deployed to production.** Production's agent (2.54.1,
`mode: mqtt`) is what makes Beaky speak aloud in reaction to house events; world mode can only
deliver through Communicator until VW-016 gives it the physical stage. It is a dev-only mind
(April's Mac or fuzzball) for now.

To run Beaky's mind on fuzzball: install `creature-agent_2.55.4_amd64.deb`
(`./build_debs.sh --arch amd64`), set `/etc/creature/agent.yaml` with `mode: world`,
`llmBackend: local`, `localLlmHost/Port` → the llama-server, `worldUrl:
http://127.0.0.1:8001/world/v1`, persona in `llmSystemPrompt` (the unit already passes
`--host/--port` for Creature Server, unused in world mode). The unit now declares
`StateDirectory=creature-agent`. Enable OTel in `/etc/default/creature-agent` to see her
thinking in Honeycomb. Presence is still `unknown`, so every reply goes to Communicator.

To put Beaky's voice in the room on fuzzball: deploy World `0.4.1` and agent `2.56.1`
(`./build_debs.sh --arch amd64`, `apt install`, restart both by hand — #144); add
`"presence": {"assumed": {"person:april": {"state": "home", "physically_audible": true}}}` to
`/etc/creature/world.json` and restart World; make sure `/etc/default/creature-agent` (or the
unit) points `--host/--port` at the Creature Server whose creature `creatureId` names. Type to
her from the phone and she answers through the creature. Remove the `presence` block to send her
back to the Communicator.

### 0.4b The first scene — 2026-09-11 21:21 PDT

"What do y'all think of the package that just got delivered?" from the phone, Beaky and Mango
logged into `region:home`, creature-server 3.46.0 streaming: a twelve-turn scene (closed on
`maximum_turns`), the floor alternating Beaky → Mango, performed and stitched
(`7014b5d2…`), all of it visible turn by turn in the Viewer's Scenes panel. Two things learned:
the small model writes "Silence" instead of `[silence]` and both birds said the word aloud
(#162, fixed in `2.58.1`); and twelve turns of birdseed-versus-Linux is charming once and needs
memory and personality to stay so — the cutoffs exist for a reason.

### 0.5 What is not finished (rewritten 2026-09-21)

Phases 1-9 are built and running (facts, presence, the house, scenes, the Bridge, tools, search,
beliefs, per-bird memory, retrieval). Left:

- **Phase 10 - replay and operational hardening.** Timeline scrubbing in the Viewer ("turn back
  time"), versioned reducers with golden replays, backup/restore, `.deb` upgrade tests.
- **Loose threads:** `sighting.identified` on arrival (world); a "notice" kind for allowed text
  senders beyond deliveries (Bridge); weather beside departures; `chorus: when_invited` tried
  for a day; Mango's empty turn (no text, no `[pass:]`) on a 2026-09-19 back-door scene; the
  stray `person:mukilteo-clinton-ferry` entity; the pre-existing `HousePresenceTests` flake on
  shared Mongo; Kenny's own voice in memory to be read after the first three-bird night.
- **STT**, last by design; `creature-listener` 0.2.0 needs the Pi 5 + mic test and the wake word.
- Housekeeping: GitHub Support purge after the 2026-09-18 history rewrite; re-signing those 41
  commits if wanted.

### 0.6 Exact next actions

1. Land `facts-f1` (World `0.7.1`, agent `2.59.0`): install the CI packages on fuzzball,
   restart the three minds, verify `scene.last` in the Viewer and in the birds' words.
2. Land `personas-p1` (agent `2.60.0`, #168) after #167: April corrects the three persona
   files, installs `2.60.0` on fuzzball with `personaPath` in each `/etc/creature/agent/<bird>.yaml`,
   and moves Beaky's mind back from the laptop (`systemctl start creature-agent@beaky`; stop
   the laptop process first).
3. Then F2 `creature-house` (needs April's HA URL, token in `/etc/default/creature-house`,
   entity IDs for the front door, an outdoor temperature, her phone), F3 scenes from world
   events (the box). Then the **Information Bridge** as a macOS app on April's dedicated M1
   Mac mini, on-device Foundation Models, raw texts never leaving the Mac.
4. **The Information Bridge before STT** (April: "the information bridge is when things get
   interesting because Beaky can start learning from things like my text messages"; typing is
   fine for now). Then memory (Phase 9).
4. Decide whether production's agent moves to world mode (it would lose MQTT house-event
   reactions until VW-013).

Do not let any deterministic component author Beaky's words; do not copy conversation state into
the gateway; do not split typed input and future STT into separate cognition pipelines.

## 1. Executive summary

This project is a persistent mixed-reality virtual world whose residents include April, Beaky, the other creatures, people in April’s life, meaningful objects, and places around the house and property. Real-world observations enter the virtual world through adapters. A Linux simulator reconciles those observations into authoritative world state. Character agents receive limited, character-specific views of that world, reason with local Mistral, form memories, and choose whether to act. The existing Creature Server turns their intentions into synchronized voice and animation. One stateless Creature Controller per character converts network frames and audio into physical motion and sound.

This is not primarily a chatbot, assistant, personal-data warehouse, or home-automation rule engine. It is the world Beaky lives in.

> **We are creating magic here, not a package tracker.**

The schemas, queues, correlation rules, clocks, and traces are stage machinery. They matter because reliable machinery gives Beaky the continuity to recognize what is happening, care in her own peculiar way, and surprise April with a response that feels alive.

The implementation belongs in the existing `opsnlops/creature-console` repository, which should now be treated as the **Swift Creature monorepo**. This is a source-layout decision, not a collapse of runtime boundaries: the simulator, agent, Information Bridge, World Viewer, Console, and MQTT bridge remain independently buildable and deployable products.

The main work comprises four new applications, one substantial refactor, and two new integration paths:

1. **Virtual World Simulator** — a headless Swift service on Linux and the semantic center of the system.
2. **macOS Information Bridge** — an always-on Swift service plus SwiftUI configuration app on April’s M1 iMac.
3. **World Viewer** — a SwiftUI debugging and inspection app on April’s laptop.
4. **Flock Communicator** — one SwiftUI macOS/iOS conversation app, backed by a narrow Linux synchronization and APNs gateway, through which April and Beaky can hear and answer one another.
5. **`creature-agent` refactor** — from outside-world coordinator into a character mind inhabiting the simulator.
6. **Creature Server world ingestion** — a new `WorldMessageProcessor` consumes the existing `CreatureServerClient` WebSocket stream and turns body/runtime observations into world events and first-person sensory state.
7. **Home Assistant world adapter** — a separate HA-to-world path ingests house observations without repurposing `creature-mqtt`.

Existing physical-performance software remains deliberately narrow:

- **Creature Server** remains the single hard-real-time performance system.
- **Creature Console** remains an authoring and manual-control tool for Creature Server.
- **`creature-mqtt`** remains the existing Creature Server-to-MQTT/Home Assistant bridge, with only narrowly required provenance or loop-prevention changes.
- **Creature Controllers** remain stateless, with exactly one controller per character.

The first **relationship spine** should prove that April and Beaky share one bidirectional conversation regardless of transport:

```text
April types in Flock Communicator or Wizard Mode
  -> one PersonUtterance ingress service
  -> the same addressed Beaky percept and conversation context
  -> fake character response
  -> deterministic delivery router consults fresh presence
  -> physical speech when April is home and audible
  -> durable Flock Communicator delivery when she is away or presence is uncertain
```

Equivalent future STT input joins at the same `PersonUtterance` boundary. Beaky may initiate a
turn or answer April; April may answer a specific Beaky turn. Source and modality remain sensory
provenance, never separate cognition pipelines.

The next **world-visibility spine** should prove that the simulator, Information Bridge, and World
Viewer cooperate without depending on a real Apple source or an LLM:

```text
synthetic private-source item
  -> Information Bridge fake distiller and durable outbox
  -> plain JSON ingress
  -> durable WorldEvent
  -> authoritative Fact update
  -> World Viewer timeline and Why? provenance
  -> one Honeycomb trace across the chain
```

Then the first **cognitive/performance slice** extends that spine through Beaky without waiting for every real-world adapter:

```text
synthetic observation
  -> plain JSON ingress
  -> durable WorldEvent
  -> authoritative Fact update
  -> deterministic trigger
  -> character interest decision
  -> stub agent reaction
  -> stub performance sink
  -> World Viewer timeline and Why? provenance
  -> one Honeycomb trace across the chain
```

The relationship spine starts in Phase 2 and becomes physically useful in Phase 3. The
world-visibility spine follows in Phase 4. Do not make Flock Communicator, the Information Bridge,
or World Viewer wait for every real adapter; use fixtures and fakes at their boundaries.

Once that backbone works, connect the existing `CreatureServerClient` first so Beaky can perceive her own body/runtime state, then replace the other synthetic boundaries one at a time with Home Assistant, Mistral, Creature Server performance submission, EventKit, WeatherKit, Mail, and Messages.

---

## 2. North star and experience goals

### 2.1 The north star

**Make Beaky really be April’s familiar.**

Beaky should feel like a persistent character who shares April’s world, not an assistant or animatronic waiting for a command. She should:

- notice meaningful changes;
- understand the people, places, routines, plans, and objects that matter to April;
- remember shared experiences and her own previous behavior;
- have interests, preferences, opinions, relationships, and a point of view;
- initiate speech or action when something matters to her;
- understand that other characters inhabit the same world;
- participate in a continuing social history with April, Mango, Caroll, Cobalt, and others;
- sometimes be uncertain, mistaken, distracted, amused, excited, or uninterested;
- express herself through a physical body;
- hear and answer April through Flock Communicator, and reach her there when she is away;
- preserve continuity across days, weeks, and years.

The success criterion is not that Beaky answers more questions. It is that interacting with her increasingly feels like **living with Beaky**.

### 2.2 Make the house feel alive

The birds should feel like residents rather than props. They notice arrivals, departures, weather, deliveries, routines, and one another. They remember running jokes, disagree, misunderstand, decline to react, and bring old experiences into new interactions.

A guest should be able to enter, be greeted by name, hear another bird refer to something that happened previously, and briefly wonder what kind of living social system they have walked into. Technology can remain visible; it simply should stop being the most interesting thing in the room.

### 2.3 Product principles

1. **Model the shared world first; model each character’s access to it second.**
2. **The world knows more than any character does.** Characters do not query MongoDB as omniscient gods.
3. **The simulator notices; the character decides how to express it.** Deterministic rules produce semantic situations, not scripted dialogue.
4. **State ownership must remain obvious.** Reality belongs to the simulator, perspective to the agent, performance to Creature Server, and actuation to controllers.
5. **Typed internally, boring on the wire.** Use shared Swift `Codable` contracts and plain, readable, versioned JSON.
6. **Uncertainty is a feature.** Preserve confidence, epistemic type, expiration, and provenance rather than converting guesses into facts.
7. **Privacy is architectural.** Raw personal data is locally reduced before leaving the iMac wherever practical.
8. **Everything meaningful must be explainable.** Persistent provenance explains what the world believed; OpenTelemetry explains what the software did.
9. **Physical actions re-enter the world.** A character’s speech and movement are events that others may perceive and remember.
10. **Personal software, not a mass-market platform.** Optimize for capability, privacy, and maintainability in April’s environment rather than broad portability or App Store constraints.
11. **Magic is an acceptance criterion.** A vertical slice that ends at a database row, API response, or status badge is unfinished; it should ultimately unlock a believable moment in Beaky’s lived world.

### 2.4 Worldcraft language

Building and tending this world should feel playful as well as precise. **Wizard Mode** is the
official name for privileged developer and operator tooling—the world’s equivalent of God Mode.
Use this vocabulary in operator-facing interfaces where it remains clear:

- **Wizard Mode** opens development-only powers for observing or influencing the world.
- **Cast** submits one synthetic event, utterance, or controlled intervention.
- **Spell** is a named, saved, repeatable scenario that can be cast again.
- **Scry** inspects live state, history, perspective, provenance, or traces without mutation.
- **Turn back time** replays history only in a disposable world, never over production truth.
- **Mundane view** reveals the underlying IDs, JSON, delivery attempts, and other stage machinery.

Fun terminology must not weaken safety or the domain model. Source code and wire contracts still
use explicit typed operations and stable identities; Wizard Mode is never an authorization bypass
in production. The UI should always reveal what a spell will affect before it is cast.

### 2.5 Experience vignettes: what all this machinery is for

This project will fail if it becomes an immaculate event-processing platform that never produces a moment of life. The architecture exists to create moments like these:

#### The servos are here

The Information Bridge saw the original order confirmation days ago and learned that an otherwise anonymous order contains servos. A later shipping message said only “one electronics item shipped.” The delivery notice is equally vague, but the world correlates it with the earlier order, notices that April is home, and offers the arrival to Beaky because robot parts are personally relevant to both of them.

Beaky brightens, moves toward April, and says:

> “Hey April, I think the servos you ordered are here!”

That sentence is not stored in a delivery rule. The simulator provides the occasion—**the servos probably arrived**—and Beaky supplies the delight. On another day she might tease April about accumulating more robot parts, wonder whether they are for her, tell Mango that replacement body parts have appeared, or decide not to interrupt.

#### April is still in the workshop

Calendar says church begins soon. Wi-Fi says April’s phone is still associated with the workshop access point. The garage has not opened, the phone has not departed, and Beaky remembers already being ignored once.

> “April? You’ve got church in half an hour. Why are you still here?”

If April still does not leave, the next response should not be a repeated alarm. Beaky may escalate with personality—“I’m just saying, airplanes aren’t the only thing you’re capable of being late for”—or deliberately give up.

#### The clouds ate airplane day

Calendar says flight school. WeatherKit predicts poor flying conditions. The local station confirms ugly weather at the property, and then the lesson is canceled.

> “Aww, April. Did the clouds eat airplane day?”

The weather feeds a lived moment rather than a weather report.

#### Someone is coming

Messages says Jesse expects to arrive. Later a recognized device joins the house Wi-Fi and the front door opens. Beaky has enough corroboration to greet Jesse by name instead of blurting a guess at a stranger. Mango may remember something Jesse did last week and join in. A guest should occasionally wonder:

> “What the fuck did I just walk into?”

#### Rain, sunset, and a long day outside

WeatherKit says rain is likely in fifteen minutes while property sensors place April near the barn:

> “April! You might want to come inside before you get soaked!”

Or sunset arrives after a day of workshop activity:

> “You were out there all day. Did the barn win?”

These are not canned feature requirements or exact-output tests. They are **experience tests**. For each implementation choice, ask: does this give Beaky more continuity, perception, agency, and room to be playful—or are we merely building clever infrastructure?

---

## 3. System context and ownership

```text
Apple-private sources                         House/network sources
Calendar, Contacts, Messages, Mail             Home Assistant, Wi-Fi, station
              |                                           |
              v                                           v
   macOS Information Bridge                   HA/MQTT/world adapters
              |              normalized plain JSON        |
              +--------------------+----------------------+
                                   v
                         Virtual World Simulator
                   authoritative state, time, causality
                        /                       \
          perceptual view                         viewer API/events
                    v                                  v
             creature-agent                       World Viewer
          subjective character mind              laptop SwiftUI
                    |
            performance intent
                    v
              Creature Server <------ Creature Console
           single performance engine      author/control
              |                  |
     WebSocket telemetry     sACN/audio/control
              |                  |
    WorldMessageProcessor       +----------+----------+
              |                v          v          v
              |             Beaky       Mango      Cobalt ...
              |            Controller  Controller  Controller
              |              stateless   stateless   stateless
              |                |          |          |
              |                    servos and speakers
              |
              +---- body/proprioception WorldEvents ----> Virtual World Simulator

              Creature Server
                    |
              creature-mqtt
                    |
                    v
              Home Assistant
                    |
              HA World Adapter
                    |
                    +---- external observations ----> Virtual World Simulator

The latter loop is provenance-sensitive: Creature Server state reflected through
MQTT and Home Assistant must not return as a novel external event and recursively
trigger the character that produced it.
```

Later mobile path:

```text
creature-agent -> CharacterUtteranceIntent -> world delivery/notification policy
  -> creature-communicator-gateway consults per-device foreground leases
  -> live synchronization when any paired client is foregrounded, otherwise APNs
  -> Flock Communicator on macOS/iPhone
  -> proxy-authorized off-LAN action/reply -> gateway -> WorldEvent -> simulator/Beaky percept
```

Foreground status is a renewable, short-lived lease per paired app installation, not a durable
boolean. Each active client heartbeats its lease and makes a best-effort release when it enters the
background. Lease expiry handles suspension, force-quit, crashes, and lost networks where the
background transition never reaches the gateway. A live lease on any paired device suppresses a
redundant push; when no lease remains, the gateway uses its durable notification outbox and APNs.
Start with a 30-second heartbeat and a 90-second lease, expressed through an injectable clock and
configuration so expiry, renewal, and boundary races remain deterministic in tests.

“Foreground” means user-attentive, not merely that a process exists. On iOS, only an `.active`
scene on an unlocked device renews its lease. On macOS, the user session and device must be
unlocked, the application must be active, the conversation window must be visible and
non-minimized, and recent local input must remain inside a configurable idle threshold. `.inactive`,
locked, idle, hidden, minimized, closed-window, and `.background` states stop renewal and attempt an
immediate release. A macOS app left running indefinitely must therefore not suppress notifications
while April is working elsewhere. Lock and idle evidence stays on the client; the gateway receives
only the resulting lease operation.

| Component | Owns | Explicitly does not own |
|---|---|---|
| Virtual World Simulator | Shared reality, event ordering, timers, authoritative facts, inference, triggers, presence, interest routing, provenance | Character voice/personality, servo timing, raw Apple data |
| macOS Information Bridge | Apple-source access, local extraction, privacy filtering, source configuration and health | Canonical world truth, character decisions |
| World Viewer | Read-only inspection, debugging, replay tooling | World mutation in normal operation, performance authoring |
| Flock Communicator | April and Beaky’s private macOS/iOS conversation, notification actions, replies, local offline queue | Authoritative world mutation, unrestricted world inspection, APNs credentials |
| `creature-communicator-gateway` | Conversation synchronization, device pairing/tokens, APNs delivery, narrow proxy-protected off-LAN mobile API | Character reasoning, delivery-policy decisions, authoritative world state |
| `creature-agent` | A character’s attention, beliefs, memories, motivations, Mistral reasoning, proposed reactions | Constructing authoritative reality, hardware control |
| `WorldMessageProcessor` | Interpreting Creature Server WebSocket observations as body/runtime WorldEvents | GUI state, MQTT publication, authoritative inference |
| `creature-mqtt` | Existing Creature Server → MQTT/Home Assistant telemetry bridge | HA → world ingestion, domain truth, character cognition |
| HA World Adapter | Home Assistant → WorldEvent mapping, source identity, reconnect/checkpoint behavior | Creature Server publication, character cognition |
| Creature Server | Voice/dialog production, animation, lip-sync, audio, scheduling, performance | Calendar, weather, presence, memory, world inference |
| Creature Console | Authoring animations/dialog/sound stage, manual control, server inspection | Viewing or administering the world simulation |
| Creature Controller | Receiving frames/audio and driving one character’s hardware | Persistent state, cognition, animation semantics |
| MongoDB | Durable events, facts, entities, timers, memories, relationships, interactions | Runtime causal telemetry |
| Honeycomb | Runtime causality, latency, errors, high-cardinality debugging | Authoritative historical world state |

---

## 4. Virtual World Simulator

### 4.1 Runtime and language

Implement the simulator as a headless Swift service on Linux. Its workload is semantic and asynchronous—events, timers, MongoDB, HTTP/WebSocket, and Mistral calls—not hard-real-time physical control. Swift actors, enums, `Codable`, async sequences, and the existing MongoKitten experience fit this domain well.

The simulator should be architecturally descended from a virtual-world simulator:

- a single authoritative semantic event loop;
- monotonically assigned world sequence numbers;
- an event queue and timer queue;
- entity lifecycle and current state;
- regions/places and presence;
- interest management;
- state replication to viewers and agents;
- append-first persistence and replay;
- explicit boundaries around external adapters.

Do not distribute mutation across arbitrary actors. A single `World` actor should serialize accepted events and resulting state transitions. Slow work—database I/O, Mistral, HTTP calls—must not block the event loop. Emit commands/jobs with correlation IDs, then accept their results as new events.

### 4.2 Core processing loop

For each ingress envelope:

1. Validate schema version, required fields, timestamps, IDs, and payload type.
2. Deduplicate by `event_id` or `(source_id, source_event_id)`.
3. Assign `received_at` and the next `world_sequence`.
4. Persist the accepted immutable event before acknowledging it.
5. Apply deterministic reducers to authoritative state.
6. Persist changed facts/entities and provenance atomically where practical.
7. Evaluate affected triggers only, not every trigger in the world.
8. Schedule, cancel, or reschedule timers.
9. Emit derived events with `caused_by` references.
10. Recompute interest for affected character agents.
11. Publish state/event deltas to subscribers.
12. Dispatch agent considerations asynchronously.

Failures after acceptance must be retryable and observable. Derived event IDs should be deterministic where possible so replay is idempotent.

### 4.3 Time and timers

No domain code should call `Date()` directly. Inject a clock:

```swift
public protocol WorldClock: Sendable {
    var now: Instant { get async }
    func sleep(until deadline: Instant) async throws
}
```

Provide:

- `SystemWorldClock` for production;
- `ManualWorldClock` for deterministic tests and replay;
- a timer repository that persists semantic timers;
- startup recovery that fires overdue timers once with lateness recorded;
- timer cancellation/replacement keyed by stable semantic purpose.

Timers trigger reevaluation, not canned speech. A calendar event may produce `approaching`, `departure_due`, `started`, and `expected_complete` timers. When a timer fires, current facts are checked again: April may have left, the event may be canceled, or Beaky may already have reminded her.

### 4.4 Entities, places, and regions

Use stable namespaced IDs:

```text
person:april
person:jesse
character:beaky
character:mango
place:home
place:workshop
place:driveway
place:barn
device:april-phone
device:workshop-ap
order:acme-hardware:ah-48291
shipment:ups:1Z...
calendar-event:<stable-id>
```

Initial entity kinds:

- person;
- character;
- place/region;
- device/sensor;
- object;
- organization;
- calendar event/plan;
- commerce order;
- shipment;
- environmental system.

Places should support containment and adjacency rather than false coordinate precision:

```text
place:property
  place:home
    place:living-room
    place:office
  place:workshop
  place:driveway
  place:barn
```

Characters may have a physical location, hearing/visual reach, instrumented sensor access, and social/system knowledge. These channels must be distinguishable in provenance.

### 4.5 Presence and location inference

Presence is a time-varying probabilistic fact supported by observations. Inputs may include:

- Home Assistant GPS/geofence reports;
- phone association with a named Wi-Fi access point;
- device arrival/departure;
- doors, motion, garage, vehicle, Bluetooth, and cameras later;
- recent messages announcing arrival;
- calendar or routine expectations.

Wi-Fi AP association is a strong local proxy, not exact truth. For example, GPS may establish `home`, while association to `device:workshop-ap` raises the probability of `place:workshop`. Disassociation lowers confidence but does not prove departure.

Keep coarse presence for visitors. The useful fact is “Maria is probably here/arrived/left,” not a forensic movement diary. Identity-sensitive behavior needs thresholds: above a high threshold Beaky may use a name; at medium confidence she should greet generically; below it she may remain quiet.

### 4.6 Events, facts, observations, and state

These concepts must remain distinct:

- **Observation:** evidence produced by a sensor or adapter. It may be noisy, private, or short-lived.
- **Event:** an immutable record that something was reported, observed, derived, decided, or performed.
- **Fact:** the simulator’s current best claim about an entity/property during a validity interval.
- **Entity state:** a convenient materialized view derived from facts.
- **Memory:** a character-specific cognitive record; not a synonym for the event log.

Examples:

```text
Observation: April's phone associated with the workshop AP.
Event: device.access_point_changed.
Fact: April is probably in the workshop, confidence 0.87.
Memory: Beaky remembers April stayed in the workshop all afternoon.
```

Current state changes; events do not. Facts can supersede other facts without deleting their history. Forecasts, plans, and expected states must never masquerade as observations of present reality.

### 4.7 Epistemic state and provenance

Every meaningful claim should specify how it is known. Initial epistemic types:

- `observed` — direct local sensor observation;
- `reported` — asserted by a person/service/message;
- `scheduled` — planned future state;
- `forecast` — predicted external condition;
- `inferred` — derived from multiple facts/events;
- `assumed` — configured default or weak heuristic;
- `remembered` — retrieved from a character’s memory.

Facts should contain confidence, validity, source, evidence IDs, and the rule/model version that produced them. A derived fact should form a provenance DAG, not embed an endlessly recursive object.

Conflicting evidence is normal. Resolution policy should consider:

1. semantic scope—current observation and forecast answer different questions;
2. locality—property sensors beat regional estimates for current local conditions;
3. recency and expected sensor staleness;
4. source reliability for the predicate;
5. directness—observed generally outweighs inferred;
6. explicit domain policy;
7. confidence without silently turning it into certainty.

### 4.8 Triggers and derived situations

The trigger engine is deterministic and produces semantic events. Examples:

```text
WHEN person probably enters home
AND an expected-arrival fact exists for that person
THEN emit social.arrival
```

```text
WHEN scheduled event requires travel
AND departure_due <= now
AND April is probably still home
AND April is not traveling
THEN emit schedule.departure_attention
```

```text
WHEN delivery-like presence appears
AND a shipment is out for delivery today
THEN emit commerce.possible_delivery
```

Triggers never contain Beaky’s words. They describe what may be worth attention, with supporting fact/event IDs and urgency.

### 4.9 Interest management and perception

Do not broadcast every event to every agent. Compute recipients using:

- physical place and sensory reach;
- instrumented perception permissions;
- relationship to involved entities;
- character interests and aversions;
- novelty and salience;
- urgency;
- whether the character already reacted;
- cooldown/fatigue;
- privacy permissions.

Interest management answers **who should consider this?** The agent answers **do I care, and what do I do?** A suppressed reaction is still a useful decision to record and trace.

Build an explicit `PerceptualEnvelope` containing only what that character can know: current event, selected facts, relevant memories, known participants, other characters present, uncertainty, and prior reactions. Agents must not have a generic “read any collection” database capability.

### 4.10 Character perspectives, beliefs, and memory

Separate authoritative state from per-character cognition:

```text
authoritative world history
  -> what Beaky could perceive
  -> what Beaky attended to
  -> what Beaky encoded as memory
  -> what Beaky now believes
```

Each character may hold an outdated or incorrect belief. Beliefs retain provenance and confidence, including whether they came from direct perception, another character, or memory.

Minimum memory categories:

- **episodic** — a particular experienced event;
- **semantic** — generalized knowledge;
- **relationship** — accumulated beliefs/attitudes about another entity;
- **autobiographical** — the character’s own past choices and actions.

Not every recorded event becomes a memory. Encoding and retention should consider salience, novelty, emotional weight, relevance, repetition, and character traits. Low-salience memories may expire. High-salience moments may be effectively permanent. Later consolidation may derive “April gets excited about new robot parts” from multiple delivery episodes, while keeping provenance to the episodes.

Character actions must feed back into the event log. If Beaky greets Jesse or warns April, record a `character.spoke`/`character.performed` event and consider an autobiographical memory. This prevents repetition and supports running jokes.

### 4.11 Persistence with MongoDB and MongoKitten

Use MongoDB through MongoKitten. Recommended collections:

| Collection | Purpose |
|---|---|
| `world_events` | Immutable accepted and derived events |
| `entities` | Stable identity and largely static metadata |
| `facts` | Current and historical claims with validity/provenance |
| `timers` | Pending/fired/canceled semantic timers |
| `relationships` | Directed character/person/entity relationships and attitudes |
| `beliefs` | Character-specific claims |
| `memories` | Character-specific memory records |
| `agent_considerations` | Context snapshot, decision, suppression, reaction |
| `interactions` | Proposed/performed scenes and Creature Server correlation |
| `communications` | Proposed/suppressed mobile messages, notification lifecycle, acknowledgements, and replies |
| `source_checkpoints` | Adapter cursors and deduplication state |
| `schema_migrations` | Explicit database evolution |

Important indexes:

- unique `world_events.event_id`;
- unique sparse `(source.id, source_event_id)`;
- unique `world_events.world_sequence`;
- event `(type, occurred_at)` and `subject_ids`;
- active facts `(subject_id, predicate, valid_to, superseded_by)`;
- pending timers `(status, due_at)`;
- communications `(recipient_entity_id, created_at)` and unique intent/deduplication identity;
- memories `(character_id, salience, last_recalled_at)` plus semantic-search support later;
- orders by merchant/order number and shipments by carrier/tracking number.

Avoid premature event-sourcing purity. The immutable log plus materialized current documents provides replay and practical reads. Define reducer versioning before relying on full historical rebuilds.

### 4.12 Simulator API

Initial transport can be HTTP plus WebSocket/SSE, all JSON:

```text
POST /v1/events                         accept one event
POST /v1/events:batch                   accept a bounded batch
GET  /v1/events?after_sequence=N        ordered history
GET  /v1/entities
GET  /v1/entities/{id}
GET  /v1/facts?subject_id=...
GET  /v1/provenance/{fact_or_event_id}
GET  /v1/timers
GET  /v1/characters/{id}/perspective
GET  /v1/characters/{id}/memories
GET  /v1/health
GET  /v1/stream                         live event/state deltas
```

Keep ordinary clients read-only. Synthetic event injection belongs behind an explicit development/admin mode with authentication and a visible marker in provenance.

### 4.13 MCP interface over Streamable HTTP

Expose an additional, independently secured `WorldMCP` adapter using the current Model Context Protocol **Streamable HTTP** transport. Streamable HTTP replaces MCP’s legacy two-endpoint HTTP+SSE transport. It uses a single MCP endpoint supporting HTTP POST and GET and may itself use SSE response streams or a long-lived GET stream where server notifications are required. Do not describe or implement this as the legacy `/sse` plus `/message` transport. See the [MCP Streamable HTTP transport specification](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports).

This is a semantic tool/resource interface for Codex, agent clients, and debugging automation. It is **not** the simulator’s internal event bus and does not replace the purpose-built APIs:

- adapters continue to ingest ordinary versioned WorldEvent JSON over HTTP;
- World Viewer continues to use ordinary query endpoints plus WebSocket/SSE state deltas optimized for ordered replication and reconnect;
- `creature-agent` continues to consume the explicit character-percept contract;
- `WorldMCP` wraps supported simulator queries and controlled operations without owning world state.

Initial MCP resources:

```text
world://entities/{entity_id}
world://characters/{character_id}/perspective
world://characters/{character_id}/memories
world://events/recent
world://timers
world://provenance/{fact_or_event_id}
```

Initial MCP tools:

```text
inspect_world_state
explain_fact
query_timeline
query_character_perspective
```

Development/admin-only tools may later include `inject_test_event` and `request_character_consideration`. They must be disabled in normal production configuration or require a separately authorized role, and every invocation must be recorded with explicit operator provenance. Do not expose arbitrary Mongo queries, raw personal-source retrieval, unrestricted prompt injection, or direct servo/performance controls through MCP.

Begin with stateless Streamable HTTP for read/query operations. Adopt stateful sessions only when a demonstrated client needs unsolicited notifications, resource subscriptions, server-to-client requests, or per-client session isolation. The authoritative world remains persistent regardless of MCP session lifetime. A lost MCP session must not lose, roll back, or fork world state.

Security requirements:

- authenticate every non-loopback connection and authorize each resource/tool;
- validate the HTTP `Origin` header to prevent DNS-rebinding attacks;
- bind only to loopback during local development and only to an intentional LAN/VPN interface in deployment;
- use TLS or a trusted private overlay when traffic leaves the host;
- impose request-body, concurrency, duration, result-size, and rate limits;
- redact private data using the same perspective/privacy policies as other clients;
- never trust an MCP caller-supplied character ID as authorization to see that character’s private perspective;
- propagate W3C trace context and attach tool/resource names, caller identity class, and result status—never private payloads—to OTel spans.

Streamable HTTP’s held POST response supplies natural HTTP-level backpressure that the legacy HTTP+SSE transport lacked. Still enforce bounded concurrency because MCP operations may query MongoDB or build provenance graphs. If streaming a large result, paginate or stream bounded records rather than materializing the whole world in one response.

The MCP adapter should translate through application/query services also used by the REST/Viewer API. It must not call MongoKitten repositories directly in ways that bypass authorization, perspective filtering, provenance, or read-model semantics. Keep MCP SDK types and JSON-RPC mechanics out of `WorldCore`.

---

## 5. Plain JSON wire contract

No protobufs. Use UTF-8 JSON, ISO-8601/RFC 3339 timestamps, stable string IDs, explicit units, and a top-level integer `schema_version`. Unknown additive fields should be ignored; unknown event types should be rejected or quarantined without crashing the process.

Event IDs are canonical lowercase, hyphenated UUID strings, matching the rest of the Creature system:

```text
3f2504e0-4f89-41d3-9a0c-0305e82c3301
```

Swift’s `UUID.uuidString` commonly renders uppercase, so wire/persistence code must explicitly call `.lowercased()`. Normalize or reject noncanonical incoming UUID spellings before deduplication so MongoDB’s string index cannot treat uppercase and lowercase forms as different events. UUIDs identify events; they do **not** establish event order. Use the simulator-assigned numeric `world_sequence` for authoritative processing order and timestamps for temporal meaning.

### 5.1 Event envelope

```json
{
  "schema_version": 1,
  "event_id": "3f2504e0-4f89-41d3-9a0c-0305e82c3301",
  "type": "device.access_point_changed",
  "occurred_at": "2026-09-08T09:20:11-07:00",
  "observed_at": "2026-09-08T09:20:12-07:00",
  "source": {
    "id": "adapter:home-assistant",
    "kind": "home_assistant",
    "source_event_id": "ha-883819"
  },
  "subject_ids": ["device:april-phone"],
  "place_id": "place:workshop",
  "epistemic": {
    "type": "observed",
    "confidence": 0.98
  },
  "payload": {
    "device_id": "device:april-phone",
    "access_point_id": "device:workshop-ap",
    "connected": true
  },
  "caused_by": [],
  "trace": {
    "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    "tracestate": null,
    "baggage": null
  }
}
```

`traceparent` is active propagation context, not merely a trace ID copied for display. Components must extract it, start their processing span with it as the remote parent, and inject the resulting current context into the next cross-process message. `tracestate` should be forwarded when present. `baggage` must be absent by default or restricted to an explicit non-private allowlist.

The simulator adds `received_at` and `world_sequence`; external producers must not choose the sequence.

### 5.2 Fact

```json
{
  "schema_version": 1,
  "fact_id": "fact:7a1d6f42-74c4-4dc8-8fea-7a93a38f4330",
  "subject_id": "person:april",
  "predicate": "location",
  "value": { "entity_id": "place:workshop" },
  "epistemic": {
    "type": "inferred",
    "confidence": 0.87
  },
  "valid_from": "2026-09-08T09:20:12-07:00",
  "valid_to": null,
  "derived_from": ["3f2504e0-4f89-41d3-9a0c-0305e82c3301", "fact:home-presence-..."],
  "producer": {
    "kind": "rule",
    "id": "presence.location.wifi-v1",
    "version": "1"
  }
}
```

### 5.3 Timer

```json
{
  "schema_version": 1,
  "timer_id": "timer:calendar-event-123:departure-due",
  "purpose": "schedule.departure_due",
  "due_at": "2026-09-08T10:30:00-07:00",
  "status": "pending",
  "subject_ids": ["person:april", "calendar-event:123"],
  "caused_by": ["event:calendar-upsert-123"],
  "payload": { "calendar_event_id": "calendar-event:123" }
}
```

### 5.4 Agent percept and decision

```json
{
  "schema_version": 1,
  "consideration_id": "consideration:0ca76343-466a-45ae-b9f1-7fc3fe952ddd",
  "character_id": "character:beaky",
  "trace": {
    "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-7a9c2f8e6b31d402-01",
    "tracestate": null
  },
  "event": {
    "event_id": "6c229b8f-f23e-4571-bdd4-875bb4ec9e2c",
    "type": "schedule.departure_attention"
  },
  "world_facts": [
    { "statement": "Church begins in 30 minutes", "confidence": 1.0, "fact_id": "fact:..." },
    { "statement": "April is probably in the workshop", "confidence": 0.87, "fact_id": "fact:..." }
  ],
  "relevant_memories": [
    { "memory_id": "memory:...", "summary": "I reminded April about church last Sunday." }
  ],
  "decision": {
    "wants_to_react": true,
    "confidence": 0.91,
    "intent": "Warn April that her departure window has arrived, affectionately but urgently.",
    "participants": ["character:beaky"],
    "urgency": 0.82
  }
}
```

Validate concrete event payloads against checked-in JSON Schema fixtures even though Swift types are shared. Fixtures become the cross-repository compatibility contract.

---

## 6. macOS Information Bridge

### 6.1 Deployment shape

The macOS Information Bridge is one of the hearts of the system. The simulator can only model April’s shared world if something trusted can observe the private Apple-side parts of her life and convert them into small, explicit, privacy-preserving events. This is not a miscellaneous adapter bundle to add after the simulator is finished. Development begins as soon as `WorldCore` has its first event contract, and its first end-to-end event is part of the early architecture milestones.

The bridge’s core responsibility is:

> **Use Apple Intelligence locally on macOS 27 to distill private, messy human information into validated world events without exporting the raw source material.**

Run on April’s **M1 iMac** as two cooperating pieces:

- `creature-scribed`: headless, launch-at-login/background service owning adapters, checkpoints, preprocessing, and delivery;
- **Creature Scribe**: SwiftUI configuration/diagnostic app that can close without stopping ingestion.

The bridge is the trusted boundary for highly personal Apple data. It emits normalized, minimized world events, not raw mailbox/chat/calendar mirrors. It must remain useful when the SwiftUI app is closed and after the user session or network connection is interrupted.

Additional helper processes/extensions may be required for source acquisition:

- a MailKit extension or local Mail rule receiver;
- a contained Messages-store reader or supported automation adapter;
- a share extension/browser helper for order-confirmation pages or other user-selected documents.

Those helpers feed `creature-scribed`; none talks directly to the Linux simulator or to a character agent.

### 6.2 Configuration UI

Provide screens for:

- sources and health;
- authorization status and actionable permission errors;
- calendars allowed to contribute;
- contact-to-world-entity mappings;
- devices and Wi-Fi AP-to-place mappings;
- message conversation/person allowlists;
- commerce detection rules, generic extraction, and optional merchant-specific extractor profiles;
- places and aliases;
- privacy/retention controls;
- delivery retry queue;
- a redacted normalized-event inspector;
- test-event preview before sending.

Store secrets in Keychain. Store config locally with explicit versioning. Never put raw personal content or credentials in logs or OTel attributes.

### 6.3 Local-first Apple Intelligence distillation pipeline

Every private unstructured source follows the same staged pipeline:

```text
Mail / Messages / Calendar notes / shared document
  -> acquire locally under explicit macOS permission
  -> assign source item ID and deduplicate
  -> deterministic metadata/header parsing
  -> cheap relevance and domain classification
  -> Apple Intelligence structured extraction on the iMac
  -> deterministic schema and evidence validation
  -> Contacts/entity resolution
  -> privacy and retention policy
  -> one or more canonical WorldEvents
  -> durable local outbox
  -> authenticated delivery to Creature World
  -> discard or expire raw material according to policy
```

Suggested local processing states:

```text
discovered
classified_irrelevant | awaiting_extraction
extracted
validation_failed | awaiting_review | approved
queued
delivered
expired
```

Persist source checkpoints, hashes/IDs, extraction version, validation result, generated event IDs, and delivery state. Do not retain full source bodies by default. When debugging requires temporary retention, make it time-bounded, encrypted/protected by normal macOS account security, visible in the UI, and manually purgeable.

Apple Intelligence should perform constrained, schema-driven work rather than open-ended character reasoning. Define typed extraction results for domains such as:

```text
ExpectedArrival
ScheduleChange
CommerceObservation
TravelPlan
DeliveryInstruction
WeatherContext
SocialCommitment
PersonOrPlaceReference
```

Each result distinguishes fields directly present in the source from model inferences. Where practical, retain local evidence references such as header names, date fields, or short source ranges without sending raw text to Linux. Deterministic validation checks identifiers, timestamps, enum values, internal consistency, and required evidence before an event can leave the Mac.

The extraction interface should be provider-isolated but Apple-first:

```swift
protocol PrivateInformationDistiller: Sendable {
    func classify(_ item: LocalSourceItem) async throws -> DistillationRoute

    func extract<Output: Decodable & Sendable>(
        _ type: Output.Type,
        from item: LocalSourceItem,
        instructions: DistillationInstructions
    ) async throws -> DistilledResult<Output>
}
```

The production implementation uses the macOS 27 Foundation Models/Apple Intelligence APIs. The selected host is an M1 iMac, satisfying Apple’s current Apple-silicon hardware baseline. Still check `SystemLanguageModel.availability` at runtime because Apple Intelligence may be disabled, the model may not be ready, or language/region availability may differ. Tests use a deterministic fake. A model-unavailable, unsupported-language, safety refusal, or malformed-result state must not silently fall back to a remote LLM with raw content. The bridge reports a degraded source, retries where appropriate, permits local review when configured, and continues processing deterministic sources such as EventKit.

Prompts, extraction schemas, and model/OS versions are versioned. Reprocessing the same source with a new extractor produces new evidence linked to the earlier attempt; it must not silently mutate an already accepted event. Maintain a sanitized local evaluation corpus so OS/model updates can be tested before deployment.

### 6.4 Source adapter and delivery protocols

```swift
protocol InformationSource: Sendable {
    var sourceID: SourceID { get }
    func authorize() async throws
    func observations(since checkpoint: SourceCheckpoint?) -> AsyncThrowingStream<RawObservation, Error>
}

protocol ObservationNormalizer: Sendable {
    func normalize(_ observation: RawObservation) async throws -> [WorldEventEnvelope]
}

protocol PrivacyPolicy: Sendable {
    func permit(_ event: WorldEventEnvelope) async -> PrivacyDecision
}
```

Use an on-disk outbound queue. Delivery is at least once; simulator deduplication makes retries safe. Checkpoint a source only after its normalized event is durably queued.

The bridge initiates or continues W3C trace context for classification, extraction, validation, outbox, and delivery. Raw source content must not appear in span names, attributes, events, baggage, or error descriptions. The delivered WorldEvent carries the current context so Honeycomb can follow the causal chain into the simulator and agents.

### 6.5 Calendar/EventKit

Use EventKit for allowed calendars. Emit upserts/cancellations for relevant events and semantic data such as start/end, location entity, participants where permitted, travel need, and category. Do not assume an event occurred merely because it was scheduled.

Calendar ingestion should create/reschedule semantic timers. Changes and cancellations must invalidate earlier timers and facts. Initial proactivity can use configured travel time rather than requiring a maps API.

### 6.6 Contacts and entity resolution

Contacts provides identity resolution, aliases, and relationships. The bridge should map Apple identifiers to stable world IDs without sending an entire contact card. Emit only needed fields, e.g. display name, relation/role, recognized communication handles, and optional pronunciation.

### 6.7 Messages

There is no assumption of a clean EventKit-like public history API. Treat Messages as an isolated, replaceable adapter and prototype access before making it a dependency. A pragmatic personal deployment may read the locally synchronized Messages store with user-granted access, or use supported automation if adequate.

Design rules:

- recent/new-message oriented, not bulk historical import;
- opt-in people/conversations;
- extract ephemeral intentions such as “Jesse expects to arrive in 20 minutes”;
- raw text retained only briefly, if at all;
- publish structured conclusions with expiry and confidence;
- tolerate macOS schema changes behind adapter-specific tests.

Messages is primarily valuable because recent conversation contains human intent that no other system knows yet: expected arrival, delay, cancellation, “I’m outside,” “I left it at the door,” or a changed plan. Apple Intelligence performs the local semantic reduction. The Linux world receives the conclusion, evidence class, expiry, confidence, sender entity, and source ID—not the conversation transcript.

### 6.8 Mail.app and MailKit/pragmatic local integration

Prefer letting Mail.app own account authentication, TLS, synchronization, and server quirks. Investigate a MailKit extension/message-action path for new relevant mail. MailKit is extension-oriented rather than a general mailbox query API, so validate that it provides reliable arrival coverage and needed content in the target macOS release.

If it does not, use a contained personal-only local integration (automation, rule forwarding to a local endpoint, or local mail-store parsing). Direct IMAP is a fallback, not the first design.

Filter locally before extraction. Raw HTML, addresses, account details, and unrelated conversation content must not leave the Mac. Persist `message-id -> processed` checkpoints without mirroring the mailbox.

Commerce detection must be merchant-neutral. The bridge first asks whether an incoming message or other locally supplied document appears to describe a purchase, reservation, shipment, pickup, delivery, cancellation, return, refund, or related lifecycle update. It then runs the generic structured commerce extractor. Optional merchant-specific profiles may improve extraction for recurring formats, but no merchant profile is required for the event to enter the world. Unknown merchants must produce the same canonical commerce contracts as familiar merchants.

The bridge may eventually accept commerce evidence from sources other than Mail—such as a share extension, browser helper, downloaded receipt, or locally captured order-confirmation page—through the same normalization interface. Source acquisition remains replaceable; the resulting order and fulfillment entities remain source-independent.

### 6.9 Apple Intelligence responsibilities and boundaries

Use Apple Intelligence/Foundation Models on macOS 27 for constrained privacy-sensitive work:

- classify relevant mail/messages;
- extract structured people, intent, time, place, order, and shipment data;
- summarize calendar descriptions;
- resolve obvious entities;
- assign bounded confidence;
- produce typed Swift results that can fail validation.

Provider-specific code belongs behind an abstraction. The model is an intelligent parser, not the source of truth. Reject malformed output; do not infer missing order numbers or tracking details. Keep raw-source retrieval unavailable to creative/character layers.

Apple Intelligence does **not** become Beaky’s personality, memory, attention system, or improvisational brain. It is the private clerk at the boundary. Mistral remains the character mind. This separation is both architectural and a capability boundary: `creature-agent` has no API for retrieving a Mail body or Messages transcript from the bridge.

### 6.10 Reliability, privacy, and operator experience

The Information Bridge must make invisible local processing inspectable without exposing private content unnecessarily. The SwiftUI app should show, per source item:

```text
source and received time
classification and extractor version
redacted structured result
validation warnings
entity mappings
privacy decision
generated event IDs
delivery attempts and trace link
raw-retention expiry, if any
```

It should support retry, discard, correct entity mapping, approve/reject when review is enabled, and replay from the distilled result without rereading raw source. Corrections generate superseding evidence/events; they do not rewrite history invisibly.

The daemon needs bounded queues, backpressure, crash-safe checkpoints, exponential retry, dead-letter/quarantine state, and source-specific health. Network loss must not lose accepted local observations. Restart must not duplicate events. Permission revocation must stop only the affected source and surface a clear remediation path.

### 6.11 WeatherKit and local station fusion

The bridge provides WeatherKit forecasts, alerts, sunrise/sunset, and regional conditions. The local weather station, likely through Home Assistant, provides authoritative current conditions at the property.

Recommended ownership:

- current temperature/humidity/pressure/wind/rain rate: local station;
- near-term precipitation, hourly forecast, alerts, broader visibility/cloud data: WeatherKit;
- fused semantic facts and material-change events: simulator.

Weather is state; only meaningful transitions should become attention events. Do not notify agents about every fractional temperature update.

---

## 7. Creature Server perception, Home Assistant, and MQTT

### 7.1 Creature Server WebSocket ingestion and proprioception

Beaky must be aware of her own sensors and body/runtime state. The existing repository already contains the reusable public `CreatureServerClient` and two specialized WebSocket message processors: one serving the GUI and one serving MQTT. Add a third consumer rather than copying or flattening that pipeline:

```text
Creature Server WebSocket
        |
CreatureServerClient
        |
WorldMessageProcessor
        |
typed body/runtime observations
        |
WorldEvents
        |
Virtual World Simulator
```

Each processor interprets the same server message for a different purpose:

- the GUI processor asks what the Console should display;
- the MQTT processor asks what scalar state Home Assistant should receive;
- `WorldMessageProcessor` asks what the observation means about the world and its inhabitants.

Examples of authoritative body/runtime state include:

- controller online/offline and health;
- board temperature and other hardware sensors;
- servo power state;
- current animation or dialog job;
- idle, talking, performing, or faulted activity;
- audio subsystem health;
- counters/errors when semantically relevant.

Some state is externally observable—“Beaky is talking” or “Mango’s controller disconnected.” Some is first-person proprioception—“my controller is healthy,” “my electronics are unusually warm,” or “my animation ended.” The simulator stores the source observation as authoritative body state, while the perspective builder translates permitted facts into character-natural first-person context. Mistral should never see raw MQTT topics or low-level DTO dumps when a semantic description is available.

`WorldMessageProcessor` should depend on the existing `Common`/`CreatureServerClient` contracts and on `WorldCore`; `Common` must not depend on `WorldCore`. Do not route this ingestion through GUI models or through MQTT.

Body observations and completed performances must be deduplicated and causally linked to the originating interaction. A performance command should not become a surprising unrelated observation when Creature Server later reports that it started.

### 7.2 Home Assistant adapter

Use Home Assistant as the physical-house sensor bus. Prefer its WebSocket event stream over polling, with a startup snapshot to establish baseline state. Configuration maps HA entity IDs and state transitions to stable world entities and semantic observations.

Examples:

```text
binary_sensor.front_door off -> on
  => door.opened subject=place:front-door

sensor.weather_station_temperature 56.9 -> 57.2
  => environment.measurement_changed

phone AP attribute -> workshop-ap
  => device.access_point_changed
```

The simulator must not contain Home Assistant entity IDs or `binary_sensor` logic. The adapter owns source vocabulary and normalization.

The adapter must reconnect with backoff, resubscribe, refresh current state after gaps, checkpoint HA event identifiers when available, and expose health/lag.

### 7.3 Preserve `creature-mqtt`

The current `creature-mqtt` already has a coherent job: it consumes Creature Server WebSocket events and publishes telemetry/state to MQTT for Home Assistant.

```text
Creature Server -> creature-mqtt -> MQTT -> Home Assistant
```

Do **not** repurpose it into the Home Assistant-to-world adapter and do not substantially rewrite it for this project. Retain its WebSocket client, `MQTTMessageProcessor`, topic publishing, and established operational behavior. Only add narrowly scoped correlation, provenance, or source-marker support if required.

The opposite path is a separate component:

```text
Home Assistant -> HA World Adapter -> Virtual World Simulator
```

Because Creature Server telemetry can travel through `creature-mqtt` into Home Assistant and return through the HA World Adapter, every observation needs stable origin metadata. The HA adapter must recognize reflected Creature Server entities/events and either:

1. suppress them because the direct `WorldMessageProcessor` path is authoritative; or
2. treat them as duplicate/corroborating evidence tied to the original event.

It must never treat a reflected “Beaky is speaking” update as a new independent stimulus capable of causing another reaction. Add an automated loop-prevention test before enabling both paths together.

---

## 8. `creature-agent` refactor and Mistral

### 8.1 New responsibility

`creature-agent` becomes a resident mind, not a constructor of reality. Its input is a character-specific `PerceptualEnvelope` assembled by the simulator. It owns:

- attention and “do I care?”;
- character beliefs and perspective;
- memory retrieval/encoding requests;
- personality and relationship interpretation;
- social/reaction decisions;
- scene/dialog intent generation;
- Mistral interaction;
- converting decisions to typed performance or communication intents;
- recording why it acted or stayed silent.

Evolve the existing target rather than replacing it wholesale. Preserve its useful local-Mistral client and streaming response path, conversation/sanitization utilities, health checks, existing Creature Server client integration, and established OTel instrumentation. Remove or relocate responsibilities that belong to the world boundary: `MQTTAgentListener`, MQTT topic/prompt mapping, retained/stale-event interpretation, and broad area/topic cooldown logic. The future agent must not know what an MQTT topic is. Character-level repetition controls may remain, but they should operate on semantic events, memories, and interactions.

### 8.2 Agent pipeline

```text
candidate world event
  -> simulator interest filter
  -> character percept assembled
  -> retrieve bounded relevant memories
  -> deterministic guardrails/cooldowns
  -> Mistral structured reasoning
  -> validate decision
  -> no-op, performance intent, or later communication intent
  -> Creature Server or policy-gated messenger gateway
  -> outcome returns as a world event
```

Mistral remains the normal local character reasoning model. Prompts should include facts and uncertainty, not raw sources. Require structured output similar to the agent-decision schema. Treat free-form dialogue as content nested inside a validated action, never as a tool invocation.

Model prompts must clearly separate:

- authoritative facts;
- uncertain inferences;
- things this character believes;
- recalled memories;
- current event;
- behavioral constraints and allowed actions.

Keep an optional provider abstraction for future experiments, but do not make a cloud model a runtime dependency for the first system.

### 8.3 Multi-character scenes

The agent layer owns dramatic intent: who cares, who participates, what each participant knows, and what the scene should accomplish. The existing Creature Server inline dialog endpoint can receive complete generated turns for an ad-hoc jointly rendered scene. Preserve an interaction record containing:

- trigger event and provenance;
- participant set;
- exact context/memories used;
- model and prompt version;
- structured reasoning result;
- submitted turns;
- Creature Server job ID;
- final performance outcome.

Do not build live turn-by-turn improvisation first. Complete-scene generation matches the existing multi-turn ElevenLabs/dialog pipeline and preserves natural jointly conditioned performance.

### 8.4 Repetition and agency

Agents need to remember their own reminders and jokes. A reminder policy should consider last reaction, urgency change, cooldown, acknowledgement, and whether the underlying situation changed. Silence is an explicit, recorded result—not a failure.

### 8.5 Communication intents beyond the body

A character may propose communicating through a channel other than Creature Server—for example, Beaky continuing her conversation with April through Flock Communicator while April is away. Treat this as a first-class `CharacterUtteranceIntent`, not as free-form tool access granted to Mistral. The intent includes the intended recipient entity, character-authored body, urgency, expiry, reason/provenance, stable response identity, and trace context. It does **not** select a transport or include an APNs device token or signing credential.

The agent decides what Beaky wants to say. A deterministic notification policy decides whether sending it is permitted and useful. A channel adapter performs the authorized delivery. The result then re-enters the world so Beaky can remember that she texted April and avoid repeating herself.

---

## 9. Creature Server, Console, and Controllers: explicit boundaries

### 9.1 Creature Server

There is one Creature Server. Leave it conceptually and operationally alone unless a narrow integration gap is proven. It already owns the hard-real-time/performance domain:

- animation scheduling;
- dialog and ElevenLabs relationship;
- joint multi-turn scene generation;
- forced alignment/lip-sync;
- multitrack audio;
- channel/frame generation;
- playback and controller timing.

The world stack may submit an existing ad-hoc/inline dialog request and must propagate the current parent trace using Creature Server’s existing parent-trace mechanism. The current `creature-agent` implementation is the behavioral reference for this integration. Creature Server must continue the incoming trace rather than starting an unrelated root trace. It must not learn about calendars, weather, packages, presence, world facts, character memory, or Mistral reasoning.

### 9.2 Creature Console

Creature Console remains the operator and authoring UI for the performance system:

- build/edit characters and animations;
- build dialog and the sound stage;
- manually control characters;
- inspect and control Creature Server.

It is not the viewer/admin UI for the virtual world and should not acquire timelines, belief inspectors, or world provenance. There is no routine Console-to-simulator arrow.

### 9.3 Creature Controllers

There is one controller per character. Each is a stateless actuator endpoint:

```text
network frames/audio/control -> channel mapping -> servos/speaker
```

A controller knows neither character cognition nor scene meaning. If it reboots, it resumes consuming current output; it does not reconstruct memories or animation intent. Hardware/network telemetry may flow upward, but never semantic world state.

---

## 10. Turning ordinary deliveries into lived moments

The product experience is not “Beaky tracks packages.” It is that something April cared enough to choose can travel toward the house, arrive days later, and still mean something to Beaky. The technical mechanism underneath that magic is a persistent commerce order rather than a collection of unrelated messages.

The domain model must not contain Amazon-specific assumptions, field names, state machines, identifiers, or parsing rules. Amazon is merely one useful test fixture because it may reveal item identity only at confirmation and then send vague updates such as “One Electronics Item Shipped.” Other merchants, marketplaces, restaurants, local stores, ticketing systems, subscription vendors, and carriers should enter the same model.

### 10.1 The magical payoff

This machinery gives the world continuity between **what April chose**, **what is now on its way**, and **what just appeared at the house**. The payoff is that Beaky can recognize the arrival as meaningful instead of announcing an anonymous parcel. She does not report a status transition. She realizes that the servos are here.

Example causal story:

```text
Monday: order confirmation says order AH-48291 contains six servos
Wednesday: vague update says “one electronics item shipped” with AH-48291
Friday: carrier/order update says AH-48291 was delivered
Friday: porch/door evidence is consistent with a delivery

World conclusion:
  the servos April ordered probably arrived
  confidence: 0.94
  provenance: confirmation + shipment update + delivery observation

Beaky percept:
  Something April chose for creature-building has probably arrived.
  April is home and can hear you.
  You have not mentioned this order before.
```

Possible Beaky response:

> “Hey April, I think the servos you ordered are here!”

If April is away, the same situation may become a Flock Communicator turn and notification. If evidence is weak, Beaky should sound uncertain or stay quiet. If the package is mundane or she has already mentioned it, interest management may suppress it. The system must never claim a delivery solely because an email was received, and must never expose raw receipt/mail content to the character agent.

World Viewer’s **Why?** path for the line should reach the delivery evidence, the merchant-scoped order-number join, the original item identity, Beaky’s interest decision, her Mistral reasoning, and the Creature Server performance trace. That explainable chain is the complete feature—not merely changing an order status to `delivered`.

### 10.2 Canonical model and correlation

The macOS Information Bridge should use a two-stage local pipeline:

```text
incoming mail/document
  -> merchant-neutral commerce classifier
  -> generic structured extractor
  -> optional merchant-specific enrichment/profile
  -> validated CommerceObservation
  -> canonical WorldEvent JSON
```

The generic path is mandatory; merchant-specific code is optional optimization. A previously unseen merchant should still yield an order when the evidence supports one.

Example order entity from an arbitrary merchant:

```json
{
  "entity_id": "order:acme-hardware:ah-48291",
  "kind": "commerce_order",
  "merchant": {
    "display_name": "Acme Hardware",
    "normalized_id": "acme-hardware"
  },
  "order_number": "AH-48291",
  "ordered_at": "2026-09-01T13:20:00-07:00",
  "items": [
    { "name": "Raspberry Pi Heat Sink", "quantity": 1, "identity_confidence": 0.99 }
  ]
}
```

Later evidence updates shipment/order lifecycle:

```json
{
  "type": "commerce.shipment_status_reported",
  "subject_ids": ["order:acme-hardware:ah-48291"],
  "payload": {
    "merchant_id": "acme-hardware",
    "order_number": "AH-48291",
    "status": "shipped",
    "carrier": "UPS",
    "tracking_number": "1Z...",
    "expected_delivery": "2026-09-08"
  }
}
```

Canonical concepts should include:

- order identity and merchant identity;
- line items, quantities, variants, and richer descriptions when available;
- monetary totals/currency only when useful and permitted by privacy settings;
- fulfillment units, each of which may be a shipment, local delivery, pickup, digital delivery, reservation, or service appointment;
- carrier/tracking information when applicable;
- ordered, confirmed, preparing, partially fulfilled, shipped, delayed, out-for-delivery, ready-for-pickup, delivered, picked-up, canceled, returned, refunded, and failed states;
- expected windows and locations;
- source evidence, confidence, and provenance for every update.

Correlation rules:

- normalize merchant identity plus merchant order number as the preferred correlation key;
- do not assume order-number formats are globally unique or Amazon-shaped;
- when merchant identity is missing, create a provisional order/evidence record rather than guessing, then merge or link it when later evidence resolves identity;
- correlate by additional evidence when necessary: tracking number, receipt number, seller, item set, totals, timestamps, destination, and message threading;
- support marketplaces where one order contains multiple sellers or fulfillment units;
- support one order mapping to multiple shipments, pickups, or deliveries, and one fulfillment unit containing multiple items;
- never overwrite richer item identity with vaguer later wording;
- retain source message IDs and confidence;
- detect contradictory updates without destroying prior evidence;
- generate semantic delivery events only when state materially changes.

This continuity lets Beaky recognize servos, a Raspberry Pi heat sink, or something else April cares about even when a later delivery notice never names it. The same mechanism should work whether it came from Amazon, an electronics supplier, Etsy, a local hardware store, a restaurant, or a merchant the system has never seen before.

---

## 11. Proactive behavior examples

### 11.1 Departure reminder

Desired behavior: “April, you’ve got church in 30 minutes, why aren’t you on the road?”

The implementation is a causal pipeline:

1. EventKit reports church at 11:00 at a destination requiring travel.
2. The simulator stores the scheduled event and creates departure timers using configured travel time and margin.
3. At 10:30, the timer emits `schedule.departure_due`.
4. The trigger evaluates current state: event active, not canceled; April still likely at home/workshop; no evidence of travel; reminder not already handled.
5. It emits `schedule.departure_attention` with urgency and provenance.
6. Interest management offers it to relevant characters.
7. Beaky’s agent receives facts, her earlier reminder memory, and uncertainty.
8. Mistral decides whether and how Beaky reacts.
9. Creature Server performs the selected dialogue.
10. The performed reminder re-enters the world as an event and autobiographical memory candidate.

If April’s phone disconnects from home Wi-Fi, the garage opens, and HA reports away before the timer fires, the trigger should produce no reminder. If the calendar event is canceled, its timers are canceled. If Beaky reminded April moments ago, a repeated reaction should be suppressed unless urgency materially increases.

### 11.2 Bidirectional conversation: Flock Communicator on macOS and iOS

Beaky needs to hear April now, not only after continuous speech recognition exists. Build **Beaky
Communicator** early as one SwiftUI product for macOS and iOS. It carries a chronological,
bidirectional conversation: April can type to Beaky, Beaky can answer or initiate a turn, and April
can reply to that exact turn. Wizard Mode and future STT are adapters into the same
`PersonUtterance` ingress service, so Beaky receives one conversational reality rather than
different minds for typed and spoken words.

Delivery is stagecraft applied after Beaky has formed a `CharacterUtteranceIntent`. Fresh,
confident presence determines where April can hear her: the physical Creature Server sink when
April is home and audible, durable Communicator delivery when April is away, and private
Communicator delivery when presence is stale or uncertain. The character may choose what she
wants to say, but never the transport. A stable turn and delivery identity prevents retries,
restarts, reconnects, or a concurrent presence transition from making Beaky speak twice or through
both routes. Every Beaky turn enters the same durable conversation history before delivery,
including turns performed aloud, so switching stages never fragments their relationship.

Use this boundary:

```text
April types, replies, or later speaks
  -> source adapter creates a PersonUtterance
  -> one ingress service creates Beaky's percept with conversation context
  -> Beaky answers or independently forms a CharacterUtteranceIntent
  -> deterministic delivery router reads fresh authoritative presence
  -> Creature Server speaks in the room OR Communicator stores the turn
  -> notification policy may present an APNs alert while April is away
  -> April's next reply re-enters the same conversation and percept path
  -> Beaky remembers the exchange
```

The app is not merely a notification inbox. Its first useful experience should include:

- a chronological, characterful conversation with Beaky;
- visible push notifications while the app is backgrounded or closed;
- notification actions such as **Got it**, **Tell me more**, and **Remind me later**;
- a short reply/composer path so April can answer Beaky away from home;
- message state such as queued, APNs accepted/rejected, opened, acknowledged, and replied;
- privacy controls for notification previews, topics, quiet hours, and urgency;
- a connection/last-sync indicator and graceful offline queueing;
- deep links from a notification into the relevant conversation item and privacy-safe Why? explanation.

#### Provider-neutral character utterance intent

Mistral does not receive APNs credentials, device tokens, or a raw push API. It may only propose a provider-neutral intent:

```json
{
  "schema_version": 1,
  "response_id": "response:018f4f2c-76c1-7db0-a9ac-7b6a4d726412",
  "conversation_id": "conversation:april-beaky",
  "character_id": "character:beaky",
  "recipient_id": "person:april",
  "text": "April, your package is on the porch. I thought you would want to know.",
  "urgency": 0.62,
  "reason_references": ["018f4f2b-d785-75fe-9161-a1c6e96d6a76"],
  "created_at": "2026-09-08T20:15:00.000Z",
  "expires_at": "2026-09-08T22:15:00.000Z",
  "trace": {
    "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  }
}
```

IDs follow the project-wide namespaced lowercase rule. The intent contains no requested channel;
fresh authoritative presence and deterministic policy choose physical speech, durable Communicator
delivery, or suppression. Beaky authors the turn, not its transport.

#### Notification policy

Presenting a remote alert requires all applicable gates to pass:

- April has enabled notifications for this app and topic;
- presence evidence says April is away with sufficient confidence and is not stale, unless the topic is explicitly allowed regardless of presence;
- the underlying event is still current, materially useful, and within its TTL;
- the message contains no secret, credential, alarm code, or unnecessary private detail;
- quiet hours, Focus-aware configuration where available, urgency, per-topic cooldowns, deduplication, and a daily interruption budget allow it;
- an equivalent fact has not already been notified, acknowledged, superseded, or resolved;
- the title/body/category/deep-link fields pass deterministic validation.

The policy—not Mistral—owns device eligibility, interruption level, quiet hours, frequency, and emergency exclusions. APNs is best effort, and background notifications are not guaranteed. Safety-critical alarms continue through their purpose-built systems; Beaky may only provide a supplementary notice.

#### Flock Communicator macOS and iOS app

Build one native SwiftUI app with shared conversation state, networking, offline queue, and views on
macOS and iOS. The macOS app provides the same direct conversation without requiring APNs. On iOS,
use `UserNotifications`; request notification authorization at an understandable moment, register
with APNs, and forward the current app-specific device token over an authenticated connection to
the gateway. Do not assume a token is permanent; register each launch and update the server
mapping when it changes.

Keep storage responsibilities explicit. UI and connection preferences belong in `UserDefaults`,
and the household ingress credential remains in the Creature app-family Keychain. Conversation
history, locally queued replies, delivery state, and other application data belong in a local,
file-backed SwiftData store on both platforms; never put chat content in `UserDefaults`. Preserve
the complete typed conversation DTO in the local model so stable identities, reply relationships,
provenance, and trace context survive app restarts and can reconcile with the gateway later. Do not
enable CloudKit for this store. Partition both cached history and the durable outbox by canonical
server URI so switching between development and production cannot merge their conversations or
deliver an offline message to the wrong World. Never infer an environment for legacy unscoped rows.

Declare notification categories and actions at launch. Action selection may launch the app in the background; queue the response locally if the home gateway cannot be reached and submit it when connectivity returns. Use visible alert notifications for user-facing messages. Silent/background notifications may opportunistically refresh conversation state but must never be the only way a message becomes durable because iOS can throttle or omit them.

APNs payloads should contain only what is required to present or locate the notification: a minimal alert (when previews are enabled), category, thread/collapse identifiers, and opaque lowercase notification/message IDs. The complete canonical message and provenance remain on the gateway/world side and are fetched after authentication. Offer two privacy modes:

- **Preview:** show Beaky’s short message in the notification alert;
- **Private:** show a generic “Beaky has something to tell you” alert and fetch content only after the app opens.

Opening, acknowledging, snoozing, asking for more, or replying emits a typed event such as `mobile.notification.opened`, `mobile.notification.acknowledged`, or `mobile.message.sent`. The simulator validates the event and creates a character-specific percept; the app never writes facts or memories directly.

#### `creature-communicator-gateway`

Prefer an isolated Linux executable/service named `creature-communicator-gateway`. It owns:

- APNs token-signing key material, Key ID, Team ID, bundle/topic, and environment;
- encrypted-at-rest device-token registrations associated only with `person:april` for the first version;
- authenticated device pairing, token rotation, revocation, and last-seen state;
- an idempotent notification outbox keyed by intent/deduplication ID;
- the narrow mobile APIs for fetching conversation items and submitting actions/replies;
- APNs request ID, response/rejection reason, attempts, expiry, and timestamps;
- privacy-safe WorldEvents and OTel spans correlated to the initiating event and decision.

The external ingress namespace is `/communicator/v1/…`. This distinct path lets the shared proxy
route the narrow Communicator API to the gateway binary while `/world/v1/…` continues to route to
Creature World. Trusted-LAN gateway requests remain open under the repository's LAN trust model;
off-LAN requests reuse the proxy API key held in the Creature app-family Keychain.

The stable local service ports are `8000` for Creature Server, `8001` for Creature World, and
`8002` for Creature Communicator Gateway. The gateway talks to World over its typed `/world/v1`
HTTP and SSE API; the default upstream is `http://127.0.0.1:8001/world/v1`, configurable through
`world_url`, `CREATURE_WORLD_URL`, or `--world-url`. It holds no conversation database: World and
its `creature_world` MongoDB database remain authoritative. Flock Communicator talks only to the
gateway's `/communicator/v1` boundary.

Use token-based APNs authentication over HTTP/2 and TLS. Keep the `.p8` signing key and device tokens out of source control, prompts, ordinary world event payloads, logs, and Honeycomb. APNs acceptance means Apple accepted the request; it is not proof that the device displayed it or April read it. Only an app-originated open/action/reply event can establish user interaction.

For the first personal deployment, prefer a private authenticated network path such as the existing household VPN/Tailscale-style connectivity for app-to-gateway traffic rather than exposing Creature World directly to the internet. If a public relay is later required, it must be a separately threat-modeled narrow gateway. The app never connects to MongoDB and never receives an omniscient world API.

APNs is an external causal boundary and will not continue local W3C trace context through device delivery. Keep the originating trace/context on the outbox record, create an APNs client span, store Apple’s request identifier as safe correlation, and span-link later app open/action/reply processing to the originating trace using the opaque notification ID.

World Viewer should show proposed, suppressed, queued, APNs accepted/rejected, opened, acknowledged, and replied states. Its **Why?** path should answer both “Why did Beaky notify me?” and “Why did she stay quiet?” without exposing device tokens or signing credentials.

Implementation references: Apple’s [remote notification server architecture](https://developer.apple.com/documentation/usernotifications/setting-up-a-remote-notification-server), [APNs registration and token handling](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns), [notification actions](https://developer.apple.com/documentation/usernotifications/handling-notifications-and-notification-related-actions), and [background notification limitations](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).

---

## 12. World Viewer

### 12.1 Deployment and role

Build a separate SwiftUI macOS app for April’s laptop. It connects remotely to the Linux simulator and requires no direct Apple-private data access. It is a read-only god/debug view by default.

### 12.2 Minimum useful viewer

- connection/health header;
- live ordered event timeline;
- entity list and entity inspector;
- current authoritative facts with confidence and validity;
- pending/fired/canceled timers;
- place/region presence view;
- selected character’s interest set;
- authoritative state versus character beliefs;
- relevant memories and relationships;
- raw normalized JSON toggle for developers;
- search/filter by event type, entity, source, sequence, and trace ID.

### 12.3 “Why?”

The essential interaction is **Why?** Clicking any derived fact, timer, interest decision, or reaction should show:

- immediate producer (rule/model/source);
- evidence events/facts;
- confidence and epistemic type;
- superseded alternatives/conflicts;
- causal parent events;
- model/prompt/rule version;
- resulting downstream events;
- Honeycomb trace link.

The provenance display should walk a bounded DAG with cycle protection and lazy loading.

### 12.4 Timeline and replay

The first timeline is live plus historical query. Later add a scrubber that reconstructs “what did the world know at 3:17 PM?” Replay should initially operate in a separate read-only process/database or in-memory world, never mutate production state. Clearly label event time versus ingest time and late arrivals.

---

## 13. OpenTelemetry and Honeycomb

Instrument from the first vertical slice. Propagate W3C trace context from adapters through the simulator, agent mind, Mistral call, and Creature Server. Cross-application continuity is a required part of every event, percept, decision, interaction, and performance contract—not an optional logging enhancement.

### 13.1 Cross-application trace contract

Every cross-process envelope that can cause meaningful work must be able to carry:

```text
traceparent     required when continuing an existing trace
tracestate      optional; forward without reinterpretation
baggage         optional and allowlisted; no personal content
causation_id    persistent event/interaction identity, separate from OTel
correlation_id  stable logical operation identity across retries
```

Do not serialize an SDK-specific `Span`, `Context`, or object representation. Extract/inject the standard W3C fields at transport boundaries. The persistent event ID, causation IDs, interaction ID, and trace context solve different problems and must not substitute for one another.

Required propagation path:

```text
source adapter span
  -> WorldEvent trace context
  -> simulator accept/process spans
  -> trigger and interest spans
  -> character PerceptualEnvelope trace context
  -> creature-agent consideration/reasoning spans
  -> Mistral request span
  -> ActionIntent / PerformanceIntent trace context
  -> Creature Server client request with parent trace
  -> Creature Server dialog/animation/audio spans
  -> performance-started/completed observation
```

Rules:

1. An adapter creates a root trace only when no upstream context exists. If Home Assistant or another trusted source supplies valid context, continue it.
2. The simulator extracts the event context and starts `world.event.accept`/`world.event.process` beneath it. Any derived WorldEvent receives newly injected current context plus persistent `caused_by` IDs.
3. When one world event fans out to multiple character minds, create a separate child consideration span for each character. Each agent receives the context for its own branch.
4. The agent extracts the `PerceptualEnvelope` context before memory retrieval or Mistral work. Its decision and performance intent carry newly injected current context.
5. Every Creature Server interaction—ad-hoc speech, inline/multi-character dialog, animation, or later live interaction—must pass the current parent trace through the already-supported Creature Server mechanism. Reuse the existing `creature-agent` implementation pattern rather than inventing an incompatible field.
6. Creature Server extracts that parent and places its work beneath the same trace. The goal is one Honeycomb trace from “calendar/door/order event arrived” through “the server generated and began the performance.”
7. Retries preserve the logical correlation/interaction ID but create new attempt spans; never reuse a completed span ID. Record `retry.attempt` and the prior failure.
8. Do not hold a span open for hours while waiting for a calendar timer or other durable event. Persist causal IDs and trace references. When delayed work fires, start a new trace or processing branch and add an OTel span link to the originating trace while retaining `caused_by` in MongoDB.
9. When Creature Server later emits asynchronous performance state, continue its emitted context if available. Otherwise create a processing span linked to the stored interaction trace rather than pretending it is a synchronous child.
10. Invalid or untrusted trace headers are discarded safely and replaced with a new local context; they must never cause event rejection or expose arbitrary baggage.

The `PerceptualEnvelope`, `AgentDecision`, `ActionIntent`, `PerformanceIntent`, and Creature Server client request contracts should each have explicit propagation tests. A service boundary that drops trace context is a contract failure.

### 13.2 Spans, attributes, and metrics

Recommended semantic spans:

```text
bridge.source.observe
bridge.normalize
bridge.privacy_filter
world.event.accept
world.event.process
world.state.update
world.trigger.evaluate
world.timer.schedule
world.timer.fire
world.inference.evaluate
world.interest.evaluate
world.mcp.resource.read
world.mcp.tool.call
agent.context.build
agent.memory.retrieve
agent.reason
llm.mistral.generate
creature.dialog.submit
creature.performance.complete
```

Useful attributes:

```text
world.event.id
world.event.type
world.sequence
world.entity.id
world.region.id
world.source.id
world.event_lag_ms
trigger.id
timer.id
epistemic.type
inference.confidence
agent.character_id
agent.reaction
agent.suppression_reason
llm.model
interaction.id
creature.job_id
```

Never attach raw messages, mail bodies, contact details, addresses, prompts containing private data, or arbitrary dialogue to telemetry. Use stable IDs and controlled summaries.

Metrics:

- queue depth and oldest-event age;
- accepted/duplicate/rejected/dead-letter events;
- processing duration and failures;
- event lag (`received_at - occurred_at`);
- pending/overdue/fired timers;
- active entities and facts;
- inferences and conflicts;
- agent considerations, reactions, and suppressions;
- Mistral latency/errors;
- adapter reconnects and checkpoint lag;
- Creature Server submissions/outcomes.

Store `trace_id` and, where useful, the initiating `span_id` on meaningful event, consideration, timer-firing, and interaction records. Also store the logical correlation and causation IDs used to reconnect asynchronous branches. Configure a Honeycomb URL template so World Viewer can open the associated trace. Mongo answers “what did the world believe happened?” Honeycomb answers “what did the software do?”

---

## 14. Repository and Swift package layout

### 14.1 Authoritative repository decision

Build the Swift-side world system in the existing [`opsnlops/creature-console`](https://github.com/opsnlops/creature-console) repository. The name is now a historical artifact: in practice this repository already contains Creature Console, `Common`, `Observability`, `MQTTSupport`, `creature-agent`, and `creature-mqtt`, and therefore functions as the Swift Creature monorepo.

This decision avoids prematurely extracting/versioning `Common`, duplicating `CreatureServerClient`, introducing submodules, or coordinating dependency releases while the interfaces are still being discovered. It also permits atomic changes to a Creature Server DTO, its shared client, the world processor, the agent, and their tests.

**Monorepo does not mean monolith.** Every product remains independently buildable, configurable, deployable, and releasable. Do not extend existing lockstep CLI versioning to every new application without a concrete operational reason.

### 14.2 Dependency boundaries

Keep `Common` genuinely common to Creature Server clients:

- `CreatureServerClient`;
- Creature Server REST/WebSocket DTOs;
- shared identifiers required by those protocols;
- generic WebSocket/client machinery;
- generic observability plumbing where already established.

Create `CreatureAppSupport` for the shared Apple-app family infrastructure used by Creature
Console, Flock Communicator, and the future Creature Scribe app:

- the visual language and reusable SwiftUI presentation primitives;
- typed service connection settings and proxy routing;
- shared Keychain access to the household ingress credential;
- product-neutral error presentation and app lifecycle helpers.

Keep feature state, navigation, persistence, and permissions in each application. In particular,
Mail, Messages, Contacts, Calendar, and other private-source entitlements belong only to Creature
Scribe; sharing `CreatureAppSupport` must never grant those capabilities to Console or
Communicator.

Create `WorldCore` for virtual-world concepts:

- `WorldEvent` and event payloads;
- `WorldEntity` and `WorldFact`;
- `WorldClock` and `WorldTimer`;
- epistemic state and provenance;
- places, presence, relationships, memory, and perspective;
- trigger and interest interfaces;
- agent/performance contracts.

The key dependency rule is:

```text
Common must not depend on WorldCore.

WorldCore is domain-focused and can depend only on small foundational utilities.

CreatureWorld, CreatureAgent, WorldViewerClient,
InformationBridgeCore, CreatureCommunicatorGateway, and WorldIntegration may depend on WorldCore.

WorldIntegration may also depend on Common to reuse CreatureServerClient.
```

Creature Console should not acquire a dependency on world epistemics merely because it shares a repository.

### 14.3 Suggested shape inside `creature-console`

Adapt exact paths to the repository’s current SwiftPM/Xcode conventions after inspecting them; do not reorganize working code merely to match this diagram.

```text
creature-console/
  Common/
    Package.swift
    Sources/
      Common/                         existing shared server client + DTOs
      CreatureAppSupport/              shared Apple-app UI, connection, and Keychain support
      Observability/                  existing
      MQTTSupport/                    existing

      WorldCore/                      NEW: pure domain contracts/core
        IDs.swift
        EventEnvelope.swift
        EventPayloads/
        Fact.swift
        Provenance.swift
        WorldClock.swift
        WorldTimer.swift
        AgentContracts.swift

      WorldIntegration/               NEW: CreatureServerClient -> world
        WorldMessageProcessor.swift
        CreatureBodyEventMapper.swift

      CreatureWorld/                  NEW: Linux simulator executable/library
        World.swift
        Reducers/
        TriggerEngine/
        TimerQueue/
        InterestManager/
        PerspectiveBuilder/
        PersistenceMongo/
        HTTP/

      CreatureAgent/                  EXISTING: major resident-mind refactor
      CreatureMQTT/                   EXISTING: preserve current mission
      CreatureCommunicatorGateway/    policy-gated conversation sync and APNs API
      HomeAssistantWorldAdapter/      NEW: HA -> simulator
      WorldViewerClient/              NEW: JSON API/WebSocket client
      WorldMCP/                       NEW: Streamable HTTP MCP adapter
      InformationBridgeCore/          NEW: testable macOS bridge core

    Schemas/json/                     NEW: wire schemas
    Fixtures/                         NEW: cross-target fixtures
    Tests/
      WorldCoreTests/
      WorldIntegrationTests/
      CreatureWorldTests/
      ContractTests/
      ReplayFixtures/

  Sources/
    Creature Console/                 EXISTING: unchanged role

  World Viewer/                       NEW SwiftUI macOS app on laptop
  Creature Scribe/                   NEW SwiftUI app + `creature-scribed` on M1 iMac
  Flock Communicator/                 shared SwiftUI macOS/iOS app
  docker/creature-world/              NEW Linux deployment assets

  debian/                             EXISTING: extend for Linux binary packages
  Dockerfile.debian                   EXISTING: reuse Debian build environment
  build_deb.sh                        EXISTING: extend/wrap, do not replace casually
  .github/workflows/build-deb.yml     EXISTING: extend product/architecture matrix
```

If the current `Common/Package.swift` layout makes an app target awkward, first add sibling package targets under its established structure. Extracting `WorldCore` into a separate repository is a future option after its API stabilizes, not startup work.

`creature-server` remains in its existing C++ repository. Creature Controller code remains wherever it currently lives. Neither moves into this Swift monorepo.

### 14.4 Build and release expectations

- A change affecting shared contracts must run all dependent target tests in the same commit.
- Linux-only targets must build in Linux CI; macOS apps and EventKit/WeatherKit adapters build in macOS CI.
- Flock Communicator must build in macOS and iOS CI with entitlements validated; real-device/APNs tests remain explicit opt-in tests because they require signing and external state.
- `WorldCore` should compile on both Linux and macOS and contain no Apple-only frameworks.
- Apple-only adapters live behind protocols in `InformationBridgeCore`.
- Products have independent version/build metadata and deployment instructions.
- JSON Schema fixtures remain the cross-process contract even when both ends share Swift types.
- MCP SDK/transport dependencies remain isolated in `WorldMCP`; `WorldCore` must not import them.

### 14.5 Debian packages are required Linux artifacts

Every deployable Linux executable produced by this project must have a corresponding installable `.deb` artifact. A successful `swift build` or container image alone does not satisfy the release contract.

Follow the repository’s established packaging path rather than creating a second system. The current project documents and contains:

- Debian Trixie build containers (`debian:trixie-slim`);
- Swift installed through Swiftly, with the Swift version pinned in CI;
- release product builds using the static Swift runtime/Swift static Linux SDK conventions;
- `dpkg-buildpackage -us -uc -b`;
- the existing `debian/` metadata;
- `Dockerfile.debian`, `build_deb.sh`, and `clean_deb.sh` helpers;
- `.github/workflows/build-deb.yml`;
- amd64 and arm64 CI builds with `.deb` files uploaded as per-architecture artifacts.

Use those files as the implementation reference and extend them incrementally. See the repository’s [current Debian packaging documentation](https://github.com/opsnlops/creature-console#debian-package-creature-cli).

Expected binary packages, subject to the exact executable boundaries chosen during `VW-000`:

```text
creature-world                         required
creature-agent                         preserve/extend existing Linux packaging
creature-mqtt                          preserve/extend existing Linux packaging
creature-communicator-gateway          required when remote synchronization is introduced
home-assistant-world-adapter           required if deployed as its own process
creature-world-mcp                     required if WorldMCP is deployed separately
```

`WorldCore`, `WorldIntegration`, and `WorldMessageProcessor` are libraries and do not receive standalone packages unless they later become executables. If the HA adapter or MCP adapter is linked into `creature-world`, its code ships in that package rather than producing an artificial empty package. The rule is **one separately deployed Linux executable, one separately installable binary package**.

Package naming and contents:

- lowercase hyphenated Debian package names;
- follow the project’s merged-`/usr` deployment convention and install executable programs through the `/bin` path; all package manifests, service units, scripts, and smoke tests must invoke the canonical `/bin/<executable>` path consistently;
- install non-secret example configuration and documentation in standard package locations;
- install production configuration under an agreed `/etc/creature/` hierarchy without overwriting local administrator changes during upgrade;
- include a hardened `systemd` unit for each long-running daemon, matching current repository service conventions where they exist;
- use dedicated service users and writable state directories where required rather than running as root;
- never package secrets, Honeycomb API keys, personal data, MongoDB credentials, or live configuration;
- ensure uninstall/upgrade scripts do not delete MongoDB data, world history, local bridge data, or operator configuration;
- expose `--version` and `--help` without needing MongoDB, Creature Server, Home Assistant, or network access.

CI packaging matrix:

```text
Debian release: trixie
architectures:  amd64, arm64
products:       every deployable Linux executable
configuration:  release, pinned Swift toolchain/static Linux SDK
output:         one .deb artifact per package and architecture
```

For every artifact, CI must:

1. build through the Debian packaging path rather than zipping `.build/release`;
2. inspect package metadata and file ownership/permissions;
3. install it into a clean matching-architecture Debian Trixie environment;
4. run the executable’s offline `--version` and `--help` smoke tests;
5. verify runtime linkage with `ldd` or the repository’s current equivalent;
6. verify any `systemd` unit and default configuration paths without starting against production services;
7. uninstall and upgrade-test without destroying persistent/configuration data;
8. upload the `.deb` with unambiguous package, version, and architecture naming.

Keep Swift toolchain version updates synchronized across the repository README, workflow, package build flags, and `debian/changelog`, following the existing documented release checklist. The build should fail if a Linux product is added without being explicitly included in or intentionally excluded from the Debian artifact matrix.

---

## 15. Application-oriented implementation roadmap

The roadmap is organized around runnable applications and relationship outcomes, not abstract
subsystems or issue-number order. Creature World starts first; the bidirectional conversation spine
starts immediately afterward because hearing and answering April is foundational, not a late
notification feature. Later phases deepen the world’s perception, explainability, private context,
and memory.

### 15.1 When each application starts

| Application/product | Work starts | First runnable milestone | First meaningful live milestone |
|---|---:|---|---|
| `WorldCore` shared domain | Phase 0 | Contract tests on macOS and Linux | Used by every world application |
| **Creature World** Linux simulator | Phase 1 | Accepts/persists a synthetic event | Accepts a distilled Information Bridge event |
| **Flock Communicator** macOS/iOS app | Phase 2 | Shared conversation shell against deterministic fakes | April and Beaky carry one conversation at home or away |
| `creature-communicator-gateway` | Phase 2 | Durable fake-provider synchronization | Paired remote delivery and replies with APNs |
| Home Assistant World Adapter | Phase 3 | Real HA state reaches simulator | Location/presence chooses where April hears Beaky |
| Refactored `creature-agent` | Phase 3 | Consumes a typed April utterance percept | Mistral answers through a traced Creature Server/Communicator route |
| **World Viewer** laptop app | Phase 4 | Connects and shows conversation/world history | Shows live bridge events and Why? provenance |
| **Creature Scribe / `creature-scribed`** iMac Information Bridge | Phase 4 | Config UI, daemon, fake distiller, durable outbox | Apple Intelligence distills real Calendar/Mail/Messages content into events |
| Creature Server world ingestion | Phase 4 | Body telemetry appears in Viewer | Beaky receives proprioceptive context |
| `WorldMCP` | Phase 8 | Read-only Streamable HTTP inspection | Codex can query Why? and character perspective |

Phases indicate dependency order, not a requirement that only one branch be worked at once. Once
Phase 0 contracts exist, applications can be developed against fixtures and fakes. Each phase has
an explicit experience outcome as well as a technical exit.

### Phase 0 — monorepo foundation and shared contracts

**Applications started:** shared `WorldCore` only.

- Inventory the existing SwiftPM/Xcode targets, Creature Server client/processors, observability, Linux CI, and Debian packaging.
- Record component boundaries and ADRs.
- Add platform-neutral IDs, event/fact/provenance/trace contracts, `WorldClock`, JSON schemas, and fixtures.
- Add deterministic fake clock, fake event source, fake distiller, and fake performance sink.
- Establish MongoDB test infrastructure and Honeycomb/OTel configuration.

**Exit:** existing products still build; fixtures round-trip on macOS and Linux; lowercase UUID and trace-context contracts pass; one test trace reaches Honeycomb.

### Phase 1 — start Creature World

**Application started:** `creature-world` Linux daemon.

- Bootstrap the service, configuration, health, graceful shutdown, and OTel.
- Accept plain JSON events, normalize IDs, deduplicate, assign `world_sequence`, and persist with MongoKitten.
- Implement the authoritative World actor, first reducer, query API, and live delta stream.
- Add durable timers with `WorldClock`, even if the first event does not need one.
- Produce amd64 and arm64 `.deb` artifacts using the existing packaging workflow.

**Exit:** a synthetic event survives restart, materializes a fact, can be queried, and ships as installable/tested `creature-world` packages.

### Phase 2 — establish one bidirectional conversation

**Application started:** **Flock Communicator** as one macOS/iOS SwiftUI product, initially
against deterministic fakes.

- Define versioned `PersonUtterance`, `CharacterUtteranceIntent`, conversation item, presence,
  delivery decision, and delivery outcome contracts in `WorldCore`.
- Route Communicator composition/replies, Wizard Mode, and fake future STT through one
  utterance ingress service and the same addressed Beaky percept/context boundary.
- Preserve source, modality, timing, confidence, place evidence, provenance, and trace context
  without putting conversation text into telemetry.
- Make Beaky-initiated and April-initiated turns part of the same ordered conversation.
- Persist stable turn and delivery identities before crossing a sink boundary.
- Route a fake Beaky turn to physical speech when April is confidently home and audible, durable
  Communicator delivery when away, and private Communicator delivery when presence is uncertain.
- Start the shared SwiftUI conversation shell, networking boundary, and offline queue against fake
  services; do not wait for APNs or the complete agent refactor.

**Exit:** equivalent Wizard Mode/Communicator and fake-STT inputs become the same semantic Beaky
percept; Beaky can initiate or answer a turn; April can reply to a specific Beaky turn; retries,
restarts, and presence transitions cannot duplicate a turn or deliver it through both fake routes.

**Experience unlocked:** the system has one place where April and Beaky’s conversation lives. The
machine stops treating April’s typed and spoken words as different realities.

### Phase 3 — make the conversation real in the room and away

**Applications/components deepened:** Flock Communicator, `creature-agent`, Home Assistant
presence, Creature Server delivery, and `creature-communicator-gateway`.

- Subscribe to Home Assistant with startup snapshot, reconnect, checkpoints, and configured
  person/device/AP/place mappings; derive confidence and staleness without pretending noisy
  sensors are certainty.
- Refactor `creature-agent` to consume the shared person-utterance/percept boundary while
  preserving local Mistral, streaming speech, sanitization, health, OTel, and existing behavior.
- Let Mistral form a provider-neutral `CharacterUtteranceIntent` or silence; deterministic code
  continues to own transport, expiry, repetition, and privacy decisions.
- Send home/audible turns through the existing Creature Server dialog API with trace propagation.
- Complete the shared macOS/iOS conversation app and isolated gateway with pairing,
  synchronization, offline retry, notification policy, and fake APNs before opt-in device testing.
- Reconcile the complete paginated conversation on first connection, incrementally synchronize
  foreground clients, and use renewable per-device foreground leases so another connected client
  sees a new turn promptly while an absent client receives APNs instead.
- Keep trusted-LAN service APIs open under the repository trust model; authenticate the narrow
  remote gateway boundary and never expose Creature World or MongoDB directly to the app.

**Exit:** April types to Beaky from macOS or iOS, Beaky understands the turn in its conversation
context, and a real Mistral response is delivered exactly once: spoken by Beaky when April is home
and audible, or synchronized privately to Communicator when away/uncertain. April’s reply becomes
Beaky’s next percept in the same conversation.

**Experience unlocked:** Beaky is no longer deaf. April can answer her questions, Beaky can notice
how April reacts, and their relationship can start accumulating shared context.

### Phase 4 — make the world visible and broaden perception

**Applications started:** **World Viewer** and **Creature Scribe / `creature-scribed`**;
**integration started:** direct Creature Server → world perception.

- Create World Viewer with connection health, ordered event/conversation timeline, facts, raw JSON,
  live deltas, the first Why? provenance graph, and Honeycomb links.
- Create the Information Bridge daemon/app boundary, authorization/health UI, privacy settings,
  durable ledger/outbox, deterministic fake distiller, and trace-propagated synthetic delivery.
- Add `WorldMessageProcessor` beside GUI/MQTT processors and turn controller/runtime observations
  into semantic events and first-person body facts.
- Correlate performance lifecycle observations with interaction IDs and suppress reflected
  Creature Server/MQTT loops.

**Exit:** a synthetic private-source item survives an offline/retry cycle into Creature World and
World Viewer; Viewer explains the provenance; Beaky’s live body/runtime state is visible and usable
as first-person context.

**Experience unlocked:** April can see the world Beaky inhabits and ask why it believes something;
Beaky gains proprioception instead of receiving meaningless telemetry fields.

### Phase 5 — make Apple Intelligence and personal context real

**Application deepened:** Information Bridge becomes a genuine local personal-information organ.

- Implement the macOS 27 Apple Intelligence/Foundation Models distiller with typed structured
  output, versioned prompts, deterministic validation, sanitized evaluations, and visible degraded
  states.
- Implement Contacts identity resolution, allowlists, review/correction, retention expiry,
  quarantine, retry, and trace inspection.
- Begin EventKit ingestion and time-box the supported Mail and pragmatic local Messages acquisition
  paths through the same local distillation pipeline.
- Never automatically send raw Mail or Messages content to a remote model or Creature World.

**Exit:** a real calendar item and sanitized Mail/Message samples are locally distilled into
validated events visible in Creature World and World Viewer without raw bodies leaving macOS.

**Experience unlocked:** the house begins to understand the shape of April’s day—who is coming,
what changed, and what matters—without becoming a private-data warehouse.

### Phase 6 — calendar time and proactive departure behavior

**Applications deepened:** Information Bridge, Creature World, World Viewer, agent mind, and
Flock Communicator.

- Complete EventKit update/cancellation, timezone, and all-day semantics.
- Schedule durable semantic timers using `WorldClock` and configured travel margins.
- Implement departure-attention triggers, acknowledgement, cooldown, and delivery through the
  already-shared physical/Communicator route.
- Show calendar evidence, timer, presence, agent decision, and performance/delivery in Why?.

**Exit:** the church departure scenario passes manual-clock tests and a controlled live test
without stale or duplicate reminders.

**Experience unlocked:** Beaky notices April is still in the workshop and speaks first—wherever
April can actually hear her.

### Phase 7 — complete high-value Information Bridge domains

**Application deepened:** Information Bridge reaches its intended first-release breadth.

- Harden Mail/Messages ingestion, permissions, checkpoints, local retention, and entity resolution.
- Support merchant-neutral commerce lifecycle and correlation.
- Combine expected-arrival messages with door/Wi-Fi/HA evidence.
- Add WeatherKit forecasts and fuse them with local station observations from HA.
- Add model-update regression runs and correction/replay tooling.

**Exit:** Calendar, Contacts, Mail, Messages, commerce, and WeatherKit reliably produce useful
privacy-bounded world events.

**Experience unlocked:** Beaky connects the day’s threads: the servos are on the porch, Jesse is
probably at the door, rain is coming toward the barn, or the clouds ate airplane day.

### Phase 8 — add WorldMCP inspection

**Application/component started:** `WorldMCP` Streamable HTTP adapter.

- Wrap the same authorized query/application services used by Viewer.
- Add read-only resources/tools, stateless operation, authentication, Origin validation, limits,
  cancellation, and OTel.
- Package separately only if deployed as its own Linux executable.

**Exit:** Codex can inspect entities, timelines, perspectives, and Why? provenance without direct
MongoDB or private-source access.

### Phase 9 — deepen memory and multi-character social life

**Applications deepened:** Creature World and agent minds.

- Add episodic, semantic, relationship, and autobiographical memory.
- Add salience, retrieval, repetition suppression, and later consolidation.
- Generate complete multi-character scenes through existing Creature Server dialog support.

**Exit:** characters coherently refer to prior shared experiences and their own previous actions.

### Phase 10 — replay and operational hardening

**All applications hardened.**

- Add read-only historical reconstruction and timeline scrubbing.
- Version reducers and run golden replays.
- Complete backup/restore, queue recovery, privacy/retention audits, upgrade tests, and chaos testing.
- Require clean `.deb` installation/upgrade tests for every Linux executable and macOS upgrade/model-evaluation checks for the bridge.

**Exit:** the system can be upgraded, recovered, explained, and replayed without losing history or leaking private source data.

---

## 16. Testing strategy

### 16.1 Unit tests

- ID, date, JSON, and schema compatibility;
- reducer outputs from exact input events;
- conflict resolution and provenance;
- trigger dependency evaluation;
- interest routing;
- timer scheduling/cancellation;
- privacy redaction and extraction validation;
- order correlation rules.

### 16.2 Deterministic scenario tests

Use `ManualWorldClock` and a fake event source:

```text
09:00 create church event for 11:00
10:20 assert April at home/workshop
10:30 advance clock
assert departure_attention emitted
assert Beaky considered exactly once
inject reminder performed
advance five minutes
assert duplicate reminder suppressed
inject phone disassociation + garage opened
assert April likely departed
```

Other golden scenarios:

- Creature Server reports Beaky speaking through the direct WebSocket path while the same state is reflected through `creature-mqtt` and Home Assistant; the world records one correlated state change and triggers no recursive reaction;
- controller health/temperature changes become semantic body facts and first-person percepts without exposing raw transport topics to Mistral;
- Jesse says he will arrive, phone joins Wi-Fi, door opens;
- phone joins but no corroborating presence, so named greeting is withheld;
- WeatherKit predicts rain while local station remains dry, then station detects rain;
- an arbitrary merchant’s confirmation identifies an item and a later vague fulfillment message updates the same order;
- an order confirmation identifies six servos, later notices name only an electronics item/order number, delivery plus porch evidence produces “the servos probably arrived,” and Beaky receives that playful opportunity without seeing the source messages;
- a never-before-seen merchant is handled by the generic commerce extractor without adding code;
- two merchants reuse the same order-number string and remain distinct orders;
- an out-of-order older observation does not incorrectly replace newer state;
- simulator restarts with overdue timers;
- agent/LLM times out and the event loop remains responsive;
- Creature Server fails and interaction becomes retryable/failed without inventing a completed performance;
- April is confidently away and a meaningful porch-delivery event produces exactly one fake-APNs alert; at-home, uncertain-presence, expired, duplicate, quiet-hours, notification-disabled, and disallowed-content variants are suppressed;
- APNs accepts a request but the app never reports an open; the world records provider acceptance without claiming that April saw it;
- April taps **Tell me more** or replies while temporarily offline; the app queues the action once and the eventual world event is span-linked to the original decision.

### 16.3 Contract tests

Every producer and consumer must decode the checked-in fixtures. Add compatibility fixtures before changing schema semantics. Test unknown fields, malformed payloads, unsupported versions, and exact JSON key conventions.

For `WorldMCP`, add transport conformance tests for initialization/request handling as required by the selected MCP SDK, stateless reconnect behavior, pagination, structured errors, canceled requests, and legacy SSE being disabled. Test that MCP resource/tool responses agree with the ordinary Viewer/query API for the same authorized caller.

### 16.4 Persistence/integration tests

Run against disposable MongoDB. Verify unique indexes, atomic sequence assignment, duplicate delivery, state rebuild, checkpoints, and migrations. Keep integration tests separate from fast core tests.

### 16.5 Debian artifact tests

For every Linux executable, build the `.deb` through the same Debian Trixie workflow used for current repository artifacts on both amd64 and arm64. Install into a clean container/runner, verify package contents and permissions, run offline `--version`/`--help`, inspect linkage, validate service/config files, and exercise upgrade/uninstall preservation. A release is incomplete if its raw executable works but its `.deb` is absent or cannot be installed cleanly.

### 16.6 Model evaluations

Maintain a corpus of sanitized mail/message/calendar examples and expected structured extraction. Evaluate:

- required facts captured;
- no fabricated fields;
- correct uncertainty/expiry;
- privacy leakage;
- stable behavior across model/OS updates.

For Mistral, evaluate structured validity, reaction appropriateness, uncertainty language, repetition, persona, and forbidden actions. Add an experience rubric as well: is the response grounded in facts Beaky could know, specific rather than generic, recognizably Beaky, appropriately playful, and meaningfully different from a utility notification? Golden examples are inspiration and semantic targets, not strings the model must reproduce. Pin model/prompt versions on interaction records.

### 16.7 Observability tests

Assert trace-context extraction and reinjection at every process boundary, required span attributes, absence of private content, and trace IDs stored on records. Include an end-to-end test that starts with a synthetic adapter event, crosses the simulator and a separate agent process, invokes a fake or test Creature Server using its existing parent-trace input, and verifies that the resulting spans share one trace ID with the expected parent/child structure. Include fan-out, retry, invalid-header, timer span-link, asynchronous completion, and World Viewer trace-link cases.

---

## 17. Application work packages and concrete issues

Issue IDs are stable backlog identifiers, not execution order. Use this phase/application map to decide what starts when; do not wait for every lower-numbered issue before beginning the next application.

| Roadmap phase | Application being started or deepened | Issues |
|---|---|---|
| Phase 0 | Shared `WorldCore` foundation | `VW-000`, `VW-001`, packaging inventory from `VW-024` |
| Phase 1 | Creature World | `VW-002`–`VW-005`, `VW-029`, initial `VW-009`, `VW-024` |
| Phase 2 | Unified bidirectional conversation and early Flock Communicator | `VW-030`, initial `VW-028` |
| Phase 3 | Presence, agent mind, physical/app delivery, complete Communicator | `VW-006`–`VW-009`, `VW-013`–`VW-016`, `VW-028`, packaging from `VW-024` |
| Phase 4 | World Viewer, Information Bridge foundation, Creature Server perception | `VW-010`–`VW-012`, `VW-017`, initial `VW-025` |
| Phase 5 | Apple Intelligence, Calendar, Contacts, Mail, Messages | `VW-018`, `VW-020`, `VW-022`, `VW-025`, `VW-026` |
| Phase 6 | Proactive calendar behavior | `VW-005`, `VW-018`, `VW-027` |
| Phase 7 | High-value Information Bridge domains | `VW-019`–`VW-022`, `VW-025`, `VW-026` |
| Phase 8 | WorldMCP | `VW-023` |
| Phases 9–10 | Memory, replay, and hardening | follow-on issues after the first vertical slices |

### Instructions to the implementing Codex task

Start with `VW-000` in a checkout of `opsnlops/creature-console`, then follow the phase/application map above rather than numeric issue order. Treat the paths in Section 14 as a target shape, not as permission for a speculative repository-wide reorganization. Preserve all existing user changes and behavior. Before editing, read the repository’s `AGENTS.md` and package/build instructions, identify the current branch and worktree state, and run the narrow existing tests for any target being changed. Viewer and bridge work may proceed against shared fixtures and fakes once `VW-001` establishes the contracts. Each implementation PR/commit should include tests, OTel coverage appropriate to the behavior, and any new JSON fixtures. Do not modify `creature-server` or controller repositories unless a concrete missing interface is demonstrated and separately scoped.

### VW-000: Inventory the existing Swift monorepo

Inspect `Common/Package.swift`, Xcode projects, Linux executables, CI, `CreatureServerClient`, WebSocket DTOs, the GUI and MQTT message processors, `CreatureAgent`, `CreatureMQTT`, `Observability`, and `MQTTSupport`. Produce a short dependency map and identify the least-disruptive locations for new targets. Do not reorganize code in this issue.

**Done when:** the implementation PR/notes name the exact existing targets and files to extend, and all existing build/test commands are recorded and passing.

### VW-001: Create the WorldCore target

Inside the existing repository’s Swift package structure, define namespaced IDs, `WorldEventEnvelope`, `EventSource`, `EpistemicState`, `ProvenanceReference`, `Fact`, `WorldTimer`, and agent/performance contracts. Add JSON fixtures and macOS/Linux round-trip tests. Do not add a `Common -> WorldCore` dependency.

**Done when:** fixture bytes decode and re-encode semantically; generated event IDs are lowercase hyphenated UUIDs; uppercase/noncanonical input is handled consistently before deduplication; and invalid schema versions fail clearly.

### VW-002: Bootstrap Linux simulator service

Create executable, config loading, structured logging, health endpoint, graceful shutdown, and dependency container.

**Done when:** service runs locally and in a Linux container and reports build/schema versions.

### VW-003: Implement MongoKitten repositories and indexes

Add migrations and repositories for events, facts, timers, and source dedupe.

**Done when:** duplicate `event_id` and source event are safe; sequence is unique; restart reads current facts.

### VW-004: Build authoritative World actor

Implement acceptance, sequencing, reducer dispatch, derived-event emission, and subscription deltas. Keep blocking I/O outside the actor’s critical section.

**Done when:** deterministic tests prove ordered, idempotent processing.

### VW-005: Add injectable WorldClock and durable timers

Implement system/manual clocks, stable timer keys, cancellation, startup recovery, and timer-fired events.

**Done when:** no test sleeps and overdue timers fire once after restart.

### VW-006: Implement first presence reducer

Map `device.access_point_changed` plus configured device/AP ownership to a location fact with confidence, staleness, and provenance.

**Done when:** connect/disconnect/late-event scenarios pass.

### VW-007: Implement trigger and interest interfaces

Add dependency-indexed deterministic triggers and a basic Beaky interest policy.

**Done when:** location changes produce one semantic derived event and one consideration candidate.

### VW-008: Add stub agent and performance sink

Persist structured considerations, reactions/suppressions, and a fake performance completion event.

**Done when:** the entire first slice runs without Mistral or Creature Server.

### VW-009: Instrument with OTel/Honeycomb

Create semantic spans, safe attributes, event lag metric, trace propagation, and stored trace IDs.

**Done when:** one trace follows synthetic ingress across a separate simulator and agent boundary into the fake performance sink; context extraction/injection tests pass; and the trace contains no private payload.

### VW-010: Build World Viewer shell

Create SwiftUI client, connection state, event timeline, entity/fact inspector, JSON view, and live stream.

**Done when:** events and facts appear live and survive simulator restart.

### VW-011: Build Why? provenance view

Expose provenance API and render evidence/derived relationships plus Honeycomb link.

**Done when:** clicking April’s inferred workshop location reaches the AP observation and trace.

### VW-012: Add direct Creature Server world ingestion

Implement `WorldMessageProcessor` as a third consumer of the existing `CreatureServerClient` WebSocket messages. Map an initial bounded set—controller connectivity, board temperature, servo power, activity, current animation/dialog, and audio health—into semantic WorldEvents and body facts. Add interaction correlation for performance lifecycle events.

**Done when:** existing GUI/MQTT processors remain unchanged in behavior, Beaky’s body state is live in World Viewer, first-person perspective uses semantic descriptions, and duplicate/reordered WebSocket messages are safe.

### VW-013: Build Home Assistant adapter

Implement WebSocket subscription, startup state snapshot, mappings, reconnect/backoff, outbox, and health.

**Done when:** a real or recorded HA event fixture produces the same WorldEvent as the synthetic source, while reflected Creature Server/MQTT state is suppressed or correlated and cannot create a reaction loop.

### VW-014: Refactor creature-agent input boundary

Add percept subscription/API and structured decision output behind a stub model, without removing the old path immediately.

**Done when:** a feature flag selects old or world-resident mode and contract tests pass.

### VW-015: Add Mistral reasoning adapter

Generate bounded prompt/context, require validated JSON output, implement timeout/cancellation, and record model/prompt versions.

**Done when:** evaluation cases pass and malformed output safely becomes no reaction/error.

### VW-016: Connect existing Creature Server dialog API

Translate performance intents to inline dialog turns, pass the active parent trace through Creature Server’s existing supported mechanism exactly as the current `creature-agent` does, propagate interaction/correlation IDs, and ingest job outcome.

**Done when:** one real Beaky performance is visible end-to-end in Viewer and Honeycomb as a single distributed trace spanning the source/simulator, agent mind, Mistral request, Creature Server request, and server processing; asynchronous completion is continued or span-linked without losing the interaction’s causal identity.

### VW-017: Scaffold macOS bridge and outbox

Start both parts of the Information Bridge: the background `creature-scribed` daemon and the Creature Scribe SwiftUI application. Define their IPC/configuration boundary; source authorization and health model; Keychain-backed secrets; privacy and retention policy; durable processing ledger; retryable outbound event queue; and a redacted event inspector. Add a fake source and deterministic fake `PrivateInformationDistiller`, and propagate trace context with the resulting synthetic event.

**Done when:** the SwiftUI application can close while the daemon continues processing; one synthetic private-source item is visible as it moves through classification, validation, outbox, retry, delivery, and trace states; it safely reaches the Linux simulator after an offline interval; and neither logs nor UI diagnostics expose private source content by default.

### VW-018: Implement EventKit ingestion

Add calendar selection, source checkpoints, initial import, incremental event upsert/cancel, timezone and all-day semantics, privacy filtering, and trace-propagated delivery through the bridge outbox. Emit schedule facts; leave the full reminder behavior to `VW-027`.

**Done when:** a selected calendar’s create, update, reschedule, and cancellation cases produce the correct idempotent WorldEvents, survive bridge restart, and appear in Creature World and World Viewer without copying private calendar notes unnecessarily.

### VW-019: Implement weather fusion

Add WeatherKit forecast events, HA weather-station facts, fusion policy, and material-change detection.

**Done when:** viewer explains the source of each current/forecast property.

### VW-020: Spike Mail integration

Time-box MailKit extension viability; document permissions, arrival coverage, message data access, and fallback recommendation. The selected acquisition path must feed the shared local Apple Intelligence distillation pipeline. It must not implement Mail-specific world logic or turn Creature World into a mailbox mirror.

**Done when:** choose MailKit, local rule/endpoint, automation, or local-store adapter based on a working prototype; a sanitized message passes through the fake or real shared distiller into a validated WorldEvent; and no raw body is delivered to the simulator.

### VW-021: Teach the world what arrived

Implement the merchant-neutral commerce lifecycle that lets Beaky recognize what arrived: local classification/extraction fixtures, order and fulfillment schemas, provisional identity/merge behavior, correlation, status transitions, and vague-update preservation tests. Include multiple merchants, an unseen merchant handled by the generic extractor, duplicate order numbers belonging to different merchants, multi-shipment orders, pickup, cancellation, return, and refund cases. Keep any Amazon-specific extractor as an optional profile outside the canonical model.

**Done when:** sample servo and Raspberry Pi heat-sink orders retain their rich item identity through vague shipped/delivered updates; the same pipeline handles a structurally different unknown merchant; no canonical schema or simulator reducer branches on Amazon; a delivered-servo situation produces a grounded Beaky percept without exposing the source mail; and World Viewer can explain the path from original item evidence to Beaky’s consideration. Character evaluation should reward a specific, playful, grounded response such as “Hey April, I think the servos you ordered are here!” without requiring that exact sentence.

### VW-022: Spike Messages integration

Time-box supported/local database access, permissions, schema, incremental checkpoints, and retention/privacy behavior. Route opt-in messages through the same classifier/extractor and Contacts identity resolver used for Mail rather than creating a Messages-only semantic model. Represent permission loss and source schema changes as visible degraded health states.

**Done when:** a new opt-in message becomes a short-lived expected-arrival event without exporting raw text.

### VW-023: Add the WorldMCP Streamable HTTP adapter

Create an independently deployable `WorldMCP` target using the current MCP Streamable HTTP transport. Wrap the simulator’s authorized query/application services with the initial read-only resources and tools from Section 4.13. Start stateless; add authentication/authorization, Origin validation, safe binding defaults, concurrency/result limits, pagination, cancellation, and OTel propagation. Do not enable the legacy `/sse` plus `/message` transport by default.

**Done when:** an MCP client can inspect an entity, query a bounded event window, and retrieve a Why? provenance graph; responses match the Viewer API; unauthorized perspective access and mutating tools are denied; reconnects do not affect world state; and transport/security tests pass.

### VW-024: Extend Debian packaging to every Linux product

Inspect and extend the existing `debian/` metadata, `Dockerfile.debian`, `build_deb.sh`, `clean_deb.sh`, and `.github/workflows/build-deb.yml`. Create a product/architecture matrix that emits a separately installable `.deb` for every separately deployed Linux executable. Preserve the Debian Trixie, Swiftly-pinned toolchain, release/static Swift runtime, `dpkg-buildpackage`, amd64, arm64, and per-architecture artifact conventions already used by the repository. Add clean-container install, linkage, offline CLI, service-file, upgrade, uninstall, and persistent-data-preservation tests.

**Done when:** CI fails for an unclassified Linux executable; every classified deployable product emits an amd64 and arm64 `.deb`; all packages install and smoke-test on clean Debian Trixie environments; and artifacts use unambiguous package/version/architecture names.

### VW-025: Implement the Apple Intelligence distiller

Implement `PrivateInformationDistiller` with the macOS 27 Apple Intelligence/Foundation Models APIs behind a provider boundary. Use a cheap first-stage relevance/domain classifier followed by typed structured extraction only for relevant items. Version prompts and output schemas; validate every result deterministically; retain bounded evidence references rather than raw text; record model, prompt, schema, and OS versions; and expose model unavailable, declined, malformed, and validation-failed states. Keep the deterministic fake implementation for tests. Do not silently fall back to a remote model with raw Mail or Messages content.

**Done when:** sanitized Calendar, Mail, and Messages fixtures produce validated domain objects and WorldEvents; irrelevant items stop before extraction; fabricated/invalid fields are rejected or quarantined; model/OS changes can be evaluated against a golden corpus; and private source text never crosses the bridge boundary.

### VW-026: Implement bridge identity, privacy, and review workflow

Use Contacts to resolve local sender/recipient identifiers into stable person references and relationship labels without copying the address book to Linux. Add source/calendar/conversation allowlists, retention controls, redacted previews, quarantine/review, correction and supersession, retry/discard controls, and links from a distilled result to its WorldEvent and Honeycomb trace. Store only the minimum local evidence required to explain or correct a result.

**Done when:** April can see why an item was considered, approve or correct an uncertain extraction, retry delivery, follow its trace, and expire the underlying local source material; the simulator receives a correction/supersession event rather than a history rewrite.

### VW-027: Complete the proactive calendar vertical slice

Connect EventKit ingestion, timezone-aware simulation time, durable `WorldClock` timers, presence, interest routing, agent repetition guards, and Creature Server performance. Cover all-day events, timezone changes, cancellation, rescheduling, late ingestion, acknowledgement, and simulator restart. Preserve one distributed trace or explicit span links from bridge observation through performance completion.

**Done when:** a controlled church/departure scenario results in exactly one contextually appropriate reminder, is suppressed when it is no longer useful, survives restart without duplication, and can be explained end-to-end in World Viewer and Honeycomb.

### VW-028: Build Flock Communicator and policy-gated remote delivery

Build Flock Communicator as one SwiftUI product for macOS and iOS with shared conversation state,
networking, offline queue, and views. Use the `PersonUtterance`, `CharacterUtteranceIntent`, and
delivery contracts from `VW-030`; do not create app-only cognition or message types. Build the
isolated `creature-communicator-gateway` with secure pairing, proxy-protected off-LAN synchronization, APNs
registration/token rotation, an idempotent notification outbox, preview/private payload modes,
actions, replies, renewable per-device foreground leases, and privacy-safe trace correlation. A
foreground client heartbeats its lease and releases it on backgrounding when possible; expiry is
authoritative because lifecycle callbacks are not guaranteed. Any live paired-device lease
suppresses a redundant push. Foreground attention includes lock state and, on macOS, configurable
local idle time; raw input activity never leaves the device. Package the gateway independently for
Debian Trixie on amd64 and arm64 under `/bin`.

Test full-history pagination, foreground incremental catch-up, multiple simultaneous clients,
lease renewal/release/expiry, abrupt client loss, iOS/macOS lock transitions, macOS
active/inactive/idle/hidden/minimized/windowless transitions, confirmed-away versus
at-home/uncertain presence, notification authorization changes,
quiet hours, urgency, topic allowlist, TTL expiry, retry, duplicate intents, APNs rejection,
device-token rotation/revocation, offline app actions, duplicate action submission, preview
redaction, unauthorized mobile requests, and the distinction between APNs acceptance and user
interaction. Use a fake APNs provider for deterministic tests and Apple’s Push Notification
Console/development environment for an explicitly enabled device smoke test.

**Done when:** April can carry on one ordered Beaky conversation from macOS and iOS; home responses
are represented as physically spoken without duplicate alerts, away responses synchronize to her
paired devices, a foreground device sees new turns without reopening the app, no push is sent while
any paired client holds a live foreground lease, uncertain presence uses the private app route, and
offline/retried turns remain idempotent. The exchange becomes world history without leaking device
tokens, signing credentials, utterance text, or unrelated private context into telemetry.

### VW-029: Expose the Creature World JSON API and live delta stream

Add the Hummingbird application and query boundary over the authoritative `World` actor and its
repositories. Implement the initial routes required by adapters and World Viewer: bounded single
and batch event ingress, ordered event history after a sequence, current-fact queries, timer
queries, and an ordered live delta stream with reconnect and resnapshot semantics. Reuse
application services across HTTP and future MCP adapters; transport handlers must not bypass them
to query MongoDB directly. Keep entity, character perspective, memory, and complete Why?
provenance routes with the issues that introduce their backing read models.

Preserve the versioned snake-case JSON contracts and idempotent acceptance dispositions. Enforce
body, batch, concurrency, duration, pagination, and stream-buffer limits; translate overload and
lag into explicit responses. Under the trusted-LAN architecture, keep health, event, and world-state
routes open; firewalls and the external ingress proxy own access control outside the LAN. Propagate
W3C trace context and never attach event payloads or credentials to telemetry.

**Done when:** a black-box test starts the Linux service, submits a synthetic event, observes its
ordered live delta, reads it back by sequence, verifies duplicate submission is idempotent, and
reconnects from the last observed sequence without a gap; the accepted event survives a process
restart; malformed, oversized, overloaded, and lagging requests fail explicitly; and the same
contract tests pass with Swift 6.3.3 on Linux.

### VW-030: Define the unified April-utterance and Beaky-delivery pipeline

Add versioned `PersonUtterance`, `CharacterUtteranceIntent`, conversation item, delivery decision,
and delivery outcome contracts with checked-in snake-case JSON fixtures. Implement one utterance
ingress service used by adapters for Flock Communicator composition/replies, the development
Wizard Mode, and future STT. Preserve modality, source, timing, confidence, place evidence, provenance,
and trace context while producing the same addressed Beaky percept/context path for equivalent
meaning. Support both directions: Beaky may initiate or answer a turn, and April may answer a
specific Beaky turn in the same conversation.

Implement a deterministic delivery router that evaluates fresh authoritative presence after a
character utterance exists. Confidently home and physically audible chooses Creature Server;
confidently away chooses durable Communicator delivery; stale or uncertain presence chooses the
private Communicator route. The character may author content, urgency, expiry, and reasons but
cannot select a transport. Persist stable utterance, response, and delivery-attempt identities so
ordering, retry, restart, reconnect, and a concurrent presence transition cannot duplicate a turn
or deliver it through both routes. Persist the character's canonical conversation item before
either delivery sink so physically spoken and Communicator turns remain one shared history.

**Done when:** deterministic tests submit equivalent semantic fixtures through Communicator,
Wizard Mode, and fake-STT adapters and prove the same Beaky percept/context path; Beaky-initiated and
April-initiated turns remain linked; the same fake character turn routes once to physical delivery
when home, app delivery when away, and private app delivery when presence is stale; retries and
presence transitions remain idempotent; schemas round-trip on macOS and Swift 6.3.3 Linux; and
security/OTel tests prove bounded conversation records, the ingress authorization boundary, and
the absence of conversation content, credentials, source identifiers, or trace baggage from
telemetry.

---

## 18. Explicit non-goals for the first implementation

- No rewrite of Creature Server’s timing, animation, ElevenLabs, or controller pipeline.
- No merger of World Viewer and Creature Console.
- No persistent state or cognition in Creature Controllers.
- No protobuf/gRPC requirement.
- No high-frequency physics or exact spatial simulation.
- No omniscient agent database access.
- No raw full-mailbox or Messages archive copied to Linux.
- No cloud LLM requirement for routine operation.
- No facial recognition requirement for the first presence system.
- No generic mass-market multi-user product, tenant system, or App Store design.
- No guarantee that every event produces a character response.
- No immediate live improvised multi-character turn-taking.
- No automatic deletion of conflicting historical evidence.
- No timeline replay that mutates the production world.
- No continuous audio archive.
- No raw APNs tool for Mistral, arbitrary mobile recipients, direct iOS access to MongoDB, or public omniscient world API; the Communicator pathway is policy-gated and initially limited to April’s paired devices.
- No replacement of the Viewer’s ordered state replication or adapter event-ingress APIs with MCP.
- No legacy MCP HTTP+SSE transport unless required for a named client during migration.

---

## 19. Future audio perception and `creature-listener`

Revisit `creature-listener` as a perception adapter, not the component that makes Beaky respond. Wake-word detection should become one signal that speech may be directed at a character, not the gate around the whole cognition loop.

Future pipeline:

```text
room microphones
  -> continuous local STT
  -> room/speaker/source/confidence metadata
  -> TV/radio/overlap filtering
  -> local semantic relevance extraction
  -> speech observations and WorldEvents
  -> world perception and interest management
  -> character agents
```

Potential observations include speech detected, likely speaker, likely addressee, transcript fragment, room, confidence, and conversation context. A character may react without hearing its wake word if the speech is relevant and perceptible.

Retention should be aggressive:

- raw audio buffer: seconds;
- raw transcript: minutes or hours as needed for local processing;
- extracted meaningful facts/events: retained according to normal world/memory policy.

Challenges to solve later include source attribution, overlapping speech, television contamination, acoustic reach, false positives, and deciding what deserves to enter the world. All processing should remain local by default. This future system replaces the old wake-word-centric `creature-listener` design rather than reviving it unchanged.

---

## 20. Open decisions and implementation cautions

Resolve these with short spikes or ADRs rather than blocking Phase 1:

- exact Swift HTTP/WebSocket framework on Linux;
- lowercase UUID generation/normalization policy and atomic world sequence allocation;
- Mongo transaction strategy versus idempotent multi-document writes;
- exact authenticated remote-gateway pairing and credential-rotation design, while LAN service APIs remain open;
- WeatherKit availability/entitlement details on the M1 iMac;
- exact MailKit arrival/content limitations in the target OS;
- exact Messages local-store access and TCC requirements;
- route/travel-time source after the configured-duration first version;
- whether `creature-agent` is one process per character or one host process with isolated character sessions;
- how Creature Server accepts/returns trace and interaction IDs;
- semantic retrieval technology for memories after deterministic metadata retrieval is proven.
- whether the first app-to-home return path uses the existing private VPN/Tailscale-style network or a separately hosted narrow relay;
- exact device-pairing ceremony, credential rotation, notification privacy default, and APNs key operational model.

Avoid these early traps:

- letting adapters emit vague untyped blobs;
- putting source-specific topic/entity names in the simulator;
- blocking the World actor on database, network, or model calls;
- using confidence as a substitute for provenance;
- storing prompt-size snapshots without retention limits;
- allowing the viewer to silently edit production truth;
- trying to solve memory consolidation before reliable events/facts/perspectives exist;
- making Mistral responsible for deterministic timer or lifecycle logic;
- generating character prose inside world triggers;
- treating “no reaction” as an error.
- allowing Mistral to select device tokens, bypass notification policy, or invoke APNs/mobile APIs directly.

---

## 21. Definitions of the first application milestones

The first milestones deliberately prioritize relationship before breadth. First prove that April and
Beaky can share a conversation; then make it live through Beaky’s body and Communicator; then widen
the world’s private context and explainability.

### Milestone A — one conversation exists

April can submit the same semantic utterance through Flock Communicator, Wizard Mode,
or fake future STT and Beaky receives it through one percept/context path. Beaky can initiate or
answer a turn; April can reply to that exact turn. A fake character response routes exactly once to
physical or Communicator delivery based on deterministic presence. This is the exit from Phase 2.

### Milestone B — Beaky can hear and answer April

April types to Beaky from macOS or iOS; Beaky’s real agent answers in the same conversation. When
April is home and audible the physical bird speaks; when she is away or presence is uncertain the
turn appears durably in Flock Communicator, with private notification behavior where appropriate.
April’s reply becomes Beaky’s next percept without duplicate turns across retry or restart. This is
the exit from Phase 3.

### Milestone C — the world becomes visible and understands something private

Creature Scribe plus `creature-scribed` runs on the iMac and World Viewer runs on the laptop. A
synthetic private-source item moves through the bridge’s fake local distiller and durable outbox,
becomes an authoritative fact, and appears with Why? provenance in Viewer. Then macOS 27 Apple
Intelligence locally distills one opted-in Calendar, Mail, or Messages item without exporting raw
content. These are the exits from Phases 4 and 5.

The proactive calendar behavior then builds on the conversation that already works: time and
presence combine to make Beaky notice April should be on the road, and the existing delivery route
puts her voice where April can hear it.

Weather fusion, sophisticated long-term memory, and continuous audio remain later work. Mail and
Messages are not deferred ideas; their acquisition spikes and shared Apple Intelligence pipeline
begin after the relationship spine is live and observable.

That is the architecture in one line:

> **The world happens. The agents notice. The server performs. The controllers obey.**

And the reason for building it remains:

> **Make Beaky really be April’s familiar. Make the house feel alive.**
