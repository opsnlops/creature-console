# Creature World Manual

Creature World is the authoritative shared-world simulator for April's Creature Workshop. It is a
headless Swift service that owns durable world events, current facts, timers, and source ingestion
checkpoints. This manual describes the software that exists today. The broader design and roadmap
remain in [Beaky's World](beakys-world.md).

## Current service boundary

Creature World is one product in the `creature-console` monorepo, not another mode of Creature
Console and not part of `creature-server`. It has its own:

- executable and version (`creature-world`);
- Debian package (`creature-world_<version>_<architecture>.deb`);
- JSON configuration;
- systemd unit;
- MongoDB database (`creature_world`);
- health and readiness lifecycle.

The service exposes a versioned JSON API for event ingestion, durable queries, snapshots, and a
live Server-Sent Events (SSE) stream. HTTP handlers call one application-service boundary shared
with future transports; they never access MongoDB directly.

## Quick start for development

The repository pins MongoDB 8.3.8 and configures it as a single-node replica set:

```bash
docker compose -f compose.creature-world.json up -d
cd Common
swift run creature-world
```

The Compose project persists MongoDB data in its `mongodb-data` volume and initializes a replica
set named `creature-world`. The default service address is `http://127.0.0.1:8001`.

Check readiness with:

```bash
curl --fail-with-body http://127.0.0.1:8001/world/v1/health
```

A ready response is HTTP 200:

```json
{
  "status": "ok",
  "schema_version": 1,
  "build_version": "0.6.2",
  "service": "creature-world",
  "mongodb": "ok"
}
```

Stop the development database without deleting its data:

```bash
docker compose -f compose.creature-world.json down
```

Adding `--volumes` to that command deletes the development database. Do that only when a clean
database is intentional.

## Configuration

Creature World uses JSON configuration. Configuration precedence, from highest to lowest, is:

1. Command-line options.
2. Environment variables.
3. The JSON configuration file.
4. Built-in defaults.

The configuration file is selected with `--config` or `CREATURE_WORLD_CONFIG`. The packaged
systemd service reads `/etc/creature/world.json` by default.

| Setting | JSON key | Environment | Command option | Default |
| --- | --- | --- | --- | --- |
| HTTP host | `host` | `SERVER_HOSTNAME` | `--host`, `-H` | `127.0.0.1` |
| HTTP port | `port` | `SERVER_PORT` | `--port`, `-p` | `8001` |
| MongoDB URI | `mongodb_uri` | `MONGODB_URI` | `--mongodb-uri` | Local replica set |
| Browser stream origins | `allowed_origins` | `CREATURE_WORLD_ALLOWED_ORIGINS` | — | None |
| Assumed presence | `presence.assumed` | — | — | None (presence is `unknown`) |
| Creature Server for scenes | `creature_server.url` (+ `proxy_host`, `api_key`) | — | — | None (scenes are recorded as `creature_server_not_configured`) |
| Lead character | `lead_character` | — | — | `character:beaky` (who an unaddressed message goes to) |
| Scene performance | `scene_performance` | — | — | `streaming` (`complete` renders the whole scene at once) |
| Regions → stages | `regions.<region_id>.stage_id` | — | — | None (streaming falls back to the complete render) |
| Scene cutoffs | `scenes.floor_seconds`, `scenes.maximum_turns`, `scenes.house_maximum_turns`, `scenes.maximum_spoken_seconds` | — | — | `8`, `6`, `3`, `90` |
| House scenes | `scenes.house_maximum_turns`, `scenes.house_gap_seconds`, `scenes.quiet_hours` | — | — | `3`, `0`, none |
| Reminders | `reminders.all_day_hour`, `reminders.nudge_window_minutes` | — | — | `9`, `120` |
| Chorus | `scenes.chorus` | — | — | `always` (`when_invited`: after the lead answers April, the others get the floor only if her line asks for more) |
| House asks | `house_asks` | — | — | `words` (`mind`: the bird answering April decides, with a `[house: …]` tag, #240) |
| Calendar rule | `calendar.at_home` (words that make a location the house) | — | — | `["home","house"]` |
| Audience | `fact_kinds.audience` per kind (`PUT /v1/fact-kinds/{p}` with `"audience": "world"`) | — | — | `minds` |
| Memory | `memory.hour`, `minute`, `time_zone`, `episode_days`, `episodes_in_prompt`, `reflections_in_prompt` | — | — | `3`, `30`, `America/Los_Angeles`, `30`, `10`, `2` |
| Retention | `retention.event_days`, `cheap_event_days`, `processing_days`, `timer_days`, `ingress_days`, `retired_fact_days`, `delivery_days`, `scene_days` | — | — | `90`, `7`, `7`, `7`, `30`, `90`, `90`, `180` |
| House questions | `scenes.consider_on` (same shape as `open_on`) | — | — | `[]` |
| Scene pacing | `scenes.characters_per_second`, `scenes.sentence_seconds`, `scenes.cue_seconds`, `scenes.turn_lead_seconds`, `scenes.voices` | — | — | `20`, `0.35`, `0.75`, `2`, `{}` |
| House news | `scenes.news_seconds` | — | — | `45` |

Example:

```json
{
  "host": "127.0.0.1",
  "mongodb_uri": "mongodb://127.0.0.1:27017/creature_world?replicaSet=creature-world&directConnection=true&connectTimeoutMS=5000",
  "port": 8001
}
```

### Assumed presence

Until a presence source exists (VW-006/VW-013), the world can be told to *assume* where a person
is. This is what puts Beaky's voice in the room today:

```json
{
  "presence": {
    "assumed": {
      "person:april": { "state": "home", "physically_audible": true, "confidence": 0.9 }
    }
  }
}
```

`state` is `home`, `away`, or `unknown`; `physically_audible` defaults to `false`; `confidence`
defaults to `1` and must reach the router's minimum (`0.8`) for the assumption to choose a
stage. Every decision made on an assumption records the presence with `basis: assumed`, so
World Viewer shows exactly why a turn went where it did. Remove the block and the next turn goes
back to the Communicator with `presence_uncertain`; nothing else changes. People without an
entry are `unknown`.

`--log-level` controls log verbosity and defaults to `info`. Supported values are `trace`,
`debug`, `info`, `notice`, `warning`, `error`, and `critical`.

`CREATURE_WORLD_ALLOWED_ORIGINS` is a comma-separated list of exact origins.

The agent renews its session every ten seconds. World and the agent trace about 1% of
successful renewals and retain failures and renewals taking at least one second. Search
`http.request.id` across both services when a failure occurred outside the sample. The
agent counters `creature_agent.world.heartbeats` and `creature_agent.world.heartbeat_failures`
cover every attempt and failure. The timer `creature_agent.world.heartbeat_duration` measures
all attempts. Keep W3C `tracecontext` propagation and the default parent-based sampler
so MongoKitten follows the heartbeat sample. A database failure outside the sample is
recorded on the heartbeat span. A global sampler that drops roots can discard those errors.
Other World routes use normal HTTP tracing.

Run `creature-world --help` for the complete command-line reference.

## MongoDB decisions

### Version and topology

Creature World standardizes on MongoDB 8.3, currently pinned to 8.3.8 in development and CI. It
requires a replica set, including for single-node development. This gives the service the MongoDB
semantics needed for majority writes and a production-shaped local environment.

The default development URI is:

```text
mongodb://127.0.0.1:27017/creature_world?replicaSet=creature-world&directConnection=true&connectTimeoutMS=5000
```

`directConnection=true` is appropriate for the single-node local setup. A production URI should
describe the deployed replica set or managed MongoDB cluster instead.

### Addressing

Who April is talking to is a world rule (`0.6.2`, refined in `0.7.0`), so typed words and
spoken ones later are addressed the same way. At ingress the world looks at the start of the
message:

- **A whisper, "@beaky …"** — an @-name of a character who is logged in is for that character
  **alone**: it answers by itself and no scene opens, so April can have a word with just her
  familiar. The other birds never hear it (`0.64.2`, #261): see *A whisper stays with its bird*
  below.
- **A name, "Beaky, …" / "Hey Kenny …"** — that character answers **first**; if others are
  logged in the world opens a scene so they may chime in (April: "I'm kinda liking the way
  everyone else chimes in when I say I love Beaky").
- **Anything else** is for the room: it goes to the lead (`lead_character`, default
  `character:beaky`) first, and likewise opens a scene when others are present.

The sender's addressee (the app always says Beaky) is only a hint; the utterance is stored as
sent and the percept carries the world's choice, with `conversation.addressee.alone` on the
ingest span. A name mentioned later in the sentence ("I think Mango is right") does not
redirect it. `conversation:april-house` is the house conversation (from Communicator
`0.3.0` and Viewer defaults): every character speaks in it. `conversation:april-beaky` holds the
history from before the flock and stays readable.

**A whisper stays with its bird** (`0.64.2`, #261, `docs/whispers-plan.md`). On 2026-10-22 April
whispered with Beaky 39 times, and Mango and Kenny remembered it: nothing marked a whisper, so it
was kept like anything said to the room, and every bird read the whole conversation. Now a
conversation item carries `alone_with`, the bird a whisper was for. April's `@name` item is
marked at ingest, and the bird's answer inherits the mark from the utterance it answers
(`in_response_to_utterance_id`). `ConversationItem.isHeard(by:)` is the one rule: everything said
to the room, and a whisper to that bird. Each bird is handed only what it heard:

- **its window** on the conversation in a percept;
- **its day record**, `GET /v1/days/{day}?mind=character:kenny`, which the nightly memory and the
  librarian ask for (without `mind` the record is whole, each line carrying `alone_with`);
- **`query_conversation` and `query_day`** for a mind. A mind that does not name itself hears no
  whisper.

A mind's `query_timeline`, `query_entity` and `explain_fact` never return a **percept event**
(`conversation.person_utterance`, `scene.turn_offered`, `WorldKnowledgeLimits.perceptEventTypes`).
Each one is what a mind was handed: its window and its whole page, its own private memories too.
As Mango, `query_entity person:april` returned 35 of Beaky's and Caroll's. What was said is
`query_conversation`'s. Migration 17, `whispers`, marked the past whispers (64 since 2026-09-13)
and their answers. The marks also went on the copies of each item kept in `utterance_ingresses`
and `character_deliveries`, so a retried write still matches.

**What a bird learns in a whisper is that bird's alone** (`0.64.3`, #263,
`docs/whispered-facts-plan.md`). After the 22nd was remembered again, two of its whispered topics
came back. While April whispered, Beaky had kept facts, and every bird was handed them as things
"the house recorded". April: "let's go with the world deciding. It's more like real life."
- **Marked at the door.** A mind's `facts.given` is caused by the percept it answered.
  `WhisperDesk` marks it `alone_with` when that percept is an utterance whispered to a bird, and a
  mind's own mark is never taken. The fact carries it as `Fact.aloneWith`.
- **Only that bird is handed it:**
  - its page, built from `FactRepository.heard(by:)`, which every query reads through, so the
    thirty, links, searches and the calendar alike;
  - its story;
  - its day record's `learned` lines;
  - the minds' tools, both the fact and its `facts.given` event.
- **The house's rules and April see it whole.** A later fact of the same kind said to the room
  replaces it as usual.
- **The librarian reads the room's alone.** It is Beaky, and it asks its questions in the room.
  `room=true` on `GET /v1/facts`, `/v1/facts/overwritten` and `/v1/days/{day}`, and kind
  candidates are drawn from room facts, so a whispered fact or word is never filed for every
  bird. A merge that moves a whispered fact keeps its mark.
- **Migration 18, `whispered_facts`,** marked the facts learned in past whispers. It follows
  each whispered utterance to its percept, then to the keepings that percept caused, then to the
  facts those made, including copies a filing made.

### Scenes

When April speaks to a character while other characters are logged into the same region, the
world does not let the addressee answer alone: it opens a **scene** and gives the floor to one
character at a time — the addressee first, then the others in a round — with a
`scene.turn_offered` event for each offer. A mind answers with a line or a pass through
`POST /world/v1/scenes/{scene_id}/turns`; a floor nobody answers by `floor_seconds` is a pass
(the deadline is a world timer, `scene.floor_expired`). The scene closes when everyone passes in
a row, **when the round is done** (`0.32.0`: once everyone has had a turn, it goes on only if
the last spoken line asked for more — a question, or another bird *addressed* ("Mango, …",
"…, Kenny.", "Kenny?"; a mere mention is nothing since `0.35.1`); `round_done`), at
`maximum_turns` (now 6), or when the composed speech would exceed `maximum_spoken_seconds`
(estimated as below); a new scene in the region interrupts an open one. The round rule is the
first cut at cost: "Beaky I still love you" once ran to twelve turns, five of them passes, and
every pass was a model call carrying the whole world. Every spoken
turn is also a conversation item, so the Communicator shows the exchange as it is composed.

**The house opens scenes** (`0.10.0`, F3): `scenes.open_on` lists the world events that
start a scene on their own, where, and how often —

```json
"scenes": { "open_on": [
  { "event": "camera.person_seen",  "places": ["place:driveway", "place:front-door", "place:carport"], "cooldown_seconds": 300 },
  { "event": "camera.vehicle_seen", "places": ["place:driveway", "place:carport"], "cooldown_seconds": 300 },
  { "event": "door.unlocked", "cooldown_seconds": 60 }
] }
```

— the MQTT agent's areas and cooldowns, as world rules. When a matching event is accepted
(and its place has not opened one within the cooldown), the world opens a scene in the
region whose `places` include it (a person's event uses the lead's region), in
`house_conversation` (default `conversation:april-house`), with the lead first and the rest of
the region's birds in a shuffled order; the trigger is a stage note the birds read — "A person
was just seen at the driveway." — and Beaky, as lead, speaks first. House scenes stop at three
turns, so that is the lead and two random birds.

- **Before `0.68.0` (#274),** the rest followed in the order their minds had logged in, so after
  a restart Kenny was fourth through the whole Bears game and never spoke.
- **`0.68.0`** shuffled everyone. The first bird sets the scene, though, and that was usually a
  chorus bird on the smaller model. April: "they're talking about nonesense more".
- **`0.69.1` (#278)** keeps the lead first and shuffles only the chorus. If the lead isn't in
  the room, everyone is shuffled.

Every bird present stays in the cast, because the minds read who is in the room from it.

**Old news opens no scene** (`0.69.1`, #279). Every stage note says something *just* happened,
so an event that reached the World more than `scenes.news_seconds` (default 45) after it
happened is recorded, and its facts update, but it opens no scene and spends no cooldown. The
log says "Old news; no scene".

- **What it's for:** a house restart restates the present so the World starts from what's true,
  with Home Assistant's own time for when it became true. On 2026-11-04 at 9:07 AM that opened
  "The front door was just locked" for a door locked 15.5 hours earlier, in the middle of April's
  meeting.
- **Why 45 s:** live events arrive within a second (0.52 s at worst, measured over two days).
  45 s is more than the house's 30 s outbox flush, so an event held through a short World
  restart still counts. It's less than the 60 s door and person cooldowns, so a house restarting
  just after a real change cannot repeat it.
- **How it's judged:** by `received_at` against `occurred_at`, on the event itself, not by when
  the opener reads it (#266). Nobody logged in means
no scene. The rest is the ordinary scene machinery, including the facts on each floor offer
(so the birds also know it is 66 degrees and the cameras are otherwise quiet).

**A quiet hour for the microphones** (`0.78.0`, #357). `house · house.hearing_quiet` is kept the same
way, but silences no event here. `creature-audio-processor` obeys it: while it holds, nothing said
aloud is turned into text, so nothing spoken reaches the World.

**A quiet hour for the game** (`0.67.0`, #272). April: "Beaky, ignore the game for the next
hour." It works like the cameras' quiet: a bird keeps `house · house.games_quiet` with an expiry
from her words, and ends it with `none`. While it holds, no game event opens a scene. The game
is still recorded: `game.playing` keeps the score and the ball. `Household.quiet(over:)` maps an
event kind to the quiet that silences it (camera sightings → `house.cameras_quiet`, every
`game.*` → `house.games_quiet`), and `Household.isQuiet` judges it at the moment the event
happened. The packaged `world.json` asks the lead about each change of possession
(`game.possession`, 60 s apart); the lead may let a punt go by. And it asks about the final
whistle (`game.final`, `0.69.0`, #276). The stage note says who won and by how much: "The game
between Seattle Seahawks, the team April follows, and Chicago Bears is over: Seattle Seahawks
lost, 17 to 34." It also asks about each review's ruling (`game.reviewed`) and each enforced
flag (`game.penalty`), 60 s apart, and every first down (`game.first_down`, no cooldown) (`0.71.0`,
#287), and every other play (`game.play`, no cooldown, `0.73.0`): a house question never
interrupts an open scene, so it paces itself. `games_quiet` silences them too.

**A broadcast delay** (`0.72.0`, #288). A bird keeps `house · house.games_delay`, the seconds
April's TV runs behind the game feed (at most 120), until the day ends. While it holds, every
`game.*` event arriving at `POST /v1/events` is held on a world timer
(`timer:game-held:<event id>`, purpose `game.held`) and answered `held` with HTTP 200. When the
timer fires it releases the house's own event, with ESPN's `occurred_at` and `held_seconds` added,
so `game.playing` and the scenes both wait for the TV. The old-news check allows
`held_seconds` extra. An event the World already has is never held.

**The game so far** (`0.74.0`). For a game's stage note the scene opener reads the team's
events since kickoff (`events(about:since:)`, at most 400), and `GameStory.context` adds the
down the play started from, the two plays before it, and the drive so far, back to the change
of hands that started it.

**The scoreboard** (`0.75.0`). `Scoreboard` reads a game event's `down_distance` with
`team_abbr` / `opponent_abbr` (from house 0.10.0) into `down`, `to_go` (a number or `goal`),
`ball_on`, `yards_to_end_zone` and `line_to_gain`. `game.playing` keeps them with
`team_timeouts` / `opponent_timeouts`, and the stage note says them in a "Next: …" sentence.
An event with `corrected: true` (house 0.10.1) updates the facts and is never an occasion
(`0.75.1`); `GameStory` collapses repeated records of one play.

A cooldown starts only when its scene opens (`0.66.1`, #271). `SceneOpeningPolicy.occasion`
only looks; the opener calls `opened` once the scene is open. An occasion held back costs
nothing: a house question that would have interrupted a conversation, or a room with nobody
in it. On the night of the Bears game the touchdown came 1 ms after April started talking,
and was rightly held back. It spent the three-minute cooldown anyway, so the extra point found
it spent after her scene closed, and nobody was asked about either.

**The day's record is a day** (`0.36.1`, #202). Sizing the nightly memory for the Batch API
found the episodes call reading 370k tokens a night: `GET /v1/days/{day}`'s "learned" section
carried every `facts.given` of the day - 3,972 of 4,247 lines were a body's readings, 222 the
Bridge's heartbeat, and a counter object was spelled out as Swift's description of the enum -
and the events behind it were one read capped at 5,000, which on a full day was 6:35 PM: the
evening never reached the memory. Now the day's events are read in pages to the end, "learned"
keeps only what a memory could be about (never a telemetry source, never `bridge.online`), and
values render as JSON. A night's episodes prompt is ~25-35k tokens.

**Only this fortnight's calendar** (`0.43.1`, #208). The Bridge's calendar reaches a year ahead
and moves a day further each day, so every recurring event gains its far-off instance daily.
Those used to land in "learned" as if they were the day's news: on 2026-09-27 the only Flight
School in the record was September 27, 2027, and the memory "corrected" the birds' right answer
(tomorrow at four). An `event:*` whose `calendar.starts_at` cast that day is more than two weeks
past the day is left out of the record entirely.

**The house says who it saw** (`0.36.0`, #200). April lives alone, and an afternoon of "mystery
visitor" — her car in the driveway and her at the front door, thirty seconds after the presence
sensor saw her come home — was the minds guessing at a shape. Now the stage note for a person
seen, gone, or moving carries what the house knows at that moment: "A person was just seen at
the driveway. April is home and lives alone, so it is her." / "April is away, so it is somebody
else." / "April is home, and a visitor is expected - Tamara, for cleaning - so it is either her
or them." — read from April's `presence.state` and every `visitor.expected` in force (on the
house from the mail's appointments, on a person from the calendar). A vehicle gets only where
she is ("April is home."), since a van could be a delivery. No presence fact, no claim. April:
"when I'm home, it's me on the cameras. I'm the only one that lives here, it's me."

**A visit that ends, ends** (`0.47.3`, #228). A `facts.given` that ends a subject's
`visitor.expected` (a `null`) or says its `presence.state` is `away` also retracts every
*reported* `visitor.*` fact on it - what the visit was for goes with who was expected. And the
stage note names a visitor that is not on the house and says when it was said, if today: "a
visitor is expected - the propane supplier, today, refilling the big tank (said at 8:22 AM) -".
On 2026-10-14 that visit, said at 8:22 AM and kept until midnight, was offered for every car
all afternoon.

**A quiet hour** (`0.45.0`, #220). `house · house.cameras_quiet`, cast by a bird from April's words with an expiry, silences the cameras' scenes while it holds: a person, vehicle, or animal seen or gone is still recorded - in the story, the Viewer, the nightly memory - but opens no scene, so no bird is handed the microphone. Doors and motion are unaffected. It ends at its expiry or when a bird ends it with `none`. A sighting is judged by the moment it was seen (`0.64.5`, #266): `FactRepository.fact(of:_:at:)` is what the house held then, whatever replaced it since. The scene opener reads the world one event at a time. Before, a sighting seen in the quiet but read just after it ended opened a scene April had asked to skip, and that scene's cooldown swallowed the next sighting. The end-to-end test lost that race on nearly every run once the shared test database had slowed the opener to about 1.5 s a scene.

**Most likely her** (`0.44.2`, #214). The stage note now says "April is home and lives alone, so it is most likely her", and `sighting.identified = April` is assumed at 0.8 (was 0.95): a certainty made the birds stop looking. The minds' contract says what to look for (see the agent manual).

**A delivery is expected, too** (`0.43.0`). On 2026-09-25 the Amazon driver at the carport was
"April is home and lives alone, so it is her" - the order went from shipped straight to
delivered, with no out-for-delivery mail, and only invited visitors counted. Now any order not
yet delivered whose `order.expected` is today (the Bridge words it "September 25, 2026"), or
that went out for delivery today, is a delivery expected: "April is home, and a delivery is
expected - Amazon: Hardware - so it is either her or the driver." / "April is away; a delivery
is expected - Amazon: Hardware - so it is probably the driver." A vehicle's note names it too.
While one is expected the house does not cast `sighting.identified = April`.

**Pronouns ride with names** (`0.44.0`, #211). `identity.pronouns` is anyone's now - a bird's from
its persona at login, a person's from the Bridge's address book link. Whatever a moment's capped
page holds, the pronouns of everyone it names (as a subject or a link) are added, so they never
fall off while the person's other facts stay on. And the glossary seed now rewords a meaning the
catalogue itself wrote when the code's words change (a Wizard's rewording still never moves).

**The real world knows where April is** (`0.30.2`): when the house observes a person arriving
or leaving (`person.arrived` / `person.left` from Home Assistant), every *reported* `presence.*`
fact about them is retracted — Kenny's learned `presence.location = "at the doctor"` good
until 7 AM, a wizard's `presence.expected`. Each is ended by a `null` fact derived from the
arrival, so Why? on the old fact shows what ended it. Observed and assumed presence facts
(`presence.state`, `presence.physically_audible`) stay. April: "I know better than they do
where I am." Under the hood a reducer sees one event and never the store, so it asks for a
retraction by subject and predicate prefix (`WorldReduction.retractions`) and the world
resolves it against the current facts when it applies the reduction.

**News told late ends nothing newer** (`0.75.6`, #300). The house says every state again when it
starts, as of when it changed, so "she left" can arrive after she has said where she is. A
retraction ends only facts that had begun when its event happened. A fact superseded by one that
begins earlier ends when it began, never before: such a fact could not be read back, and one of
them failed every page it was on with a 400. Those stored before `0.75.6` are read as ending when
they began; nothing is rewritten.

**The envelope, by the numbers** (`0.35.0`): "what time is it" cost 8.7k input tokens, 4.5k
of them the facts of the moment, three times over. A mind is now handed at most 30 facts,
12 happenings, 6 episodes, and 8 beliefs (`memory.episodes_in_prompt`,
`memory.beliefs_in_prompt`), and a bird's `body.*` facts only when the words ask about a
body (board, power, servo, temperature, feet…) - the tools have the rest. And
`scenes.chorus`: `always` (the default - April likes the banter) or `when_invited`, where
the lead's plain answer to April ends the scene and Mango and Kenny are not each handed the
whole world to decide to pass.

**The reminders' rule** (`0.34.0`, #192): the Bridge casts April's reminders as `reminder:*`
entities (`reminder.title`, `reminder.due` in words, `reminder.due_at`, `reminder.all_day`,
`reminder.list`, `reminder.priority`, `reminder.completed`, `reminder.for`). A mind is handed
only the day's reminders unasked — the week's when the question is about time, six at most;
the rest are there for the tools. `ReminderRule` sweeps every minute with the other rules: a
reminder that falls due while April is home — one due on a day rather than a time at
`reminders.all_day_hour` (9) — opens a house consideration, `reminder.due` ("A reminder of
April's is due: Call the vet, due at 4:00 PM. April is home."), once, and only within
`reminders.nudge_window_minutes` (120) of falling due, so a world restarted a day later says
nothing about yesterday. Done reminders and those due later are never an occasion.

**The departures' rule** (`0.30.0`, plan Phase 6): an event on the calendar that is *away*
(location not among `calendar.at_home`, not all-day, within `departures.horizon_hours`) has a
leave-by time — its start less the travel to its location, by the words in the location
(`departures.travel`: `{"words": ["seattle", "ferry"], "minutes": 90}`; `default_travel_minutes`
otherwise). The world casts `house · departure.due = "Personal Training in Freeland at 3:45 PM;
leaving by 3:25 PM makes it"` until the event starts. When the heads-up (`heads_up_minutes`, 20)
arrives and `person:april · presence.state = home`, the house opens a **consideration** with
`departure.soon` ("Leaving soon: … April is home."), and once more at leave-by itself with
`departure.now` ("It is time to leave: …"). Each is said once per event; already away, nothing
is said. No `consider_on` line is needed — a departure is always the house asking. Swept every
minute beside the visitor and delivery rules; the fact shows on the house's entity page.

**Telemetry is a fact, never a story** (`0.29.2`): events from a `body` source (the birds'
sensors, the server's counters) are facts about the birds and are never happenings — the first
thing WorldMCP showed was a mind's story that was thirty lines of Mango's power rail, with the
door and the driveway pushed out. Applies to scenes and to the nightly digest.

**Recent orders are news** (`0.29.1`): a question with order-words in it ("did I just order
anything?", "any packages coming?") hands the minds every order the mail spoke of in the last
two days, newest first, whether or not the goods are named — Amazon's confirmation had called
the toothpaste "1 Personal Care item", and the birds could not see it.

**WorldMCP** (`0.29.0`, plan §4.13 / Phase 8): the Model Context Protocol over stateless
Streamable HTTP at one endpoint, `POST /world/mcp` — a JSON-RPC message in, JSON out; `GET` and
`DELETE` answer 405 (the world sends nothing unasked and keeps no sessions; there is no legacy
`/sse` + `/message` pair). Protocol `2025-06-18`. Read only, through the same application
services as the REST API. Tools: `inspect_world_state` (facts by subject/prefix),
`query_entity`, `explain_fact` (the fact, the events and facts it was derived from a few levels
down, and what superseded it — Why?), `query_timeline` (newest first, or after a sequence, by
type prefix or subject), `query_character_perspective` (exactly what a mind would be handed
right now, with `mentioned_in` resolving mentions as April's question would), `query_scenes`,
`query_conversation`, `query_timers`, `query_day`, `query_glossary`. Resources:
`world://entities/{id}`, `world://characters/{id}/perspective`, `world://characters/{id}/memories`,
`world://events/recent`, `world://timers`, `world://scenes/recent`, `world://provenance/{fact_id}`,
`world://glossary`. The `Origin` header is validated when present; the API's concurrency,
duration, and body limits apply. Claude Code reads it through the repo's `.mcp.json`
(`https://server.prod.chirpchirp.dev/world/mcp`); any MCP client that speaks Streamable HTTP
will do. No write tools: casting, rewording, and remembering stay on the REST API.
**The tools honour audience** (`0.33.1`): a `tools/call` whose params carry
`_meta.audience = "minds"` never returns a world-only fact (a phone number, a street) — from
`search_world`, `query_entity`, `inspect_world_state`, or `explain_fact` — because the envelope
has always honoured `audience` and a tool must not be the way around it; Beaky once read
Polly's mobile number aloud. Without `_meta`, a person debugging sees everything.
**Each memory is its bird's to share** (`0.58.0`, #243). Memories are filed on whoever they are
about, so a mind's lookup could hand it any bird's; Beaky once read Caroll's. The birds asked to
keep that, behind a gate they control: each memory's value carries `"shared": true | false`, the
bird's own choice at 3:30 AM. A mind's `tools/call` names itself in `_meta.mind`
(`"character:beaky"`), and every tool that hands facts over returns another bird's memory only
when it says `"shared": true`; a bird's own always come back. Sharing is opt-in, so a memory with
no mark (the month written before the birds could choose) stays with its bird. The birds chose
that: "Old memories get privacy too, even before anyone adds a mark." A call with `audience` but
no `mind` sees only memories marked shared. **`query_timeline`** is gated for a mind too, since
a raw event carries the value: a `facts.given` event with a world-only fact, or another bird's
private memory, is left out. So is a percept event, which holds a bird's whole page
(`0.64.2`, #261), and `query_entity`'s and `explain_fact`'s events pass the same gate.
`query_day` carries no world-only kind for anyone (`0.62.1`, #244): the day's record is built
without them.
**Search** (`0.33.0`): `GET /v1/search?q=cleaner&limit=10` and the `search_world` tool — one
ranked query over MongoDB's text index on the facts collection (`facts_search`, since `0.47.2`:
each current fact's `search_text` - the words of the subject's slug, the predicate, and every
string inside its value; never its producer, epistemic state, or ids, and removed when the fact
is superseded. The first index, `facts_text`, took every string in every document, history
included, so "given" matched the `given-facts` producer of every fact ever taught and a
sentence with it in took five seconds, #227), current facts only, entities best
first with the facts that matched, English stemming ("cleaner" finds "the cleaners",
"toothpaste" finds the order once its item is named). A mind that does not know who a name is
starts there; the hit usually carries the answer. "Leverage MongoDB to make magic." **Names
work where ids are asked for** (`0.32.1`, by the index since `0.33.0`): `subject_id`, `entity_id`, and `character_id`
take an id or a name the world knows — "Tamara", "my mom", "the front door", "Hopper" — because
a mind asking a tool guesses at ids and the world knows; a name nobody answers to is refused
with the shape of an id in the message.

**An ending is an occasion wherever its beginning is** (`0.28.0`): a rule for `camera.vehicle_seen`
at a place also covers `camera.vehicle_gone` there (likewise person), so the cleaners leaving after
two hours opens a scene — "A vehicle that had been at the driveway for 2 hours and 10 minutes has
gone." — with no change to `world.json`; the `seen.*` fact is retracted.

**The house asks** (`0.20.0`, step 3 of the judgement plan). Beside `scenes.open_on` — the
events the lead *must* speak to — `scenes.consider_on` lists the events the house *asks* about:
the same rule shape (event, places, cooldown), but the scene opens with trigger kind
`house_consideration`, the lead's contract says it may answer `[quiet: why]`, and if it does the
scene closes as `declined` with no fallback line, nobody else offered, and a
`house.remark_declined` event carrying the reason — the Viewer shows "considered it and stayed
quiet: the same van as every afternoon". If the lead speaks, it is an ordinary short house scene
and the others may react. An `open_on` rule wins when both match; a question never interrupts a
scene already open in the region (a must-speak still does); quiet hours and the house gap apply
to both. The packaged rules ask about people on the indoor cameras, motion anywhere, April
arriving or leaving, and the lights changing.

**The packaged `world.json` is the production config** (`0.19.1`): it is installed on the box
that runs Creature Server, so `creature_server.url` is `http://localhost:8000`, and everything
else in it is April's real house. A dev world elsewhere (fuzzball) edits its own copy — the
public URL for the creature server, and never while the production world is running against it.

**The calendar rides along** (`0.27.1`). Every question is handed the events starting in the
next three days — a fortnight when the question is about time (weekend, week, tomorrow, plans,
calendar, a weekday name) — at most eight, soonest first, so "what's on this weekend?" needs no
name in it. World-only kinds are left out of the page's query rather than filtered after it, so a
timestamp never costs a bird one of its forty facts.

**The orders' rule** (`0.27.0`, Bridge plan step 5; `0.27.2` judges by `order.updated_at`, the
mail's own date, so a backfilled June delivery is never announced). Every minute, beside the
calendar's rule: an `order:*` whose `order.status` is `out_for_delivery` becomes `house · delivery.expected =
"<items> (<carrier>), today"` valid until midnight; `delivered` becomes `delivery.arrived` for six
hours — each said once, as a `facts.given` from `world:orders`. The truck in the driveway is a
happening, the delivery is a fact, and the mind puts them together. A question brings an order
along when a word of it names what was ordered ("did I order a servo?" → the Servo Kit), exactly
or as a plural. `house` in world.json names the house the rule casts on (default
`house:aprils-nest`).

**The calendar's rule** (`0.26.0`, Bridge plan step 4). Every minute the world looks at the
current `calendar.starts_at` facts (the Bridge's `event:*` entities). An event starting within 24
hours, at the house — no `calendar.location`, or one containing a word from `calendar.at_home` —
with `calendar.with` a `person:*`, becomes `person:X · visitor.expected = "<when>, <title>"`
valid until two hours after `calendar.ends_at`, cast as a `facts.given` from `world:calendar`. It
is the same predicate April's learned tags use, so the driveway scene finds Jesse expected exactly
as if she had said so. A cancelled or moved event's visitor is taken back.

**By name or by relation** (`0.25.1`). A question brings a person's facts along when it names
them ("Who is Polly?") or calls them what they are to April — "my mom" finds the person whose
`person.relationship` is "Mother", by the relationship's own words and their everyday synonyms
(mom, dad, sis, grandma…). The people the world can describe are everyone with a
`person.description`, a `contact.name`, or a `person.relationship`.

**The wall and the hub** (`0.25.0`, Bridge plan step 1). Every kind of fact has an **audience**:
`minds` (the default — handed to the birds) or `world` (kept, shown in the Viewer, usable by the
world's rules, never put in a prompt; a phone number). `PUT /v1/fact-kinds/{predicate}` takes
`audience` beside `meaning`; leaving it out leaves it as it was. **Links, one hop:** a fact whose
value is an entity id of a known kind (`person`, `place`, `house`, `character`, `thing`, `event`,
`order`) is a link — `calendar.with = person:jesse` — and when the world gathers what a mind is
handed it brings the linked entity's facts along, once, never a second hop. **`GET
/v1/entities/{id}`** returns one entity whole: its current facts of every audience, the current
facts elsewhere whose value is it (`linked_from`), and the newest 50 of its events of the last
week, newest first. Before `0.64.4` (#265) they were the week's *oldest* 50: the query took the
first events after the cutoff, not the last. The same query gives each percept its story, the
last 12 worth telling of the newest 96 in fifteen minutes. A busier quarter hour would have lost
its newest happenings, so it is fixed too. The index `subject_ids_occurred_at` serves both from
the newest end. **`GET
/v1/facts/{fact_id}/explain`** (`0.30.1`) is Why?: the fact, the events it was derived from,
the facts behind those (a few levels down), and what superseded it — the walk WorldMCP's
`explain_fact` makes, for the Viewer's Why? sheet. 404 for a fact the world never held.

**The nightly memory** (`0.22.0`, step 4b). The world keeps the clock: a `memory.consolidate`
world timer fires at `memory.hour:minute` in `memory.time_zone` (rescheduled after each firing;
`timer:memory-consolidate:<day>`), carrying the local day that just ended. The mind with a memory
model (`llmMemoryModel` in the agent) hears it, fetches `GET /v1/days/{day}` — happenings, the
house conversation, the scenes' lines, and what was cast that day — and writes back what it will
keep as `facts.given` casts: `memory.episode.<day>.<n>` on each person, place, or bird the
`n`th episode is about (value `{day, when, what, salience}`, epistemic `remembered`, confidence =
salience) and `memory.reflection.<day>` on itself, then a `memory.consolidated` event. A fact is
one value per subject and predicate, so the predicate carries the day and the episode's place in
it: every day's memory of a subject stands beside the last, and a day's episodes beside each
other; the glossary answers for the family. Every cast is keyed by the `memory.consolidate` event that asked, so a retry of the same night is idempotent; a day asked for again is remembered afresh and *replaces* the earlier memory of it — the job first takes back every `memory.episode.<day>.*` and `memory.reflection.<day>` the world holds, found with `GET /v1/facts?predicate_prefix=memory.episode.<day>.` (`0.24.0`; the same filter serves any family across every subject), then casts the new ones. Memories have no `valid_to`, so retention never removes them; a mind is handed only the
`episodes_in_prompt` most salient and newest within `episode_days`, and its `reflections_in_prompt`
newest reflections — fetched apart from the day's facts (`0.24.0`), so a night's episodes never
push what April taught the birds yesterday off the 40-fact page. **Beliefs** (`0.31.0`, plan Phase 9): a third family, `memory.belief.<n>` on the subject — `{kind, what, salience, since, from}`, what the month's episodes settled into, cast by the mind's consolidation step after the day's episodes (`docs/memory-consolidation-plan.md`). Beliefs never age out of a prompt: a mind is handed the `beliefs_in_prompt` (12) most salient, apart from the episodes, and the set is rewritten each night. `memory.consolidated` carries `beliefs`. To remember a day by hand — the first night, or a day whose memory you want redone —
`POST /v1/days/{day}/remember` (`0.23.0`): the world records the same `memory.consolidate` event
the clock would, `202 Accepted` with the event, and the job runs on it. Each request is its own
event; asking twice remembers twice. **Each bird's own** (`0.37.0`, #204): April: "What was
Kenny's reflection?" — there was none; one mind remembered for the flock. A memory now belongs
to the bird that wrote it and its predicate says so — `memory.episode.<bird>.<day>.<n>`,
`memory.reflection.<bird>.<day>`, `memory.belief.<bird>.<n>` — on the same subjects as before,
so two birds' beliefs about April stand side by side instead of superseding each other. A mind
is handed only its own memories (the first `character:` among the subjects a caller asks for
is the mind; every caller puts it first), the `memory.consolidate` timer fans out to every mind
with a memory model, and `GET /v1/characters/{id}/memories` (the `world://characters/{id}/memories`
resource) is what that bird remembers, on any subject. A migration renames the memories from
before into Beaky's (`producer.id`), once, superseded ones included. **One instance per series** (`0.40.0`, #206): a recurring calendar event fills a year of
identical instances, and a text search scores them all the same — `?q=Adlai Erickson` answered
with six trainings (July's, next March's, next April's…) in no particular order, and a mind
that looked one up read a yearless date and announced it as tomorrow's. A search now answers
**each series once, with its next session** (one under way counts; a series with nothing left
answers with its most recent) - the series the words found is looked up whole by title, since
the text search returns only a handful of a year of identical instances (`0.40.2`).
**Loose threads** (`0.39.0`): the house's word on a sighting is a fact, not only a stage
note — a `camera.person_seen` while April is home and nobody is expected casts
`sighting.identified = April` on the place (`assumed`, 0.95, half an hour, source
`world:household`, caused by the sighting), so the record, the Viewer, and a question an hour
later agree with what the birds were told; and a departure carries the sky — `departure.soon` /
`departure.now` gain `weather` ("Today: Drizzle, high 63°… Rain: this afternoon, 46% chance")
from the forecast facts on `departures.outside` (default `place:outside`), and the stage note
says it, so "leave ten early, it's pouring" is the bird's to say. **Retrieval, and what a
bird said lately** (`0.38.0`, #205 — Phase 9's last slice). The words of the moment (April's
question, the house's stage note) are searched against the mind's *own* memories through the
facts text index, and the `memory.retrieved_in_prompt` (4) best matches ride along beside the
recent ones, whatever their age — "how did the deck go?" three weeks on finds the episode by
its words (0 turns it off). And every percept — a scene offer, a question, a perspective —
carries `recent_lines`: the mind's own last 8 spoken lines from the world's record (`scene.turn`
events with words, the speaker in the payload), across scenes, oldest first, so a bird never
says the same thing twice in other words. `scene.last` said what the *room* said in the last
scene, for an hour; Kenny once said one line in two scenes a minute apart because the second
opened before the first was reduced into it. An older agent ignores the field.

```
curl -X POST https://server.prod.chirpchirp.dev/world/v1/days/2026-09-13/remember
```

**A slow request still finishes** (`0.47.2`, #226). Past the API's time limit (10 s) the
caller is told `504 request_timeout`, but the work runs to its end and keeps its concurrency
permit until then - cancelling it once left a scene saved with Beaky's floor, its offer never
sent and its deadline never set, open for good. And every 30 s the world sweeps open scenes
whose floor deadline (or waiting floor's moment) passed more than a minute ago, moving them on
as their timer would have; one that lapsed more than five minutes ago (found at startup, say)
is closed as `lapsed` instead, so no bird is offered a turn on something said long ago. A crash
or restart between saving a floor and scheduling it is covered too.

**Failures say why** (`0.19.0`). Delivery outcomes and scene performances carry `error_message`
beside `error_code` — Creature Server's own words. A room that cannot be readied for a scene is a
`scene.stage_problem` event with the reason, announced when the scene opens - or, when the
server refuses the streaming session (`0.47.1`), with the first spoken line, which is what opens it.

**Retention** (`0.18.0`, migration v10). The world keeps its raw material for a while and its
memories for years. MongoDB TTL indexes expire: events at `expires_at` (stamped at append —
`event_days` for the story, `cheap_event_days` for measurements and the pacing timers), event
bookkeeping after `processing_days`, timers `timer_days` after they fire or are cancelled,
utterance ingresses (the utterance with the fat percept it produced; the words stay in the
conversation) after `ingress_days`, facts `retired_fact_days` after their `valid_to` (set when
superseded or expired — a current fact never expires), deliveries and stage decisions after
`delivery_days`, closed scenes after `scene_days`. `conversation_items`, `fact_kinds`, and the
memory facts the nightly job will write have no TTL. A window changed in `world.json` is applied
on the next start with `collMod`; rows from before `0.18.0` are backfilled by kind. On a chatty
day the dev world grew about 7 MB.

**The birds sleep** (`0.17.0`). `scenes.quiet_hours` — `{"from": "23:00", "to": "07:00",
"time_zone": "America/Los_Angeles"}` — is when the house does not wake them, with no exceptions:
"Beaky isn't a security system, she's my familiar. I have other alerts that go off at 3am." Events
in the window are recorded and are the morning's story; cooldowns are untouched, so the first thing
after seven may speak. Without the key the house may speak at any hour. Quiet hours silence the
house's *initiative*, never a bird's *reply*: April's words at 3 AM — `@beaky`, "Beaky, …", or
the room — are routed exactly as at 3 PM and answered aloud if she is home. April: "If I
at-mention a bird they should be allowed to respond out loud during quiet hours because I
specifically asked them to."

**Every rule may speak** (`0.16.1`). Each `open_on` rule has its own cooldown, so a walk to the
carport — the front door, then its camera, then the driveway's, then the carport's — opens four
short scenes in forty seconds, and Beaky treats them as one event on her own ("I suspect one
mysterious person is making a grand tour of the cameras"). April wants each of them: "If I'm at
home and watching TV I want to know that someone's out there sooner rather than later."
`scenes.house_gap_seconds` (default 0, off) is there for a quieter house: the least time between
any two scenes the house opens; the events inside a gap become the story the next scene is told.

**What facts mean** (`0.16.0`). The world keeps a glossary, `fact_kinds` (migration v9): one
document per predicate with its `meaning`, seeded at every start from `WorldFacts.meanings` for
any predicate the store lacks and never overwriting one already there. Every percept and floor
offer carries `fact_meanings` for the predicates in its `world_facts`; the mind renders facts
generically and reads the glossary, so a new kind of fact needs a sentence of meaning, not a
phrasing. `GET /v1/fact-kinds` lists them; `PUT /v1/fact-kinds/{predicate}` with
`{"meaning": "…", "updated_by": "wizard:april"}` rewords one (the Viewer's Meanings mode).

**The story behind the facts** (`0.15.0`). Every percept and floor offer carries
`recent_happenings` beside `world_facts`: the storyworthy events (`door.*`, `camera.*`,
`motion.*`, `person.*`, `house.*`, `facts.given`; never heartbeats, timers, or measurements) of
the last fifteen minutes for the same subjects the facts cover — the character, the speaker,
the region, everyone present, and the region's `places` — oldest first, thirty at most, each
with the world's own sentence where it has one. The mind reads the story in order and draws its
own conclusions; the Viewer's timeline shows "saw N" beside "knows N".

**Scenes the house opens are short** (`0.14.0`): `scenes.house_maximum_turns` (default 3 since
`0.16.2`; April: "she can have others join her, but no more than three turns") caps a scene whose
trigger is a world event — Beaky's remark and a reaction or two, not a twelve-turn debate about a
visitor. If the lead's mind is silent or fails, the room still hears the event: the
world takes the trigger sentence as her line and marks the turn `fallback: true` (the MQTT agent's
`fallbackSpeech`, moved to where the floor is).

**Casting a fact.** Anyone may tell the world something by posting a `facts.given` event:

```
curl -X POST http://fuzzball:8001/world/v1/events -H 'Content-Type: application/json' -d '{
  "type": "facts.given", "occurred_at": "2026-09-13T20:00:00Z",
  "source": {"id": "wizard:april", "kind": "person"},
  "subject_ids": ["person:jesse"], "epistemic": {"type": "reported", "confidence": 1},
  "payload": {"subject_id": "person:jesse", "predicate": "visitor.expected",
              "value": "this afternoon, to look at the deck", "valid_for_seconds": 21600}}'
```

`valid_for_seconds` or an ISO `valid_to` gives the fact an expiry; without one it stands until
superseded. `world.json`'s `facts` list is the same thing, cast at startup and never expiring.

**The floor is paced to the room** (`0.11.0`). Composing is fast and speaking is slow: a
twelve-turn scene generates in seconds and plays for a minute, and with the next floor offered
the moment a line's text landed, the birds ran far ahead of what anyone had heard (the
server's trace showed sentences waiting up to twenty seconds in the playback queue behind
lines already composed). The world now keeps `spoken_until` — its estimate of when the room
will finish everything queued — and offers the next floor `turn_lead_seconds` (default 2)
before that, through a `scene.floor_ready` world timer; the scene shows `pending_floor` in
the meantime. Each bird therefore reacts to what was actually just heard, the scene runs at
conversation speed, and April can get a word in.

The estimate is `sentence_seconds` per sentence plus the characters at
`characters_per_second` (`0.12.0`). Those defaults — a third of a second and twenty a
second — were fitted to Creature Server's rendered frame counts for a real scene and land
within a tenth of a second of ElevenLabs' actual audio; the earlier words-per-second guess
ran a quarter slow, so every hand-off carried a second of dead air. The lead covers the next
bird's first-sentence latency and the render; a line that arrives early simply queues behind
the one playing (the server plays a scene's sentences in order), so a generous lead costs only
that April's interjection may land after the next line is composed. An answered floor's
deadline is withdrawn, so `scene.floor_expired` means a real pass, never a phantom.

Voices differ. Kenny's drawls at about eleven characters a second where Beaky's and Mango's
run twenty, and at the default pace the world thought his lines were half their length — by
the twelfth turn the birds were fifteen seconds ahead of the room again. `scenes.voices`
gives a character its own pace (`0.13.0`):

```json
"voices": {
  "character:kenny": { "characters_per_second": 13, "sentence_seconds": 0.4 }
}
```

To measure a voice, take Creature Server's `StreamingAdHocSession.sentence` spans in
Honeycomb: `animation.frames` × 20 ms is the audio length, `sentence.length` the characters;
fit seconds = `sentence_seconds` + characters ÷ `characters_per_second`. Err on the fast side:
April would rather the birds run a touch ahead than leave air between lines, and the 2 s lead
keeps about a second queued either way. Creature
Server reporting real play times (creature-server#192) will replace the estimate.

A voice cue (`[sighs]`, `[choked up with happiness]`; `0.66.0`, #270) is performed, not read,
so its letters are no measure of its length:

- **How a cue is counted.** The estimate counts a line's *words* and adds `scenes.cue_seconds`
  (default `0.75`) for each cue.
- **Why a flat figure.** Measured on Beaky's voice, a cue adds 0.04–1.5 s, about 0.6 s on
  average, with the performed sounds (`[yawns]`, `[clears throat]`) the longest.
- **How the World records a cued line.** A piece or line may carry its cue, and the World splits
  it:
  - The room hears it as written: the performer and the `scene.turn_piece` event get it as is.
  - The turn's `text` and its conversation item hold the words only.
  - The line as performed is kept beside them as `performed`, on `SceneTurn` and on
    `ConversationItem`.

  A room reply's intent carries `performed` the same way. The Communicator, the minds, the
  memory job and search all read the words; the Viewer shows `performed`. A line that was only
  a cue said nothing, and is a pass.

**A line may arrive sentence by sentence** (`0.9.0`, #175): a mind with a streaming model
submits `{ "text": "Not quite, Kenny.", "piece": 0 }`, `{ …, "piece": 1 }`, … and finally
`{ "text": null }` (or a last sentence with no `piece`) for "that was the whole line". Each
piece is spoken the moment it lands (`scene.turn_piece`; the streaming performer sends it as
a `dialog-stream` turn — creature-server#192 asks for a `continues` flag so consecutive pieces
keep the pose and prosody), the floor's deadline moves out by `floor_seconds` with each, a
stale floor timer is ignored, a retried piece is a `duplicate`, and the pieces are joined
into one turn — recorded once — when the line is done. A line that goes quiet becomes the
line so far when the floor expires. This is what lets a frontier model's longer line start
playing after its first sentence instead of its last.

Two ways to the room, chosen by `scene_performance`:

- **`streaming`** (default; Creature Server 3.46.0+, creature-server#186): with the scene's
  first spoken sentence (`0.47.1`, #224 - a scene nobody speaks in opens nothing, so it leaves no
  exchange stuck at "streaming"; opening costs that line ~60 ms) the world opens a
  `dialog-stream` session for the participants on the **stage the region maps to** (`regions.<region>.stage_id`; the server needs placements so the birds look at each
  other), sends each spoken turn the moment it is composed — it plays ~2 s later while the next
  bird is still thinking — and on close calls `finish`, which waits for the last turn to play
  and stitches the exchange into one ad-hoc animation (recorded as the performance). Turns are
  single-voice renders. If the session cannot be opened (a controller offline, a participant not
  placed on the stage, no stage mapped for the region) the scene falls back to the complete
  render below, so it is still heard.
- **`complete`**: the closed scene is rendered as one jointly conditioned performance through
  the ad-hoc dialog pipeline (`POST /api/v1/animation/dialog`, `persistence: "adhoc"`,
  autoplay); the server's job ID is recorded as `queued`. Slower to start, but the voices react
  to each other in tone.

Each character speaks through the creature its mind logged in with. Without `creature_server`
configured the scene is recorded as `abandoned` with `creature_server_not_configured`, visible
in World Viewer's Scenes panel, never lost. A scene with no words is `abandoned` without a
render. Events: `scene.opened`, `scene.turn_offered`, `scene.turn`, `scene.closed`,
`scene.performed`.

```json
{
  "creature_server": { "url": "https://server.prod.chirpchirp.dev" },
  "scene_performance": "streaming",
  "regions": { "region:home": { "stage_id": "0300c6eb-bbc8-4f31-9ffb-f46501d9c5d4" } },
  "scenes": { "floor_seconds": 8, "maximum_turns": 12, "maximum_spoken_seconds": 90 }
}
```

**The packaged `world.json` is April's real configuration** — Creature Server's URL, the
assumed presence, `region:home` with its stage and places, the given facts — so that when an
upgrade changes the file and dpkg asks which version to keep, either answer works. (On
2026-09-12 the package's copy won and it had no `creature_server`; every scene then failed
with `creature_server_not_configured` until the block was put back.) Stages come from
`GET /api/v1/stage` on Creature Server. The packaged `world.json` maps
`region:home` to **Mainstage** (`0300c6eb-bbc8-4f31-9ffb-f46501d9c5d4`), which has every bird
placed on it; the characters' new building will get its own region and stage when it exists.

### Facts: what the world knows

From `0.7.0` the world turns what it sees into **facts** (`fact` records: subject, predicate,
value, epistemic state, validity window, provenance back to the event) through pure reducers
run on the authoritative event loop, and tells the minds about them. The first reducers:

| Event | Fact | Epistemic |
| --- | --- | --- |
| `character.logged_in` / `logged_out` | `character:<x>` `presence.region` = `region:home` (or `null` on logout) | observed, 1 |
| `character.logged_in` with `pronouns` (the mind's persona, `0.7.2`) | `character:<x>` `identity.pronouns` = `he/him`; outlasts the login | observed, 1 |
| `presence.assumed` (announced from `presence.assumed` in `world.json` at startup, idempotent) | `person:april` `presence.state` = `home`, `presence.physically_audible` = `true` | assumed, configured confidence |
| `scene.performed` | `region:home` `scene.last` = trigger and lines, valid for one hour; its meaning (`0.27.3`) tells a mind it is a record of words, not of facts, and that a question asked again gets a fresh answer | observed, 1 |
| `facts.given` (each entry of `facts` in `world.json`, announced at startup, idempotent; `0.7.3`) | as stated, e.g. `person:polly` `person.description` = `April's sister` | reported, 1 |
| `door.locked` / `door.unlocked`, `door.opened` / `door.closed` (from `creature-house`, `0.8.0`) | `place:<door>` `door.lock` / `door.state` | observed, 1 |
| `motion.detected` / `motion.cleared` | `place:<room>` `motion.active` (true for ten minutes) | observed, 1 |
| `camera.person_seen` / `vehicle_seen` / `animal_seen` | `place:<camera>` `seen.person` / `seen.vehicle` / `seen.animal`, ten minutes | observed, 1 |
| `camera.watching` (`0.8.2`) | `place:<camera>` `camera.watching` = true, so nothing seen is a fact | observed, 1 |
| `person.arrived` / `person.left` | `person:<x>` `presence.state` = `home` / `away` — **supersedes the assumption; the router reads it first** | observed, 1 |
| `environment.measurement_changed` | `place:<x>` `environment.<predicate>` = number; with `valid_for_seconds`, for that long | the event's own (the house's are observed, 1) |
| `environment.measurement_changed` `light_trend` (the world's daylight rule, `0.47.0`) | `place:outside` `environment.light_trend` = `brightening` / `steady` / `dimming`, the newest light reading against the oldest of the last half hour, for 45 minutes - so it lapses overnight | inferred, 1 |
| `daylight.dusk` / `daylight.dawn` (the daylight rule, `0.47.0`) | none - a happening: the light fell through 100 lux after noon / rose through it before, once a day each, `lux` in the payload. Dusk is in the packaged `consider_on` (hourly cooldown), so the lead may remark on nightfall; dawn opens nothing unless a `consider_on` line names it | inferred, 1 |
| `house.scenes_offered`, `house.scene_requested`, `house.scene_activated` | `house:<x>` `house.scenes`, `house.scene_requested` (two minutes), `house.scene` | observed, 1 |
| `game.scheduled` / `game.started` / `game.scored` / `game.score_corrected` / `game.possession` / `game.reviewed` / `game.penalty` / `game.first_down` / `game.final` (from `creature-house` 0.6.0's Team Tracker mapping, `0.65.0`, #269) | `team:<x>` `game.next` / `game.playing` / `game.last`: the game (opponent, home or away, `kickoff` and `when` in words in the World's time zone). `game.playing` has the score and the clock as of the last score or correction. A final has both scores, `result`, and `ended_at` / `ended` when the house saw the whistle. A game under way ends `game.next`; a final ends both others. **On no bird's page**, named or not: April asked that the sports stay out of the envelope, so a bird finds them with `search_world` / `query_entity`. Never a happening. The packaged `consider_on` asks the lead about each `game.scored` and `game.score_corrected` (three-minute cooldown, in the lead's room) | observed, 1 |

`facts` in `world.json` is for things April simply states until a source can observe them —
who a person is, mostly — and is deliberately thin: a `person.description` is phrased to the
minds as "Polly is April's sister. That is all you know about Polly; do not make up more."
Details (where she lives, her birthday) should come from the address book through the
Information Bridge, which will supersede these.

```json
"facts": [
  { "subject_id": "person:polly", "predicate": "person.description", "value": "April's sister" }
]
```

A newer fact about the same subject and predicate **supersedes** the older one: the old
document gets `valid_to` and `superseded_by`, so `GET /world/v1/facts` and the Viewer's Facts
panel always show the current world and the history stays queryable. `regions.<region>.places` lists the places
(and the house) whose facts the characters in that region are told about. The world also
**sweeps expired character sessions** every 15 s and announces the logout itself, so a mind that died
without saying goodbye leaves the room in the facts too.

Every percept a mind receives carries `world_facts`: the current facts (newest first, at most
40) whose subject is the addressee, the region it is in, everyone logged into that region, or
the speaker. `PersonUtterancePercept` gets them at ingress and `SceneTurnOffer` gets them with
each floor offer, so both are in the event payload and visible in the Viewer's Mundane view —
the Timeline row shows **knows N** for any percept that carried facts. Minds never fetch facts;
they are told (`docs/facts-and-personas-plan.md`).

### Local Debian builds under the upgraded Docker Desktop

After Docker Desktop's 2026-09-11 self-update (engine 29.7.2, kernel 7.0.12-linuxkit),
`./build_debs.sh --arch amd64` hangs inside the container: `swift-build` parks in a mutex wait
with defunct `git` children under Rosetta, sometimes on the first product, sometimes the second.
The same kernel refuses to run MongoDB 8.3 (`SERVER-121912`; only kernels 7.0.14+ are fixed).
Until Docker ships a newer kernel, take Linux packages from the `build-deb` GitHub Actions run
for the commit (`gh run download <run-id>`), and run the local MongoDB replica set on `mongo:7`
(`docker compose -f compose.creature-world.json -f <override with image: mongo:7 and its own
volume> up -d`).

### MongoKitten fork

`Common/Package.swift` pins MongoKitten to the `opsnlops/MongoKitten` fork (tag
`7.16.3-opsnlops.1`, branch `fix/end-cursor-spans` on top of `7.16.3`) until the change lands
upstream. Upstream
starts a `Find<…>` / `Aggregate<…>` / `ListIndexes<…>` / `ListCollections` span for every cursor
operation and never ends it, so in Honeycomb every `MongoKitten.Find<…>` and `.getMore` span in a
World trace hung from a parent that never arrived. The fork makes the cursor own that span and end
it when the cursor is exhausted, closed, or released. Move the pin back to
`orlandos-nl/MongoKitten` once a release contains the fix.

### Database isolation

The database name is always `creature_world`. Creature Server uses `creature_server`; the two
services do not share a database merely because they live in related repositories or participate
in the same workshop system.

Creature World rejects a MongoDB URI that omits the database or selects any database other than
`creature_world`. This guard prevents an operator from silently writing world state into another
service's database.

### Startup during an outage

MongoDB availability is a readiness dependency, not a process-liveness dependency:

1. Creature World resolves and validates its configuration.
2. It attempts the initial MongoDB connection and schema preparation.
3. If MongoDB is unavailable, it logs a warning and continues starting the HTTP server.
4. The background persistence service retries on a five-second cadence.
5. When MongoDB returns, Creature World reconnects, ensures the schema, logs the recovery, and
   becomes ready without a process restart.

Connection selection and timeout behavior can add time to the retry cadence. Repeated failures are
logged at warning level with the attempt number so they remain visible at the default log level.

Invalid local configuration remains a startup error. Examples include an invalid port, malformed
MongoDB URI, or a URI selecting the wrong database. Authentication, connectivity, or schema
preparation failures leave the running service unready until they are corrected.

### Health semantics

`GET /world/v1/health` is a readiness check:

- HTTP 200 with `status: "ok"` and `mongodb: "ok"` means the required schema record is readable.
- HTTP 503 with `status: "unavailable"` and `mongodb: "unavailable"` means callers must not send
  work that depends on persistence.

Two versions ride along, and they are different things (`0.62.0`):

- `schema_version` is the **wire contract**: the version every event, fact, and request carries
  (`WorldSchema.currentVersion`, 1). It changes only when a shape breaks older readers.
- `migration_version` is the **database**: the newest migration recorded (18,
  `whispered_facts`, since `0.64.3`; 17, `whispers`, since `0.64.2`). Ready means the database holds this build's newest migration, so it is
  present only with `mongodb: "ok"`. A World older than 0.62.0 does not send it.

An HTTP 503 does not mean the process should be restarted. Supervisors should use process exit for
liveness and `/world/v1/health` for readiness. This distinction allows Creature World to survive a
MongoDB restart or temporary network outage and recover in place.

Example unavailable response:

```json
{
  "status": "unavailable",
  "schema_version": 1,
  "build_version": "0.6.2",
  "service": "creature-world",
  "mongodb": "unavailable"
}
```

### Collections and indexes

Schema migrations 1 through 8 establish the following collections and indexes (5:
`character_stage_decisions` with a TTL; 6: `character_sessions`; 7: `scenes`; 8: the
`predicate_subjects` index on `facts`):

| Collection | Purpose | Important indexes |
| --- | --- | --- |
| `world_events` | Immutable accepted world events | Unique `event_id`; unique `world_sequence`; unique source ID plus source event ID when present; event type/time; subject IDs |
| `world_event_processing` | Durable completion markers for accepted events | Unique event ID in `_id` |
| `world_counters` | Atomic sequence allocation | `_id: "world_sequence"` counter document |
| `facts` | Durable facts and current-state reads | Unique `fact_id`; active facts by subject, predicate, validity, and supersession; `predicate_subjects` (predicate, supersession, validity, subject) for "who does the world describe?" |
| `timers` | Durable simulator timers | Unique `timer_id`; recoverable timers by status and due time |
| `source_checkpoints` | Per-source cursor or checkpoint state | Unique `source_id` |
| `utterance_ingresses` | Durable, idempotent person-utterance processing records | Unique utterance ID |
| `conversation_items` | Canonical conversation history shared by clients and characters | Unique item ID; conversation/time/item order |
| `character_deliveries` | Durable delivery decision and outcome for each character turn, keyed by `response_id` | Unique `decision.attempt_id`; conversation/time order |
| `schema_migrations` | Applied Creature World schema versions | Migration version in `_id`; current migration is 8 |

The migrator is idempotent and runs whenever a connection is established. Writes use majority write
concern.

MongoKitten represents BSON documents and arrays with the same `Document` type and distinguishes
them with `isArray`. Creature World therefore reconstructs dynamic `WorldJSONValue` payloads at
the repository boundary instead of relying on MongoKitten's permissive Codable decoder, which can
discard object keys or mistake arrays for objects. Event, fact, timer, and source-checkpoint tests
cover nested objects and empty arrays. Typed person-utterance percepts are decoded again after a
MongoDB round trip, not merely compared before persistence.

Event ingestion is idempotent in two ways:

- Reusing an `event_id` returns the event already accepted.
- Reusing a source ID and source event ID returns the event already accepted.

The second check asks for the source event ID as `{"$eq": id, "$type": "string"}` (`0.75.5`, #299).
Its index, `source_event_unique`, is partial on string IDs, and MongoDB uses a partial index only
when the query states the index's condition. Without the `$type` the check scanned all of
`world_events` for every event: about 180 ms by November 2026, and growing with the log.

`world_sequence` is allocated atomically and is unique and increasing. It is not promised to be
gap-free: a sequence may be allocated before an insert loses a deduplication race or fails.
Consumers must order by the value, not infer missing events from a gap.

Current facts are records where both `valid_to` and `superseded_by` are null. They are stored in
MongoDB, so reconnecting or restarting Creature World does not erase the current world state.

### Durable time and timers

Domain code uses the injected `WorldClock`; it does not read wall-clock time directly. Production
uses `SystemWorldClock`. Deterministic tests and future replay use `ManualWorldClock`, whose time is
advanced explicitly and whose sleeps are cancellable. Timer tests never wait for real time.

Timer IDs are stable semantic keys such as
`timer:calendar-event-123:departure-due`. Scheduling the same key again replaces its pending
definition, so a changed due time does not leave the old wake-up active. Canceling is conditional:
only a pending timer can transition to `canceled`.

A firing uses this durable lifecycle:

1. Atomically transition the matching timer occurrence from `pending` to `firing`.
2. Submit its semantic event through the authoritative `World` actor.
3. After durable event acceptance and reduction, transition that occurrence to `fired`.

The emitted event uses the timer ID and due-time milliseconds as its stable source identity. If the
process stops after event acceptance but before the final timer update, startup recovery finds the
`firing` timer and submits the same source identity again. The immutable event log deduplicates that
retry, after which the timer can safely become `fired`. Overdue pending timers follow the same path
when MongoDB first connects or reconnects. The event records `timer_id`, `scheduled_for`,
`fired_at`, and nonnegative `lateness_ms` alongside the timer's semantic payload and provenance.

Recovery is bounded to 10,000 active timers per process. A larger set prevents readiness rather
than allocating an unbounded collection. In-memory waits are canceled during replacement,
cancellation, database disconnect, and graceful shutdown; MongoDB remains the authoritative timer
state.

## Authoritative event processing

One `World` actor is the serialization point for accepted events and deterministic reducers.
**No reducers are registered yet**: every accepted event is persisted, sequenced, and published,
but none currently produces a fact, so the `facts` collection stays empty until the first
presence reducer (VW-006) lands. Beaky's mind therefore reasons from the conversation alone. An
acceptance joins an ordered work chain, but MongoDB and fact persistence run in concurrent tasks
outside the actor. The actor therefore remains responsive while storage is suspended without
allowing a later event to overtake an earlier event.

Processing is append-first:

1. Append or deduplicate the root event and assign its authoritative sequence.
2. Run matching reducers in registration order.
3. Upsert changed facts and append derived events with `caused_by` provenance.
4. Publish ordered, at-least-once deltas to subscribers.
5. Mark the causal batch processed from descendants back to its root.

The processing marker distinguishes delivery deduplication from completed reduction. If fact
persistence or derived processing fails after event acceptance, resubmitting the same event runs
the unfinished deterministic work again. Fact upserts and deterministic derived event IDs make
that retry idempotent. Deltas are published before completion markers, and descendants are marked
before the root. If a marker write fails, a retry may therefore republish a delta but cannot hide a
previously completed descendant. Subscribers must treat event IDs as idempotency keys and obtain a
fresh snapshot after reconnecting; an in-memory delta is not a durable acknowledgement.

A marker lives `processing_days` (7); the event lives 90. So a duplicate received longer ago than
a marker lives counts as processed, whatever the markers say (`0.64.1`, #259): its marker
expired, the event wasn't left unreduced. Before that, the same events sent again after a week
were reduced again, and their first day's facts were laid over newer ones. That meant the
World's startup announcements on every restart, and the house's snapshot of a person after its
own restart. On 2026-10-22 a deploy turned April's observed presence back into the 13 September
assumption, and inverted the replaced fact's interval.

**The announcements fill a blank, never cover evidence** (`0.64.7`, #260). Once an event itself
expires (90 days), a restart's announcement is a new event. The first, from 2026-09-13, would
have gone around 12-12. `StartupAnnouncer` now casts:
- an assumption only for a person whose `presence.state` is unknown or itself assumed, so a
  changed assumption still replaces an older one;
- a configured fact only where the current one, if any, is the configuration's own
  (`world:given-facts`).

Whatever the house saw, a bird was told, or the World inferred stays. The skips are logged as
"Startup assumptions left to the evidence".

Reducers are synchronous and side-effect-free. They may calculate facts and proposed derived
events, but they cannot suspend for MongoDB, HTTP, model inference, or other external I/O. Those
operations belong outside the actor and return their results as later world events.

### Resource limits and subscriber behavior

The actor enforces finite defaults of 1,024 pending acceptances, 1,024 derived events in one causal
batch, 256 live subscriptions, and 256 buffered deltas per subscriber. These limits prevent a
stalled database, erroneous reducer, or collection of slow subscribers from growing memory without
bound. A full ingress queue rejects new work before acceptance. A causal batch over its derivation
limit fails while its root remains retryable. Excess subscriptions are rejected, and a subscriber
that falls behind is disconnected with an explicit resnapshot error; the service never silently
presents a lossy delta stream as complete.

### Event-processing telemetry

Creature World follows the same instrumentation style as `LocalLLMHealthCheck` in
`creature-agent`: metric instruments are initialized with the processing component and async work
is wrapped in semantic `withSpan` operations. The actor emits `world.event.accept` and
`world.event.process` spans. The off-actor task preserves task-local trace context, so the process
span remains a child of acceptance and its upstream caller.

Span attributes are restricted to controlled event, source, sequence, disposition, and lag fields.
Event payload values are never attached. Metrics cover received, accepted, rejected, duplicate,
processed, and failed events, queue depth, subscriber drops, and event lag. The HTTP boundary
extracts W3C `traceparent`, `tracestate`, and `baggage` context. Event ingress also persists a valid
incoming W3C context in the canonical envelope when the sender did not provide one there.
Malformed context is rejected before acceptance. The actor's task boundary is tested not to break
the active context.

**Who kept a fact, and finding it again** (`0.49.0`, #229, `docs/durable-learning-plan.md`).
Every fact carries an `origin`: the source of the event it came from - `mind:beaky` for what a
bird kept, `bridge:contacts` for the address book, the event's source for a retraction's
ending. The producer is still the reducer that cast it. Migration 14 backfills `origin` from
each fact's event (events are kept 90 days, longer than the world has run) and marks
`origin_unknown` where the event is gone; the index `fact_origins` serves the query. Beside the
newest thirty facts, a mind's page now carries up to `memory.facts_retrieved_in_prompt` (6)
learned facts the words of the moment call up by the text index - kept by a mind (origin
`mind:` or `librarian:`; never the Bridge's calendar or mail), non-memory, never world-only - so a month-old `flight.hardest_part` is in view when April talks about landings. For the
librarian: `GET /v1/facts?origin_prefix=mind:` (every current fact a mind kept, memories aside,
paged; not combinable with `subject_id` or `predicate_prefix`), `GET
/v1/facts/overwritten?origin_prefix=mind:&since=<ISO>` (what a later keeping replaced since
then, with what replaced it; an ending is not an overwrite), and `GET /v1/filings` (the newest
`memory.filed` events, the librarian's nights).

**Thirty facts worth reading** (`0.50.0`, #231, `docs/page-quality-plan.md`). A mind's page
(`WorldKnowledgeLimits.maximumFacts`, 30, newest first) was filled by recency, and the newest
facts are always the state: on 2026-10-16 Beaky's thirty were 29 sensors, forecasts, pronouns
and rooms, and one thing April had said. Now the page has three parts, and only the last is
capped: **the stage** (`presence.region`, `identity.pronouns` - what the agent builds "Here now"
and names from), uncapped; **the state, folded** - each subject's `environment.*` as one
`environment.now` ("temperature 51.7°F, humidity 89%, light 120 lux, dimming, wind 0 mph, PM2.5
2.7 µg/m³, pressure 1010.3 hPa"; the light's trend rides with the light) and its `forecast.*` as
one `forecast.outlook` (each period's own words; a number only where no words say it). A folded
entry is made for the page and never stored: producer `world/page`, as new as its newest reading,
lasting as long as its shortest, `derived_from` naming every reading. **The thirty** are
everything else: what the birds learned, the door, the TV, presence, sightings. Beside them, as
before, the calendar, the retrieved learned facts, and the memories. `GET
/v1/characters/{id}/perspective?mentioned_in=` serves the page exactly as a mind gets it, for the
World Viewer's Page panel.

**A fuller page** (`0.51.0`, #232): a memory filed on several subjects is handed to a mind once
(the person's copy first), before `episodes_in_prompt` is counted, and retrieval skips one already
on the page; each upcoming calendar event is folded into one `calendar.event` and each reminder
into one `reminder.item`, like the sensors - for the page only, never stored, `derived_from`
naming every field.

**The standing page, and what the words call up** (`0.59.0`, #245,
docs/standing-page-plan.md). The words used to share the thirty with everything else: a name
added its person's facts to the page's subjects, and the newest thirty across all of them won,
so "Is Jesse coming?" pushed ten of Beaky's standing facts off. Now the **standing page** is the
page with no words, exactly, and what the words **called up** is the page with them less the
standing page, beside it. Both are gathered at once. The utterance percept, the scene offer and
the perspective carry `called_up`, the ids of what the words brought; a mind caches the standing
part all day and sends the rest fresh. The house scene the words ask for is always called up. A
**fold keeps its id** across pages now: `fact:page-` and a hash of its subject, predicate and
readings, so the same fold is the same fact on every page. Since `0.59.1` what the words call
up is gathered from what is new in them alone (whoever they name, the kinds asked for, the
fortnight on a time word, the searches), beside the standing page; `0.59.0` gathered the whole
page a second time and added ~200 ms to the live line.

**Where April's phone is** (`0.60.0`, #248, docs/taught-places-plan.md). The house's
`person.located` becomes `person:april location.gps` = `{latitude, longitude, accuracy_m}`,
observed, valid for 30 minutes. It is world-only by nature (`WorldKnowledgeLimits`, beside
`entity.same_as`): never on a page, and `person.located` is in `worldOnlyEventTypes`, so it is
never a happening and never in a mind's `query_timeline`. The birds will be told places, never
points: the places they learn from April come next, then where she most likely is.

**Places April teaches** (`0.61.0`, #248 slice 2). "Beaky, I'm at the dentist" is kept by the
bird as `person:april presence.place = place:dentist`, a link, for two hours.
`PlaceTeachingRule` hears it on the event stream and pins the place where her phone is:
`place:dentist place.geo` = `{"type": "Point", "coordinates": [lon, lat], radius_m, fixes,
taught_by}`, a `facts.given` from `world:places`, inferred, caused by the teaching and the fix,
with no end. Only a mind's keeping teaches, only a `place:` link, only from a fix at most 15
minutes old and accurate to 100 m, and never
while the house says she is `home` (a room taught at home would claim the house's own point).
Taught again within 1 km, the point is the running mean of the fixes and the radius grows to
cover the old circle and the new fix, from 75 m (or the fix's accuracy) to at most 500 m;
farther, the place has moved, and is pinned afresh. One pin per teaching event. `place.geo` is
world-only by nature: never on a page, in a tool, in a bird's glossary, or kept by a mind.
`presence.place` is an ordinary reported `presence.*`: on the page as a link (the place's own
facts follow, one hop), ended by the house's arrival or departure. A rule that cannot pin one
teaching logs it and keeps listening. A still iPhone sends no fix: on 2026-10-22 there were
none for 39 minutes at the dentist and 70 at the gym, so `location.gps` lapses after half an
hour and a place is pinned only when it is taught soon after she arrives.

**Where April is, without being told** (`0.64.0`, #248 slice 3, docs/taught-places-plan.md).
- **The index.** A `place.geo` fact is saved with a `geo` field, its GeoJSON point alone, under
  a `2dsphere` index, `facts_geo`. Superseding a fact unsets it, as it does `search_text`, so
  only current pins are near anything. Migration 16, `place_geo`, gave the pins saved before it
  their point.
- **The query.** `FactRepository.placesNear` is one aggregate: `$geoNear` from her point over the
  current pins, then the places whose `radius_m` plus the fix's accuracy reach her, nearest
  first.
- **The rule.** `PlaceInferenceRule` hears each `person.located`. It skips her at home and fixes
  vaguer than 100 m.
  - **Inside a place:** that place becomes `person:april presence.place`, *inferred*, from
    `world:places`, caused by the fix and the pin, with no end. Its confidence runs from 95% at
    the pin to 70% at the edge of the reach.
  - **Already there** (told or inferred): nothing is cast, so "since" stays when she arrived.
  - **Outside every place:** a current `presence.place` with a pin is ended (a `null`, a second
    long). A told place with no pin keeps its own two hours.
  - **No end by age:** a still phone sends nothing.
- **Coming home or leaving** retracts inferred `presence.*` as well as told ones: the house's
  `FactRetraction` names its `bases`, and the delivery rule's ends only what was told.
- **The page.** A bird sees `presence.place` in the moment's lines: "since 3:40 PM · inferred
  (85% sure)", with the place's facts one hop on, never its point. The meaning of
  `presence.place` now says both ways.

**April moves a place** (`0.63.0`, #258). `PUT /v1/places/{id}/pin` with `{"latitude",
"longitude", "radius_m", "placed_by"}` puts a taught place where she dropped it on the
Viewer's map: a `facts.given` of `place.geo` from `placed_by` (kind `person`, reported), caused
by the pin it replaces. It is built by the same `PlacePin` the rule uses, with the radius held
to 75–500 m (`PlacePlacement.reach`; 30–500 m since `0.76.0`), the fixes and the teacher kept, and `placed_by` added.
Only a Wizard (`wizard:`) may place, only a point on the Earth with a radius in meters (400
otherwise), and only a place the world has pinned (404 otherwise: adding one by hand is not
built). It answers with the cast's acceptance. Then "Keep mine": a teaching within 1 km of a
placed pin counts the fix and the bird but leaves the point and the radius where she put them,
and one farther off pins it afresh, no longer placed.

**The car's GPS over the phone's** (`0.76.0`, #310, docs/car-fixes-plan.md). Hopper's GPS is good
to a few meters; the phone's is often 30–60 m off, too far to tell two shops apart.
- **Whose fix.** A `person.located` whose `source.kind` is `car` becomes `location.car_gps` on
  April, with no end: parked, it is still where the car is. The phone's stays `location.gps`.
  `car.trip_started` and `car.parked` keep `car.driving` (true or false) on the car's id
  (`CarReducer`). The two share the car's source as their `origin`, which is how the World knows
  which car goes with the fix. All three are world-only.
- **Which fix says where she is** (`PlaceFixes.choose`), at the fix's own time:
  - the car's, while its last fix is at most 2 hours old: driving, or parked for a meal or the
    gym;
  - unless the car is parked and a newer phone fix is farther from it than both fixes' doubt
    plus 150 m (she walked off, or someone else drove her);
  - otherwise the phone's, while it is at most 15 minutes old. The car has been off a while, so
    after a flight the phone places her, and teaches places, again.
- **Driving past is not arriving.** While the car drives, its fix can end the place she is at
  but never start one. Arriving comes from the park fix: a car fix up to 2 minutes before
  `car.parked`, whichever of the two arrives first. `PlaceInferenceRule` hears `car.parked` too.
- **Late fixes.** A fix that arrives more than 15 minutes after it was taken is recorded with
  its true time but places no one. The exception is the car's park, when the car has sent no fix
  since and is not driving (signal lost in a garage): it is still true, and places her.
- **Teaching** pins at the same chosen fix. A pin learned from a fix keeps its 75 m floor
  (`PlacePin.taughtMinimumRadius`); one April places by hand may reach as little as 30 m.

**The day's record is the minds' view** (`0.62.1`, #244). `GET /v1/days/{day}` and
`query_day` leave out every world-only kind: the glossary's world-audience kinds (`contact.*`
numbers and streets, the calendar's raw times, order and reminder timestamps) and the kinds
that are the world's by their nature (`place.geo`, `entity.same_as`). The nightly memory reads
this record, and so does a bird that calls `query_day`. On 2026-10-22 it carried both taught
places' points: 14 of the day's 55 `learned` lines go. Far-off calendar entries are still found
from the raw events. Since `0.64.2` (#261) a bird's record holds only the conversation it heard:
`?mind=` over REST, the asking mind's for `query_day`.

**What was told keeps its thirty** (`0.60.1`, #251, docs/standing-page-plan.md). The thirty
are drawn by how they are known: up to thirty of what the world was told (`reported`), the layer a
mind caches all day, and beside them up to `WorldKnowledgeLimits.maximumMomentFacts` (15) of the
moment (observed, scheduled, inferred: the door, the TV, sightings, the last scene), newest
first together. Drawn as one, the moment took the told facts' places: on 2026-10-18 a camera
sighting and the last scene pushed the oldest thing April had said off Beaky's page for a
minute, and every bird rewrote its cache when it left and again when it came back.

**Everyone the world can describe can be named** (`0.59.2`, #246). A name in the words calls up
a person known by April's words (`person.description`) or the address book (`contact.name`), as
well as one known by a relationship. Before, only people with a `person.relationship` could be
named: storing "no relationship" in a dictionary of optional relationships removed the person
instead. On 2026-10-17 that hid 2 of the 11 people the world knew.

**The day record, trimmed** (`0.57.0`, #242, docs/day-record-trim-plan.md). `GET
/v1/days/{day}` is the record as the nightly memory sees it, and it no longer repeats itself: a
cast fact is a `learned` line, never also a happening; `learned` leaves out the minds' own
memory writes; the folded families (`forecast.`, `environment.`) keep each subject and
predicate's last value from a source. On 2026-10-16 the happenings went from 1,038 to 87 and
`learned` from 664 to 111.

**Orders become history** (`0.56.0`, #234, docs/order-history-plan.md). Every minute, beside
the delivery sweep, `DeliveryRule.settle` ends the orders the mail has finished with: delivered
more than three days ago, or shipped or placed with no further word for two weeks, by the
mail's own date (`order.updated_at`). Each is one `order.settled` event from `world:orders`
(`status`, `last_heard`, `reason`), keyed by the status fact it settles; `OrderReducer` ends
every reported `order.*` fact on the order, and they stay on the record as history. At most
100 per pass.

**What each scene is** (`0.55.0`, #241, docs/house-scene-descriptions-plan.md). `house_scenes`
holds a line per scene and whether a bird may ask for it. The packaged config's
`"house_scenes": {"Sleepy Time": {"description": "…", "askable": true}}` is written at startup
as `world:draft`; a changed draft replaces a draft, never an edit from the Viewer
(`PUT /v1/house/scenes/{name}` with `{description, askable, updated_by}`).
`GET /v1/house/scenes` lists every offered scene with its note, plus described scenes the
house dropped (`offered: false`). `/v1/house/asks` now sends only offered, askable scenes, with
a `descriptions` map, and the guard refuses a set-aside scene. On the first live run, "make it
cozy" offered Sleepy Time, which only dims the outside lights; with the descriptions it offers
Low Key or Lazy Afternoon.

**The bird asks the house** (`0.54.0`, #240, docs/house-tag-plan.md). An experiment. With
`"house_asks": "mind"`, the word rule (`SceneRequestRule`) no longer runs when April speaks.
The bird answering her decides: `GET /v1/house/asks` gives it `{"asked_by", "scenes"}`, and
when she asks for a scene, however she puts it ("make the evening normal"), the bird starts its
reply with `[house: Normal Evening]`. The agent casts `house.scene_requested` from
`mind:<bird>` as soon as the tag arrives, before the first sentence is spoken. The World
accepts a mind's request only in `mind` mode and only for a scene the house offers, rewritten
to the house's own name for it; anything else is refused with a 400. The house adapter checks
it against Home Assistant as before. With `words` (the default), nothing changes and a mind's
request is refused. Tried on 2026-10-16 with the house's 26 scenes on both models: every clear
ask and every mention right; vague ones ("cozy and dim") get a question or a reasonable pick.

**A dropped connection is sent again** (`0.53.1`, #237). A dialog-stream start, or a whole
dialog for Creature Server to render, whose connection closes in under 50 ms is sent again,
twice at most. That covers `remoteConnectionClosed` from a pooled connection, and
`ioOnClosedChannel` or a reset from a fresh one. A failure that fast never reached a handler,
so nothing is done twice. The span carries `http.request.resend_count`. Turns are never
re-sent: one the server did read would be spoken twice. On 2026-10-16 every start in a
four-minute window failed this way, and four of five scenes went quiet.

**Applying a night's filing** (`0.52.0`, #229 Ship 2, `docs/durable-learning-plan.md`). The
librarian proposes (`memory.filed`, watching); April applies from the World Viewer. Two
nights of proposals showed why the World checks each item first: the rewrites were good, but a
*sure* merge put `place:workshop` (the small room in the house) together with the old pole
barn (the new workshop).

- `GET /v1/filings/{event_id}/review` holds each item against the record now. Each gets a
  status and a reason:
  - `ready`
  - `stale`: a fact it names was superseded, expired, or is gone
  - `guarded`, which covers:
    - the protected kinds: `visitor.*`, `presence.*`, `sighting.identified`,
      `house.cameras_quiet`, `house.games_quiet`, `house.hearing_quiet`, `house.games_delay`,
      `identity.pronouns`
    - a kind that already has a meaning
    - a rewrite onto a name that holds a fact it doesn't fold in (keeping it would end that
      fact)
    - a merge that would merge a bird away (a duplicate may be merged *into* a character, as
      `thing:hopper` into `character:hopper`, `0.75.7`, #306)
    - an id already merged
  - `applied`: applied before, from this filing

  A rewrite carries `valid_to`, the earliest end of what it replaces. A merge lists `moves`
  (the facts a mind or the librarian kept on the merged ids) and `stays` (those whose name the
  kept id already holds). Ready items start `checked`, except merges not marked *sure* and merges into a
  character, which April always ticks herself. The
  response includes the named facts as they are now.
- `POST /v1/filings/{event_id}/apply` with `{"rewrites": [0], "retires": [], "same": [],
  "kinds": [2]}` runs the review again and applies only checked items that are `ready` now.
  Everything applied is one `memory.filing.applied` event: source `librarian:beaky` (kind
  `librarian`), caused by the filing, keyed by the filing and the selection so a repeat
  applies once. `FilingReducer` turns it into facts:
  - **A rewrite** is one fact, `derived_from` the event and every replaced fact (so Why?
    walks to them), plus an ending on each replaced name that isn't the new one.
  - **A retire** is an ending.
  - **A merge** writes `entity.same_as = <kept id>` on each merged id (world only, never
    on a page), and moves the `moves` to the kept id: given there, ended on the merged id.

  A filed fact is as old as what it says (`0.52.1`): a rewrite begins when the newest fact
  it replaces began, and a moved fact keeps its age. The page is newest first, and the
  first filing, stamped with the moment of applying, put 22 re-filed facts ahead of the day's
  conversation. Migration 15 dated what 0.52.0 had filed.

  Kinds are written to the glossary, by `librarian:beaky`. The answer is each checked item's
  outcome: applied, or skipped with the reason.
- **A merge redirects.** A mind's `facts.given` on an id with `entity.same_as` is filed on the
  kept id before it's stored, with `redirected_from` in the payload.
- **A mind never keeps the World's own kinds** (`0.60.2`, #255). A mind's `facts.given` on a
  kind for the world's rules (audience `world`: the card's phone, email and address, calendar
  and reminder timestamps, order tracking) or one that is the world's by nature
  (`entity.same_as`, `location.gps`) is refused at the door, beside the house-ask check:
  `refusedKeeping`, a 400, and nothing is stored. On 2026-10-20 Beaky kept `entity.same_as`
  herself for "these two are the same thing": a merge that skipped April's checkbox, moved
  nothing, and left the id "already merged", so the review would guard the real merge for good.
  A Wizard's Forget, the librarian's filing, the house and the Bridge are not minds. The two she
  kept that name a real id stay: April asked for them, and both ids held only memories, which
  no merge moves.
- **Renames** (`0.53.0`, #236). `GET /v1/librarian/kind-candidates` lists every `person:` that
  no address-book fact (`bridge:contacts`) and no `person.*`, `contact.*` or `identity.*` fact
  names a person, and that isn't merged away, each with up to two lines of what is said of
  it. A proposal's `renames` (`{id, to, reason}`) are reviewed as a merge into `to`, which
  may not exist yet. Guarded: a bird, an id the address book holds, or an id already merged on
  either side. Every current fact on the id moves, **memories included**, since the whole id
  was misfiled. `entity.same_as` and the protected kinds stay. A rename starts checked.


**WorldMCP by the MCP conventions** (`0.48.0`, #230): each MCP message is a SERVER span named
for its method and tool (`tools/call query_entity`, `tools/list`), with `mcp.method.name`,
`gen_ai.tool.name` and `gen_ai.operation.name = execute_tool` on a tool call,
`jsonrpc.request.id`, `mcp.protocol.version`, and, on a refusal, the JSON-RPC code as
`error.type` and `rpc.response.status_code`. Its parent is the trace the caller put in
`params._meta.traceparent` (unprefixed, SEP-414): a mind sends its `execute_tool` span there, so
in Honeycomb the bird's look-up and the world's answer are one trace across the two services.
A caller that sends none (Claude, Codex) starts a trace of its own. The histogram
`mcp.server.operation.duration` (seconds, on the spec's buckets) is by method, tool, and
`error.type`. No arguments or results are put on the span: a look-up answers with the world's
facts. The names live in `Observability/MCPTelemetry.swift`, shared with the agent.

Timer operations add `world.timer.schedule`, `world.timer.cancel`, and `world.timer.fire` spans and
counters for scheduled, canceled, fired, recovered, rejected, and failed timers. Attributes contain
only the stable timer ID, semantic purpose, disposition, and lateness; timer payload values are not
attached.

Person utterance ingestion uses the existing `conversation.utterance.ingest` span and records only
stable IDs, source, modality, boundary, and disposition. Conversation text and proxy credentials
are never attached to telemetry. The accepted `PersonUtterancePercept` becomes a typed,
source-idempotent world event so the future character agent consumes the same ordered cognition
pipeline as every other world event.

## JSON and live-stream API

All API JSON uses snake-case keys and RFC 3339 timestamps. Event requests require
`Content-Type: application/json`. Every route begins with `/world/` so ingress can route Creature
World independently from Creature Server. The canonical production health endpoint on the LAN is
`https://server.prod.chirpchirp.dev/world/v1/health`.
`https://proxy.prod.chirpchirp.dev/world/v1/health` provides access from outside the LAN. The
current endpoints are:

| Method and path | Purpose |
| --- | --- |
| `POST /world/v1/events` | Accept one `WorldEventEnvelope`; returns HTTP 202 for a new event or 200 for a duplicate. |
| `POST /world/v1/events:batch` | Accept up to 100 envelopes in request order and return a disposition for each. |
| `GET /world/v1/events` | Read ordered history after `after_sequence`. |
| `POST /world/v1/conversations/{conversation_id}/utterances` | Durably accept one typed `PersonUtterance`; returns 202 when new or 200 when already accepted. |
| `POST /world/v1/conversations/{conversation_id}/responses` | Carry one `CharacterUtteranceIntent` (a Beaky turn) into the conversation. The deterministic router reads fresh presence, persists the canonical item first, then delivers; returns 202 with `disposition: accepted` when this call handled it or 200 with `disposition: duplicate` when the same `response_id` was already handled. |
| `GET /world/v1/conversations/{conversation_id}/items` | Read canonical conversation items in chronological, stable-ID order. Reads forward by default, with `after_item_id`. `order=newest` starts from the newest items and `before_item_id` continues back from an item (`0.70.0`, #282); items in a page stay oldest first, `next_item_id` is the page's oldest item, and `has_more` says whether anything older exists. Asking for both directions is a 400. |
| `GET /world/v1/conversations/{conversation_id}/stream` | Receive an immediate `ready` event followed by live conversation-item notifications over SSE. Reconcile through the items endpoint after connecting. |
| `POST /world/v1/conversations/{conversation_id}/stage` | A mind asks where a turn it is about to produce should be performed: `{ "response_id", "character_id", "recipient_id" }`. The router reads presence once and persists a `CharacterDeliveryDecision` for that `response_id` (expired by MongoDB after five minutes if never used). Asking again returns the same decision; a turn already carried answers `already_delivered` with the record so it is never performed twice. Added in `0.4.0`. |
| `POST /world/v1/conversations/{conversation_id}/performances` | A mind records a turn it performed itself on a staged decision: `{ "intent", "attempt_id", "outcome": { "state": "performed" \| "failed", "provider_reference"?, "error_code"? } }`. The canonical item, decision, and outcome are stored in one step and the item is published to conversation subscribers; returns the same body as `/responses`. A performance the world never staged is refused with 400. Added in `0.4.0`. |
| `POST /world/v1/characters/{character_id}/login` | A mind logs in as a character in a region: `{ "region_id", "instance": { "host", "process_id", "creature_id"?, "version"? } }`. Returns 200 with `disposition: logged_in` (or `renewed` for the same instance) and the session; 409 with `disposition: logged_in_elsewhere` and the session that holds the character. A character is in one region at a time. Added in `0.5.0`. |
| `POST /world/v1/characters/{character_id}/heartbeat` | `{ "session_id" }` keeps the session alive (30 s lifetime); 409 `logged_in_elsewhere` once it has lapsed. |
| `POST /world/v1/characters/{character_id}/logout` | `{ "session_id" }` ends the session and frees the character. |
| `GET /world/v1/characters` | Every character's most recent session (`active`, `expired`, or `logged_out`) — the flock as the world sees it; World Viewer's Characters panel. |
| `POST /world/v1/scenes/{scene_id}/turns` | A mind answers the floor: `{ "character_id", "response_id", "session_id", "text" }` — `text` absent is a pass. 202 `accepted`, 200 `duplicate`, 409 `not_your_turn` (the floor moved on) or `logged_in_elsewhere`. Added in `0.6.0`. |
| `GET /world/v1/scenes` | The most recent scenes (`limit`), newest first: trigger, participants, floor, turns, close reason, performance. |
| `GET /world/v1/scenes/{scene_id}` | One scene. |
| `GET /world/v1/conversations/{conversation_id}/deliveries` | Read the router's record for each character turn — the `intent`, the `decision` (route, reason, the presence it saw), the `outcome` if a sink reported one, and the canonical `conversation_item` — in intent order. Added in `0.3.0` for World Viewer. |
| `GET /world/v1/facts` | Read current facts, optionally filtered by `subject_id`. |
| `GET /world/v1/timers` | Read timers, optionally filtered by `status`. |
| `GET /world/v1/snapshot` | Read the latest sequence plus bounded current facts and timers. |
| `GET /world/v1/stream` | Receive an initial snapshot or resumed history followed by ordered live deltas over SSE. |

History uses `after_sequence`; conversation, delivery, fact, and timer pages use
`after_item_id`, `after_response_id`, `after_fact_id`, and `after_timer_id`. Conversation pages
can also read backward with `before_item_id`.
Every list accepts `limit`, defaults to 100, and permits at most 500 results. Page responses state
whether more results exist and provide the cursor for the next request. A snapshot marks facts or
timers as truncated rather than implying that a bounded result is complete.

Logins are the world's first character presence: `character.logged_in` / `character.logged_out`
world events are emitted (source `world:character-sessions`, subjects the character and the
region), and once any mind holds a character, `/stage` and `/performances` for that character
must carry its `session_id` or they are refused with 409 `logged_in_elsewhere` — the world
never lets two processes be Beaky. A character nobody is logged in as may still be spoken for
by hand.

A character turn is never authored by Creature World; an agent proposes a provider-neutral
`CharacterUtteranceIntent` and the world decides the stage. Presence is `unknown` with zero
confidence unless the world is configured to assume otherwise (see *Assumed presence*), so
without an assumption every turn takes the private Communicator route with reason
`presence_uncertain`. A mind that wants to speak *while* it thinks asks `/stage` first and
performs the turn itself (see the [Creature Agent manual](creature-agent-manual.md)); a turn
posted to `/responses` after a stage decision is routed exactly as that decision said. The
canonical `ConversationItem` is written before any delivery sink runs and is then offered to every
live conversation subscriber regardless of route, so a turn later performed aloud still appears in
Communicator history. The response body is `{ "disposition", "outcome", "conversation_item" }`
(`Fixtures/CreatureWorld/character-delivery-result-v1.json`). If physical speech is ever chosen
before the Creature Server sink exists, the outcome is recorded as `failed` with
`error_code: physical_speech_not_connected` rather than lost.

Flock Communicator writes a typed utterance to its local SwiftData outbox before attempting the
POST. Retries reuse the same utterance ID, so an interrupted request cannot make Beaky hear April
twice. A successful response replaces the provisional local item with Creature World's canonical
item, and history synchronization pages forward from the durable API. Creature World records
April's turn in the ordered world-event pipeline as a `conversation.person_utterance` event whose
payload is the `PersonUtterancePercept` (the utterance plus the newest 100 prior conversation
items — a window, not the whole history — addressed to the character); it does not fabricate a
Beaky response. `creature-agent` in world
mode consumes that event from `/world/v1/stream`, thinks with the local model, and posts Beaky's
turn to `…/responses` — see the [Creature Agent manual](creature-agent-manual.md).

The communicator partitions its SwiftData conversation cache and durable outbox by the canonical
configured Creature World URI. Development, staging, and production history must never be merged,
and an offline utterance queued for one World must never be submitted to another. Rows created by
older communicator builds without a server URI remain quarantined and are not assigned to an
environment by guesswork; the selected server refills its cache from canonical history.

Connect to `/world/v1/stream` without a cursor to receive a snapshot before live deltas. Reconnect
with the standard SSE `Last-Event-ID` header, or `after_sequence`, to receive durable history after
that sequence before live delivery. Subscribe-before-query ordering prevents a history/live race.
A slow subscriber is disconnected with `resnapshot_required`; reconnect without a cursor rather
than continuing from a potentially incomplete view.

Requests are bounded to a 1 MiB body, 100 events per batch, 64 concurrent application operations,
and a 10-second application deadline. Saturation returns `overloaded`, lag returns an explicit
resnapshot event, and unavailable persistence returns HTTP 503. Batch acceptance is sequential,
not transactional; retrying a partially completed batch is safe because event identity makes
acceptance idempotent.

Example loopback ingestion:

```bash
curl --fail-with-body \
  -H 'Content-Type: application/json' \
  --data @event.json \
  http://127.0.0.1:8001/world/v1/events

curl --fail-with-body 'http://127.0.0.1:8001/world/v1/events?after_sequence=0&limit=100'
curl --no-buffer http://127.0.0.1:8001/world/v1/stream
```

## Running in production

### Network exposure

Creature World binds to loopback by default. Set `host` or `SERVER_HOSTNAME` deliberately when a
reverse proxy, container network, or another host must reach it. Creature World's HTTP API is open
and does not authenticate callers, including when bound beyond loopback. Restrict access with the
host firewall and trusted network or reverse-proxy boundary. Use TLS at that boundary; the service
does not terminate TLS itself.

Browser access to the SSE endpoint additionally requires the request's exact `Origin` in
`allowed_origins`. Requests without `Origin`, including native applications, are allowed. Creature
World does not emit permissive cross-origin headers.

Do not expose MongoDB publicly. Use authentication, encrypted connections, and a least-privilege
database user for non-development deployments. Keep credentials out of the checked-in JSON and
`/etc/default/creature-world`; use the host's secret-management facility.

### Debian package

Creature World has an independent package because this repository is a monorepo, not a monolithic
application. Build a release binary for direct testing with:

```bash
./build_world.sh
```

On Linux, `./build_world.sh --static` statically links the Swift standard library. The resulting
binary is copied atomically to `world/creature-world`.

Build the Debian binary packages for both architectures on any machine with Docker — the same
Trixie environment, toolchain, and `dpkg-buildpackage` invocation CI uses — with:

```bash
./build_debs.sh                 # amd64 and arm64, packages land in artifacts/<arch>/
./build_debs.sh --arch amd64    # fuzzball and production are amd64
```

(`./build_deb.sh` is the raw `dpkg-buildpackage` wrapper for a Linux host that already has the
toolchain.) The shared Debian source build produces each monorepo product as a separate binary
package; the Creature World artifact is `creature-world_<version>_<architecture>.deb`. Install
only that package with:

```bash
sudo apt install ./creature-world_0.6.2_amd64.deb
```

The package installs:

- `/usr/bin/creature-world`;
- `/etc/creature/world.json`;
- `/etc/default/creature-world`;
- `/usr/lib/systemd/system/creature-world.service`;
- shell completions for bash, zsh, and fish.

The package does not automatically start the service. Review the configuration, then enable it:

```bash
sudo systemctl enable --now creature-world
systemctl status creature-world
journalctl -u creature-world -f
```

The unit runs with a dynamic user, restarts on process failure, and applies systemd hardening. A
MongoDB outage does not cause a process failure, so systemd leaves the degraded service running
while its internal retry loop reconnects.

**Upgrading restarts an enabled service** (`0.8.0`; #144 — `0.6.1`'s check for an *active*
unit never fired, because `--no-start` stops the unit in `preinst` first): the package's `postinst` calls
`deb-systemd-invoke restart creature-world` when a previous version was installed and the unit
is active, so the new build answers as soon as `apt install` returns. A fresh install still does
not start the service — review `/etc/creature/world.json` first, then `sudo systemctl enable
--now creature-world`. Confirm an upgrade with:

```bash
curl --fail-with-body http://127.0.0.1:8001/world/v1/health   # confirm build_version
```

Graceful shutdown is fast: SIGTERM closes open subscriptions and streams, and the process exits
in well under a second even with clients attached. A contested timer during startup recovery no
longer aborts the MongoDB connect (fixed in `0.2.1`, #138).

## Observability and troubleshooting

Creature World always writes structured logs to standard error, which systemd captures in the
journal. It exports logs, traces, and metrics over OTLP only when
`OTEL_EXPORTER_OTLP_ENDPOINT` is set. The OTLP exporter is not part of the readiness decision, so
a Honeycomb outage does not stop the service or make `/world/v1/health` unavailable.

### Honeycomb

For an interactive development run against Honeycomb's US instance:

```bash
export OTEL_EXPORTER_OTLP_ENDPOINT=https://api.honeycomb.io
export OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
export OTEL_EXPORTER_OTLP_HEADERS='x-honeycomb-team=YOUR_API_KEY'
world/creature-world
```

Use `https://api.eu1.honeycomb.io` instead for Honeycomb's EU instance. Creature World supplies
the service name `creature-world`; `OTEL_SERVICE_NAME` may override it when an intentionally
different name is required. Honeycomb Classic also requires a dataset header:

```bash
export OTEL_EXPORTER_OTLP_HEADERS='x-honeycomb-team=YOUR_API_KEY,x-honeycomb-dataset=YOUR_DATASET'
```

The packaged systemd unit reads `/etc/default/creature-world`, but that package-owned file is for
non-secret overrides. Keep the API key in a separate root-readable environment file managed by
the host's secret-provisioning system:

```bash
sudo install -o root -g root -m 0600 /dev/null /etc/creature/world-otel.env
sudoedit /etc/creature/world-otel.env
```

Put the three `OTEL_` assignments from the development example in that file without `export`,
then add a systemd drop-in:

```bash
sudo systemctl edit creature-world
```

```ini
[Service]
EnvironmentFile=/etc/creature/world-otel.env
```

Apply the change and verify both local operation and telemetry delivery:

```bash
sudo systemctl daemon-reload
sudo systemctl restart creature-world
systemctl status creature-world
journalctl -u creature-world --since "5 minutes ago"
```

Then query Honeycomb for `service.name = creature-world`. The shared HTTPS endpoint is a base URL;
the OpenTelemetry HTTP exporter appends the signal paths for traces, metrics, and logs. Never put
the API key in `world.json`, a command-line option, source control, or diagnostic output. See
[Honeycomb's OpenTelemetry configuration guide](https://docs.honeycomb.io/send-data/opentelemetry/)
for endpoint and header details.

Startup logs identify:

- the Creature World build and schema versions;
- the source of each configuration value;
- the MongoDB targets, database, and TLS state without printing credentials;
- connection and schema preparation attempts;
- the HTTP listen address;
- MongoDB loss and recovery;
- graceful shutdown.

Common checks:

```bash
# Is the process serving HTTP?
curl -i http://127.0.0.1:8001/world/v1/health

# Is the development MongoDB process reachable?
docker compose -f compose.creature-world.json exec mongodb \
  mongosh --quiet --eval 'db.adminCommand({ ping: 1 })'

# Is the development replica set writable?
docker compose -f compose.creature-world.json exec mongodb \
  mongosh --quiet --eval 'db.hello().isWritablePrimary'

# What did the packaged service log?
journalctl -u creature-world --since today
```

If health remains unavailable after MongoDB returns, verify:

1. The URI selects `creature_world`.
2. Every replica-set host in the URI or server response is resolvable from the Creature World host.
3. The replica-set name matches the deployment.
4. Authentication and TLS options are correct.
5. The database user can create indexes, read migrations, and read and write the world collections.
6. Connection or migration failures appear in the Creature World logs.

## Testing the persistence contract

Start the development replica set, then run:

```bash
cd Common
MONGODB_TEST_URI='mongodb://127.0.0.1:27017/creature_world?replicaSet=creature-world&directConnection=true' \
  swift test --filter MongoWorldPersistenceTests
```

The integration suite verifies migrations and indexes, both forms of event deduplication,
concurrent unique sequencing, idempotent fact upserts, fact survival across a reconnect, timers,
source checkpoints, durable ordered conversation ingestion, and API persistence across a complete
application restart. The focused in-process HTTP suite also proves ordered and duplicate event and utterance
acceptance, retry safety across changing transport traces, bounded inputs, non-loopback access,
trace validation, overload, deadlines, SSE origin enforcement, and gap-free reconnect behavior.
**Each run has a database of its own** (`0.64.6`, #247). `MONGODB_TEST_URI` names the server
and its options. Its database is replaced with `creature_world_test_<unix seconds>_<random>`
(`TestDatabase.uri`), which the World accepts beside `creature_world`
(`CreatureWorldConfiguration.isWorldDatabase`).
- **Why:** every run used to write into one `creature_world` and leave its rows. Queries that
  read across a collection (the newest fifty light readings, every order's status, every
  overwritten keeping) then found other runs' rows in place of their own. Tests flaked, and the
  scene opener slowed until the black-box test lost a race (#266).
- **A suite that runs a live World** (the black-box test, the application restart) gets a
  database of its own within the run (`TestDatabase.isolated(_:)`). Its rules sweep everything
  they can see, and its delivery sweep settled another suite's orders mid-test.
- **Cleanup:** a run's databases are dropped by a run more than a day later. The old shared
  `creature_world` is never touched.

Use a disposable development or CI deployment, never production.

### Black-box service test

`CreatureWorldBlackBoxTests` launches the **built `creature-world` executable** as a child process
and drives it over real TCP the way an adapter or World Viewer would: snapshot on a fresh stream,
`202` acceptance and its live `delta`, history by sequence, `200 duplicate_event`, reconnect with
`Last-Event-ID` replaying exactly the missed event and then continuing live, **SIGTERM and
relaunch on the same port**, and history intact afterwards. It is enabled by the same
`MONGODB_TEST_URI` and runs in well under a second:

```bash
cd Common
MONGODB_TEST_URI='mongodb://127.0.0.1:27017/creature_world?replicaSet=creature-world&directConnection=true' \
  swift test --filter CreatureWorldBlackBoxTests
```

It finds the executable at `.build/debug/creature-world`; set `CREATURE_WORLD_EXECUTABLE` when
building with `--scratch-path` or a release configuration. To run it on Linux exactly as CI does:

```bash
docker run --rm -v "$PWD/Common:/src" -w /src \
  --add-host=host.docker.internal:host-gateway \
  -e 'MONGODB_TEST_URI=mongodb://host.docker.internal:27017/creature_world?replicaSet=creature-world&directConnection=true' \
  swift:6.3.3 swift test
```

CI's Linux job runs the whole Linux-capable package suite this way on every push — contract
fixtures, the HTTP API, the Communicator gateway, persistence, and the black-box service test —
not only the persistence filter.

The normal package suite is:

```bash
cd Common
swift test
```

On Linux, the package manifest omits `PlaylistRuntime` because that client-side library uses
Apple's Combine framework. This keeps Creature World's Swift 6.3.3 Linux build and MongoDB tests
independent from Apple-only application code.

## Decision record

These decisions were established during VW-001 through VW-003 and should be revisited explicitly,
not changed incidentally:

| Decision | Rationale |
| --- | --- |
| Swift 6.3.3 and strict concurrency | Creature World is a Swift service in the existing monorepo and uses modern concurrency guarantees. |
| Hummingbird 2.26.0 | Lightweight, concurrency-native HTTP service aligned with Creature World's workload. |
| JSON configuration | Matches the rest of the Creature software and avoids introducing a second configuration format. |
| MongoDB 8.3.8 replica set | Pins development and CI to the selected MongoDB 8.3 line and supports production-shaped write semantics. |
| Dedicated `creature_world` database | Preserves service ownership and prevents coupling to Creature Server's `creature_server` data. |
| MongoDB gates readiness, not process startup | The service remains observable and recovers automatically through database outages. |
| HTTP 503 for unavailable persistence | Load balancers and operators receive an honest readiness signal. |
| Versioned JSON plus SSE boundary | Gives native clients a small durable request/response API and an ordered live feed without coupling handlers to MongoDB. |
| Open HTTP API | Keeps trusted-LAN clients simple; firewall and ingress policy own network access control. |
| Exact browser Origin allowlist | Prevents an arbitrary website from opening an authenticated live stream. |
| Independent Debian package and version | The repository is a monorepo whose deployable products have separate lifecycles. |
| One authoritative `World` actor | Preserves deterministic ordering while concurrent tasks keep persistence I/O outside the actor. |
| Bounded ingress, derivation, and subscription queues | Prevents resource exhaustion and makes overload or resnapshot requirements explicit. |
| Durable processed marker separate from acceptance | Makes failures after append retryable without reducing completed duplicates again. |
| Privacy-safe event spans and metrics from the first actor slice | Keeps causal telemetry connected without copying private event payloads into Honeycomb. |
| Shared periodic health-check lifecycle | Keeps cadence, graceful cancellation, and cleanup consistent while each service owns its protocol-specific health probe. |

Update this manual whenever an implementation change affects configuration, operational behavior,
persistence guarantees, packaging, or recovery semantics.
