# World Viewer Manual

World Viewer is the wizard's window on Creature World: a macOS app that watches a world live and
shows, without a terminal, exactly what the world has sequenced, what it believes, what it has
promised itself, and what it decided to do with each of Beaky's turns. Looking changes nothing. The
few things that do change the world are buttons and edits you make on purpose: Forget, End Now, a
fact's meaning, a scene's description, a place on the map, and applying a night's filing.

Issue: [#101](https://github.com/opsnlops/creature-console/issues/101) (VW-010). Plan:
[`world-viewer-plan.md`](world-viewer-plan.md). Design: [`beakys-world.md`](beakys-world.md).

## Running it

Open `Creature Console.xcodeproj`, choose the **World Viewer** scheme, and run (⌘R). Settings
(⌘,) hold the connection:

| Setting | Meaning | Default |
| --- | --- | --- |
| Conversation | The newest 500 items of the conversation, followed live. The history is served oldest-first a page at a time; before `0.7.1` only the first page was ever read, so a conversation past 500 items froze in the panel | |
| (health corner) | Beneath the world's version: the Information Bridge's heartbeat, green with "heard N minutes ago" while the world holds it, orange with "not heard from since …" once it has expired (`0.7.1`) | |
| Address / Port / Use TLS | The Creature World to watch (fuzzball is `10.69.66.1:8001`; production is `server.prod.chirpchirp.dev:443` with TLS) | `127.0.0.1:8001` |
| Conversation ID | Which conversation the Conversation panel follows | `conversation:april-house` |
| Use Proxy / Proxy Host / API Key | Reach the world from outside the LAN through the ingress proxy; the key is the app-family Keychain item shared with Creature Console and Flock Communicator | off |

The Viewer keeps its own settings (`worldViewer*` keys), so it can watch fuzzball while Beaky
Communicator on the same Mac talks to production. Changing any setting reconnects immediately.

The Viewer needs Creature World **`0.3.0`** or newer for the Conversation panel's delivery
records; everything else works against `0.2.x`.

## What you see

The sidebar lists the panels with live counts, and its footer shows where the Viewer is looking:
the stream state, the World's `build_version` and MongoDB state from `/world/v1/health`, the
latest sequence, and the world URI. The MongoDB line reads `MongoDB ok · contract v1 · migration
15` (`0.21.0`): the wire contract's version, then the newest database migration. It said
"schema 1" before, which read as the database's version; it never was. An older World shows no
migration.

**Stream state** is the World's own vocabulary: *Connecting*, *Live*, *Resuming after N* (the
World restarted; the Viewer reconnected with `Last-Event-ID` and received the gap), *Taking a new
snapshot* (the World sent `resnapshot_required`), or *Retrying: …* with the error.

### Timeline

Every world event, newest at the top, seeded from the snapshot (the newest 2,000 events) and
advanced live from `/world/v1/stream`. Each row shows the world sequence, event type, epistemic
state and confidence, subjects, source, when it occurred, and the **lag** between `occurred_at`
and `received_at` (orange when over two seconds). Rows with a trace context show a small
trace icon; a percept that carried facts to a mind (an utterance or a floor offer) shows
**knows N** — Scry it and the Mundane view lists exactly those facts under `world_facts`. The
search field filters by type, subject, or source.

### Conversation

The conversation as the World holds it — April's turns and Beaky's, newest at the top. Beneath
each of Beaky's turns is the router's **delivery chip**: the route it chose (`communicator` or
`physical_speech`), its reason (`presence_uncertain`, `confidently_away`, `home_and_audible`),
the presence it saw (state, confidence, its basis — `assumed` until real evidence exists —
and audible or not), and the outcome: `performed` when Beaky spoke in the room, `accepted` for
the Communicator, or `failed: <error_code>`. Hover for the attempt ID, decision time, and the
Creature Server animation ID of a performance. A turn spoken in a **scene** never passes the
router: the scene performs its lines together, so beneath it is the **scene chip** instead
(`0.26.1`, #295) — `scene`, why the scene closed (`round_done`, `maximum_turns`,
`interrupted`…), and how it went: `composing`, `rendering`, `performed` once the room heard it,
or `failed: <error_code>` in red with Creature Server's reason beneath. Hover for the scene ID,
when it opened, how many of its turns were spoken, and the performance ID. A bird's turn with
neither chip says so — "No delivery or scene record among those loaded" — because the Viewer
holds the newest deliveries and scenes, not all of them. A turn you said aloud carries **🎙 spoken**
(`0.28.0`, World `0.77.0`, #355): it was turned into text, so a word may have been misheard.
A whisper ("@beaky …") and the bird's answer to it carry
**🔒 whispered with Beaky** (`0.23.1`, World `0.64.2`, #261): it is between April and that bird,
and no other bird hears it, live or at night. A fact a bird learned in a whisper carries the same
mark in the Facts and Entities panels (`0.23.2`, World `0.64.3`, #263): only that bird is handed
it. A line the voice performed with a cue shows the cue in grey italics where it was heard:
*[sighs]* Fine, we'll try again. The Scenes panel shows lines the same way (`0.24.0`, World
`0.66.0`, #270). Only the Viewer shows the cue; the Communicator and the minds get the words.
This panel refreshes whenever the conversation stream announces a new item.

### Characters

The flock as the world sees it: every character's most recent login — active (green), expired
(orange, the heartbeat stopped), or logged out — with its region, the host and pid of the mind
holding it, the `creature-agent` version, **the model the mind is thinking on**
(`local/mistral-nemo`, `openai/gpt-6-astra`; agent `2.61.1`, World `0.7.3`), when it logged in, and its last
heartbeat. The sidebar badge counts the active ones. Refreshed when `character.logged_in` /
`character.logged_out` events arrive and on demand.

### Scenes

Every scene the world has run, newest first: what set it off, who was in the room, who holds the
floor and until when (orange while open), each character's line or pass in order, why the scene
closed, and how it was performed (the Creature Server job, or a red failure code). Refreshed on
every `scene.*` event, so you can watch the floor move between Beaky and Mango as they compose.

While the room is still saying the last line, the scene's header shows in orange who is next
and when the world expects the room to finish. A line still being composed shows in orange under the turns — the sentences the room has
heard so far, ending in "…" — until the mind says it is done and it becomes a turn.

### Facts and Timers

What the World currently believes, and what it has scheduled. Both are seeded from the snapshot
and updated from stream deltas; the toolbar's refresh re-reads them. Since World `0.7.0`,
Facts holds who is logged into which region, April's assumed presence, and the room's last
scene; a superseded fact leaves the list the moment its replacement arrives. When the world
knows nothing, Facts is empty and says so — the Viewer never invents a fact to fill the space.

**Tree** (`0.9.0`) is the same facts as an outline: kind › entity › predicate family › fact —
`person` › `april` › `presence.` › `presence.state = home` — with a count on every branch, so
a glance says where the world's attention is ("person 41, character 30"). The field at the
top narrows the tree to facts mentioning every word typed, in the subject, the predicate, or
the value ("jesse sunday"). A fact's row is the same as on the list, with the same right-click
menu (Show, Why?, Forget); right-click an entity for its page. April: "I want to be able to
browse the facts in a tree."

**Meanings** (`0.2.0`) is the panel's other mode, and Wizard Mode's first cast: the world's
glossary of what each kind of fact means to the minds (`fact_kinds`, seeded by the world from
its own catalogue). Edit a line in place and it is cast on return or when focus leaves; the world
records who reworded it and never overwrites a Wizard's words with its catalogue again. New words
— predicates the world currently believes something under but has no meaning for — sit at the top
waiting to be taught; until they are, the minds see them with no meaning attached. **The
evidence** (`0.9.0`): under every word, what the world holds under it right now — "12 current
facts on 4 subjects · observed · by reducer house" — and, opened, up to eight of them (subject,
value, basis); click one to scry it — and scrying anything opens the Mundane view if it was
closed (`0.9.0`). Also fixed in `0.9.0`: the glossary is loaded with the world's snapshot,
not only on Refresh — before, every word looked new until the toolbar's Refresh was pressed. A memory family's line covers every day's predicate. A
word with no current fact says so. April: "I want to be able to see the details about a fact
so I can make sure I'm assigning the right meaning."

### When a bird learns

A `facts.given` event cast by a mind shows on the Timeline as "Beaky learned: person:jesse
visitor.expected = "Tuesday afternoon, to finish the deck"" in mint, with a **Forget** button
(`0.5.0`): it casts nothing in its place, valid for a second, so the world believes it no longer.

### When a bird looks something up

A `mind.tool_called` event shows on the Timeline as "looked it up: query_entity
{"entity_id":"person:jesse"}" in teal (orange, with the reason, when it failed). The tool's
arguments are shown from `0.26.0` (#294), so a look-up in April's project notebook reads
"looked it up: agent_memory_search {"query":"music creation"}".

### When a bird remembers the day

The nightly memory (`0.6.0`; World `0.22.0`, agent `2.71.0`) shows as "Beaky remembered the day:
5 episodes" in indigo on the Timeline once the job has run (3:30 by default). The episodes
themselves are facts — `memory.episode.<day>.<n>` on each person, place, or bird they concern and
`memory.reflection.<day>` on the bird — and read like any other fact on the Facts tab, under the
`memory.episode` / `memory.reflection` families in Meanings. They carry no expiry; retention never
removes them. **Beliefs** (`0.8.1`; World `0.31.0`, agent `2.73.0`) — what the month's episodes
settled into, `memory.belief.<n>` — show on an entity's page under **Come to believe**, above
**Remembered**; a bird's `self` beliefs are on the bird's own page. Why? on a belief shows the
consolidation run that wrote it; the days it rests on are in its value. **Each bird's own**
(`0.10.0`; World `0.37.0`, #204): a memory belongs to the bird that wrote it
(`memory.belief.kenny.1`), and an entity's page groups them so — **Beaky came to believe**,
**Kenny came to believe**, **Kenny remembered** — one section per bird; a memory from before
they were owned reads as **The flock**.

### Entities

The **Entities** panel (`0.7.0`) is the world one hub at a time: pick any subject the world
believes something about, type an id (`person:jesse`), or right-click a fact anywhere → **Show
person:jesse** (a fact whose value is an entity also offers to show *that*). The page lists the
entity's facts — the ones the birds are handed in the normal colour, world-only ones in grey with
a "world only" tag — links as buttons that open the other entity, what points at this one,
what the birds remember about it, and the last week of its events. Forget works here too. The
Mundane view carries the whole page as the world returned it.

### Audience

Every meaning on the Meanings tab has a picker: **minds** (handed to the birds, the default) or
**world only** (kept and shown, used by the world's rules, never put in a prompt). A phone number
is world only; a birthday is not. The choice is cast into the glossary as a Wizard's word.

### Why?

Right-click any fact — on the Facts tab or an entity's page — → **Why?** (`0.8.0`, VW-011):
a sheet with the fact, then *because the world was told* — each event behind it with its type,
who told the world, when, and its whole payload — then the facts it was derived from and, for
a fact that has been replaced, what superseded it. A `visitor.expected` on the house walks
back to the Bridge's `facts.given` from the mail; a `presence.state` to the house's
`camera.person_seen`; a bird's memory to the day it remembered. The same walk as WorldMCP's
`explain_fact` (`GET /v1/facts/{id}/explain`, world `0.30.1`). A fact the world has already
let go of says so instead of a sheet of nothing.

### Forgetting a fact

Right-click any fact on the Facts tab → **Forget** (`0.6.1`): the same retraction as the
Timeline's Forget button, for any fact the world believes — a bird's memory it filed wrongly, a
learned thing April did not mean it to keep. The fact shows as `null` for a second and then
leaves the list on its own (`0.6.2`): the world sends no delta when a window closes, so the
Viewer keeps its own alarm for the soonest expiry.

### When a bird passes

A pass in a scene shows its reason in grey — "passes: Beaky already asked April", "passes: joke
already landed" (`0.4.1`; agent `2.69.0` gives one on every pass). A scene that closes
`everyone_passed` after a couple of good lines is the design working, not a fault.

### When the house asks

A scene's trigger carries a symbol: April spoke, the house told (`house.fill`), or the house
asked (`questionmark.bubble`). When the lead judged a question not worth a word, the scene
closes as `declined` and the row says who "considered it and stayed quiet" and why; the
Timeline shows the same on its `house.remark_declined` event. A quiet decision is a decision,
shown in grey, never in red.

### When something fails

A turn the room could not speak shows its delivery chip in red with the reason beneath it, in
the refusing service's own words — "Creature 4754fc0e… is not registered with a universe. Is
the controller online?" rather than `physical_speech_start_failed` alone (`0.3.0`; the reason
is recorded by World `0.19.0` and agent `2.67.0`, so older records show only the code). A scene
whose room could not be readied — Creature Server refused the dialog stream — is a red
`scene.stage_problem` on the Timeline the moment it opens, with the reason; a failed performance
shows it under the scene. Every trace icon is a link into Honeycomb for that trace, end to end.
A scene whose floor timer was lost and that the world closed long after (`0.11.1`, world
`0.47.2`, #226) reads **closed: lapsed**.

### Mundane view

### Nightly (`0.11.0`, #218)

The nightly reports, by night. The left column lists every night some bird remembered, newest
first, with the birds that wrote that night. Pick one and the right side shows each bird in turn:
its **letter** to April (the reflection, in a tinted card), then the **episodes** it chose to
remember of the day, most important first, each with its salience (0 to 1), when it happened,
and the subjects it is filed on. An episode the memory filed on three subjects shows once. Click
a letter or an episode for its JSON in the Mundane view; **Refresh** reads the nights again
after a 3:30 AM run. It is built from the world's own memory facts
(`memory.reflection.<bird>.<day>` and `memory.episode.<bird>.<day>.<n>`), read by predicate
prefix, so the world needs nothing new to serve it.

**Kept private** (`0.17.0`, #243). A letter or an episode its bird chose not to share with the
other birds carries a lock ("kept private"). The memories from before the birds could choose
have no mark, so they show the lock too: private is what the birds chose for them.

**The librarian's filing** (`0.12.0`; applying from `0.14.0`, #229). On a night Beaky filed the
record, her proposal sits above the birds' letters: the rewrites (each listing the facts it
replaces), retires, merges ("same thing"), meanings for families, and her questions for you.
**Scry** shows the night's `memory.filed` event.

Each item has a checkbox and a badge, from the World's review of the record as it is now:

- **ready**: it can be applied.
- **April's call**: a merge Beaky wasn't sure of. It starts unchecked.
- **stale**: a fact it names changed since the night.
- **guarded**: it touches a kind with its own rules (visitors, presence, sightings, cameras,
  pronouns), a kind that already has a meaning, a bird, or an id already merged.

**Wrong kind** rows (`0.15.0`, #236) are Beaky's renames: an id filed as a person that isn't
one, `person:rocket-taco → place:rocket-taco`, with what would move. Everything on the old id
moves, memories too.

Only ready items can be checked. Hover a badge for the reason. A rewrite that replaces facts
with an end date says when it will end.

**Apply checked** asks once, then the World checks every item again and applies what still
stands. Afterwards each row reads **applied** or **skipped** (with why), from the World's
answer. What the librarian filed says "filed by Beaky, the librarian" anywhere a fact is
shown, and a merged id's `entity.same_as` (world only) links to the id it became.

Select anything in any panel and the inspector shows it as the JSON the World actually carries
(pretty-printed, keys sorted). Toggle it with the `{}` toolbar button. This is the mundane view
of a spell: the record with the magic taken out, for when you need to see the wires.

**Scry again** in the toolbar drops the connection and starts over with a fresh snapshot.

### Page (`0.13.0`, #231; called up from `0.18.0`, #245)

Exactly what a bird's mind is handed. Pick a bird, type what April might say (or nothing), and
**Read the Page**. The facts are sorted by what they are: what the birds learned, the house and
the world now, the folded sensors and forecasts, the calendar and reminders, memories, and the
stage (who is here, and how to name them), with a count of each at the top. Click a fact for its
JSON in the Mundane view.

**Called up by the words** comes first: what April's words brought beside the standing page (a
person she named, a memory the words found, the fortnight's calendar on a time word). Everything
under it is the standing page, the part a mind keeps cached all day; what the words called up is
sent fresh with each scene. Before World `0.59.0` a name pushed standing facts off the page; now
they sit beside it.

### Places (`0.19.0`, #248)

Where April's phone is, on a map: a marker, a circle as wide as the fix is sure, and how sure
and how old in the corner. It follows the world's `location.gps` fact live; with no fix in the
last half hour it says so. Coordinates are shown here, to April, and never to a bird.

**Taught places** (`0.20.0`, #248 slice 2): each place she taught the birds ("Beaky, I'm at
the dentist") is a teal circle as far as it reaches, with its name, from its `place.geo`. The
list in the corner says how far each reaches, how many times her phone was there when she said
so, which bird kept her word last, and when. The map shows when there are places and no fix.

**Where she is** (`0.23.0`, #248 slice 3): the line in the corner adds where the World has her,
from her `presence.place`. It reads "at the Gym · 85% · since 3:40 PM" when the World worked it
out from her phone at a place she taught, or "· told ·" when she told a bird. That place's
circle is drawn in her purple. It shows with no fix, too: a still phone sends none, and the
place stays until a fix elsewhere or until she is home. `presence.place` is held whole, with
the pins and her fix.

**Moving a place** (`0.22.0`, #258; as built in `0.22.2`):
- **Move it:** drag inside a place's circle. **Set how far it reaches:** drag its rim (75 to 500
  m, the World's bounds). The circle thickens under the pointer, and the pointer shows a grab
  or a resize.
- The map stops panning while the pointer is over a circle, so the drag moves the place. Away
  from the circles it pans and zooms as usual. It never turns or tilts.
- **Zoomed out**, a 75 m circle is a dot. Click a place's name in the list to bring the map
  close enough to take hold of it.
- The drag is saved when you let go. The circle stays where you dropped it once the World's fact
  arrives, or goes back if the World refuses (an alert says why). The list then says "placed by
  April".
- A later "I'm at the gym" counts a fix but leaves the place where you put it, unless the phone
  is more than a kilometre away, which means the place has moved.
- The map refits only when a place is added or removed, so a place you just moved stays in view.

How it is built:
- **MapKit draws everything:** the circles, and each name on its circle's southern rim. The
  panel only reads where the pointer is, in the map's own points through `MapProxy`, the way a
  tap on a map is read. `PlaceGrip` decides from there: inside, on the rim (8 points either
  side), or the map's.
- **Three tries that drew handles of their own failed:**
  - 0.22.0 used MapKit annotations, and a drag never reached them.
  - 0.22.1 drew them over the map from `MapProxy`. They sat short of their circles by the
    sidebar and toolbar, and didn't follow a pan.
  - 0.22.2's first build placed them by arithmetic on the camera's visible rect. They followed,
    but moved at a different scale from the map.
- **Every pin is loaded:** the Viewer holds every `place.geo` and `location.gps` fact, read by
  kind after each snapshot or Refresh. The World holds more current facts than the 500 a
  snapshot carries, and after a World restart the dentist's pin, and her fix, fell outside them.

### House (`0.16.0`, #241)

The house's lighting scenes as the birds are told them. **Birds may ask for** lists the
scenes the house offers that a bird may set; **Set aside** lists the rest: scenes switched off
here, and described scenes the house no longer offers. Each row's description is edited in
place (Return or clicking away saves it), and the **Birds may ask** switch takes a scene off the
birds' list; the World then refuses it too. A row says "draft" until you change it; after that
the World keeps your words and a new draft never replaces them. The drafts came from the scene
YAML in ha-config. The birds pick up a change within ten minutes, when they next refresh.

### Quiet (`0.28.0`, #356)

The things April can ask the birds to let be for a while, and whether each is on: the cameras
(#220) and a game (#272). One that is on shows her reason, a countdown, and when it ends, and the
sidebar counts how many are on. **End Now** ends it at once, the same way a bird does when she
says they may talk about it again. One that is off shows what to say to turn it on.

**Microphones** (`0.29.0`, #357) is everything she says aloud. While it is on, `creature-audio`
turns nothing it hears into text, so she can't end it by talking: End Now and typing to a bird are
the ways, or waiting.

## How it follows the world

`WorldStore` is the app's single `@MainActor @Observable` model. It runs two tasks:

1. **World stream.** Health check, then `/world/v1/stream`. A snapshot seeds facts and timers
   and triggers a bounded history read (`/world/v1/events`) for the timeline; events and deltas
   append and apply `changed_facts`. If the stream ends, the Viewer resumes after the last
   sequence it saw; if the World says `resnapshot_required`, it reconnects with no cursor. Events
   already seen are ignored, so a resume never doubles a row.
2. **Conversation stream.** `/world/v1/conversations/{id}/stream` wakes a refresh of the items and
   deliveries pages. Beaky's turns arrive here — her mind posts through the router, and the
   router publishes the canonical item to conversation subscribers — not on the world stream.

The store is an in-memory window, not a cache of record: quitting forgets everything, and the
next launch takes a fresh snapshot. The typed client lives in `CreatureAppSupport`
(`WorldViewerClient`) so a future iOS or CLI viewer reads the same way.

## Tests

- `World Viewer Tests/WorldStoreTests.swift` drives the store against a scripted world: snapshot
  seeding and the 2,000-event bound, resume without gap or repeat, `resnapshot_required`
  handling, and the join of Beaky's turns to delivery records by `response_id`.
- `Common/Tests/CreatureAppSupportTests/WorldViewerClientTests.swift` covers request shapes,
  proxy headers, and SSE frame parsing.
- `Common/Tests/CreatureWorldTests` covers the deliveries route and its paging.

Run the app tests with the **World Viewer** scheme (⌘U), or:

```bash
xcodebuild test -project "Creature Console.xcodeproj" -scheme "World Viewer" -destination "platform=macOS"
```

## Not yet

Honeycomb trace links (needs a URL template setting), and any write path beyond Forget and
the Wizard's words. The Viewer will never cast a spell; it only scries.
