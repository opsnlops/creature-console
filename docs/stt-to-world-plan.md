# Speech to text: the birds hear April

Status: step 1 works, and April first talked to the birds with it on 2026-12-31. Step 2 was built the same
evening and works live too. Step 3 is a plan.
Tracked in [#355](https://github.com/opsnlops/creature-console/issues/355). The C++ is in its own
repository, `creature-audio`, private on GitHub.

**Goal:** April says something out loud and the birds answer, the same way they do when she types.

**Starting point:** the prototype in `~/code/stt-live`. `creature-audio-sender` streams a mic from her
Mac, and `creature-audio-processor` on `fuzzball` returns the text about 0.7 seconds after she stops
talking. April tried it with her own voice on 2026-12-31 and it worked well. **Its settings stay as
they are:** small.en, and a 0.7 second pause to end a remark.

## How spoken words join the World

The World was designed for this. `creature-audio-processor` posts a `PersonUtterance` to the same
route typed messages use, `POST /world/v1/conversations/conversation:april-house/utterances`:

| Field | Value |
|---|---|
| `modality`, `source` | `spoken`, `speech_to_text` (both already in the contract) |
| `speaker_id` | `person:april` |
| `addressee_ids` | `character:beaky`, as a hint. The World decides who it is really for. |
| `text` | what Whisper heard |
| `confidence` | Whisper's average word probability, 0 to 1 |
| `occurred_at` | when she finished speaking, not when the text was ready |
| `utterance_id` | made once per remark, and reused on every retry so it can't be said twice |
| `place_evidence` | left out until mics are fixed in rooms, because a laptop moves |

Everything after that exists: who answers first, scenes, memory, and speaking aloud or sending to the
Communicator. The birds' code does not change.

A remark that can't be delivered within 10 seconds is dropped. An answer to something she said a
minute ago would be stranger than no answer.

## Problems to solve

1. **The birds would hear themselves.** They answer aloud, the mic picks it up, and it goes back to
   them as April's words. That could loop, and every lap costs money. Nothing may be sent automatically
   until this is solved.
2. **Not everything she says is for the birds.** An always-hot mic also hears calls, the TV and
   visitors. Every remark without a bird's name goes to Beaky and can open a scene.
3. **Everyone sounds like April.** Nothing here knows who is speaking.
4. **"Carol" is not Caroll.** The World matches names exactly, so "Carol, what do you think?" goes to
   Beaky. The processor needs a short list of spellings to correct before it sends anything.

## Steps

Each step is usable by itself, and is tried live before the next one starts.

### Step 1: talk to the birds on purpose

- `creature-audio-sender` gets a talk switch: press space, then say one thing. Only that goes to the
  birds. Everything else is only printed, as now. Pressing space again takes it back. Pressing it up to
  half a second after she starts talking still counts; later than that, only the rest is sent.
- The processor sends to the World only when started with a World address. The default is off.
- While the switch is off, nothing is posted, so the birds can answer without hearing themselves. It
  turns itself off after each remark, and after 20 quiet seconds.
- Names are corrected ("Carol" to "Caroll").
- The sender prints what the World said back: accepted, or why not.
- Traces from the first version (below).

**Done when:** April says "Caroll, what did you think of that?" and Caroll answers aloud, the remark is
in the Communicator's history, and one trace shows all of it.

**Tried and removed:** holding each remark for a second so April could take it back. The delay felt awkward in
conversation. Pressing space again before the final text appears still cancels a remark.

### Step 2: don't listen to the birds

Built 2026-12-31. In April's first live test the mic heard the birds 12 times and the judge said all 12 were
"for the birds". Creature Server's `creature-activity` times matched that recording exactly: all 12 fell inside
them and all 7 of April's remarks outside. So the processor follows those messages, and what it hears
meanwhile is never sent to the World or to OpenAI. A talk switch pressed while a bird talks waits for the bird to
finish. If Creature Server can't be reached, OpenAI isn't asked at all. The judge still gets the birds' recent
lines from the World as context for April's remarks.

The original plan:

Creature Server already announces when each creature starts and stops playing (`creature-activity` on
its websocket). The processor listens for that and ignores speech that overlaps a bird's voice.

- As a second check, drop a remark that closely matches something a bird just said.
- To measure first: how far the announcement is from the sound in the room.
- If the processor loses that websocket, it stops sending to the World until it is back.
- The cost: April can't interrupt a bird yet. Real echo cancellation is a later job, covered in
  [stt-echo-test-plan.md](stt-echo-test-plan.md).

**Done when:** the talk switch stays on through a whole scene and no bird's line comes back as April's.

### Step 3: always listening

In production there is no space bar. April just talks, and the birds answer when it was for them. She wants
better than wake words, so a small, quick model decides, not a name.

**What we know, from her second live session on 2026-12-31** (20 minutes, one person, near the laptop):

- She pressed the switch for 14 remarks. The judge, which decided nothing, agreed with 12. Both misses were
  about the test itself, and one was the opening line.
- It also said yes to remarks she hadn't pressed for, including the second half of a sentence cut off by a pause,
  and a remark she then had to press space and repeat. There, always-on would have beaten the switch.
- It answered in 0.09 to 0.39 seconds, usually about 0.15. That is the only delay always-on adds.
- A decision costs about 850 tokens, or under a hundredth of a cent. A thousand remarks a day is about 9 cents.
  The birds' replies cost far more, at about a cent each.
- Whisper made up a sentence from a noise. The judge scored it 2, so it would not have been sent.

**What we don't know is how often it says yes when it shouldn't.** That session was nearly all conversation with
the birds. A bird joining a work call is much worse than a remark she has to repeat, and nothing has measured it.

#### The order

| | What | Done when |
|---|---|---|
| 3a | **Rehearse.** The mic stays on for a few ordinary days and the judge only records what it would have sent. The switch still decides. | We know how many wrong yeses a day brings, and from what kind of talk |
| 3b | **The kill switch** (below), built 2026-12-31 | "Ignore what I say for the next hour" holds through a restart, and nothing leaves the processor |
| 3c | **Finish the sentence.** If a remark sounds unfinished, wait a little longer and join the next piece to it | A pause in the middle of a sentence no longer makes two remarks |
| 3d | **The judge decides,** in one room, with the switch kept as a way to force it | April talks for an evening without touching the keyboard |
| 3e | **Fixed mics in rooms,** with `place_evidence` | See #355 |

**The TV stays off for all of this** until its echo cancellation works ([stt-echo-test-plan.md](stt-echo-test-plan.md)).
April decided this on 2026-12-31. The TV then gets a rehearsal of its own.

During 3a OpenAI still gets the words of everything the mic hears except the birds. Until 3b exists, stop the
sender for work calls and guests.

3a was built on 2026-12-31. In the sender, `x` marks the newest remark the judge would have sent without the
switch as wrong, and each further press goes one back. A remark made with the switch that the judge would have
missed counts by itself. Telemetry gets the counts without her words, and the sender prints the score when it stops.
`m` marks one it should have sent, added the same evening after April met the first clear miss.

**What that miss taught us.** She answered a bird and scored 8. The judge had the birds' lines, but it also had
what the mic heard before that conversation, labelled as not said to the birds. Without it, the same remark scored
69 to 99. So what the mic heard now counts only since the last line of the conversation, where it shows that she
has moved on to a call, for example. And while rehearsing, a remark the judge would have sent counts as part of the
conversation, as it would if the judge decided. On the made-up remarks this went from 39 to 41 right out of 50, with
nothing worse.

**A weak spot to watch:** an opening line when nobody has been talking with the birds. By itself, a made-up remark to
a doctor scored 38, just over the line of 35, and "Kenny, good morning" scored 32, just under. Both come out right
once there is a conversation around them. Likely fixes are leaving the seconds out of what the judge reads, or a
higher line when the birds have been quiet. Change neither until the rehearsal shows how often it matters.

3c can be a second question in the request the judge already makes, so it should cost almost nothing. Only
unfinished remarks would wait longer.

#### Making it feel quick

Measured from `fuzzball` on 2026-12-31: OpenAI's front door is 2.5 ms away, and a new secure connection takes about
13 ms. The processor already keeps its connection open, so the network has almost nothing left to give.

The wait worth removing is ours. Whisper starts after 0.2 seconds of quiet and is usually done by 0.4, and then the
remark waits for the 0.7 second pause before the judge is asked. **For 3d, ask the judge as soon as Whisper is done.**
It usually answers in about 0.15 seconds, before the pause is over, so always-on would usually add no delay. A pause in
the middle of a sentence wastes one decision, which costs under a hundredth of a cent.

With 3c, a remark that is clearly finished might not need the whole 0.7 seconds either. Try that separately.

#### What changes without a space bar

- **The judge fails closed.** If OpenAI or Creature Server can't be reached, nothing is sent. Typing still works.
- **Interrupting.** Anything said while a bird talks is dropped today, and a scene can last half a minute. With
  the switch that is fine, because it waits. Always-on, April would be ignored without knowing it. The fix is
  cancelling the birds' voices, for which we have the exact audio. Until then the birds can't be interrupted.
- **Everyone is April.** A guest's words would reach the birds as hers, and could be remembered as facts about
  her. Until voices can be told apart, turn the kill switch on for guests. It also keeps guests' words from OpenAI.
- **Calls.** The office stays out until its mixer gate exists (#355). On the laptop, use the kill switch.
- **Showing that it listens.** In a room there is no terminal. Something should show when the mics are on, and
  when they are not.

#### If the judge isn't sure

A middle score could be sent marked "perhaps not for you", and the bird may choose silence, as it already can.
That is closest to how family works, but a wrong one costs about a cent and enters the birds' memory. Decide
after 3a, when we know how many remarks land in the middle.

### Trying it before the kill switch exists

Built on 2026-12-31: `a` in the sender lets the judge decide, so April can hear what talking without a switch is like.
It isn't 3d. She has to be at the keyboard, it starts off every time, `a` stops it at once, and it stops by itself after
10 minutes with nothing said to the birds. Anything the judge gets wrong really goes to the birds.

### The kill switch: "Beaky, ignore what I say for the next hour"

Built 2026-12-31 (#357): `creature-audio` 0.4.0, World `0.78.0`, World Viewer `0.29.0`, agent `2.115.0`. It is required
before the mics are always on (3d). It works like the cameras' and the games' quiet hours: the bird she tells keeps a
fact with an expiry, `[learned: the house | house.hearing_quiet | April asked | 1h]`.

- **Nothing is transcribed while it holds.** The processor throws the sound away before the speech detector sees it, so
  nothing reaches Whisper, OpenAI or the World. What she was saying when it began is dropped too.
- It covers every mic, and holds through a restart of the processor or the World.
- If the processor can't reach the World for 5 seconds, it acts as if the quiet is on, until it can ask again.
- The sender shows that it is quiet, why, and until when. Pressing space does nothing meanwhile.
- It is not a way to stop the microphone. Stopping the sender does that.

**Ending it early.** World Viewer's End Now (#356), or typing to a bird, who keeps `none`. Otherwise it ends by itself.
Nothing she says aloud can end it. April chose this on 2026-12-31; a spoken phrase, which would mean Whisper keeps
listening on our own machine, may come later.

**How the processor knows.** It follows the World's `/v1/stream` and reads the fact again whenever a change mentions it,
which takes milliseconds. The stream sends nothing, not even its headers, until something happens, so a broken one looks
like a quiet house. That is why it also reads the fact every 30 seconds.

**When it takes effect.** A bird's answer is spoken as it is written and the fact is stored after it, so she may say
"okay" a moment before the mics go quiet. The sender shows when they really have.

### Later

Fixed room mics with `place_evidence`, the TV removed, the office mixer's call gate, and telling
speakers apart. These are in #355.

## Telemetry

OpenTelemetry from the first version, using its GenAI conventions, as the birds' minds already do
([genai-semconv-plan.md](genai-semconv-plan.md)). One trace runs from April's voice to the bird's.

```text
creature_audio.remark                       INTERNAL   from first word to delivered
├── user_speech                             INTERNAL   while she was talking
├── speech_to_text small.en                 CLIENT     Whisper
└── POST /v1/conversations/{id}/utterances  CLIENT     carries traceparent to the World
    └── conversation.utterance.ingest ...              everything that exists today
```

**What the standard says, checked 2026-12-31:**

- `user_speech` is a real GenAI span: one remark found by speech detection. It is on the main branch of
  the GenAI conventions. I did not find it in their only release, v0.1.0.
- **There is no agreed span for speech to text yet.** A draft proposes `speech_to_text`
  ([semantic-conventions-genai#390](https://github.com/open-telemetry/semantic-conventions-genai/pull/390)),
  but it has stalled. We use the standard's inference span with that operation name, and keep every
  name in one file so a later change is a one-line fix.

| Span | Attributes |
|---|---|
| `user_speech` | `gen_ai.operation.name`, `gen_ai.provider.name` |
| `speech_to_text small.en` | `gen_ai.operation.name` = `speech_to_text`, `gen_ai.provider.name` = `whisper.cpp`, `gen_ai.request.model`, `gen_ai.output.type` = `text`, `gen_ai.conversation.id` when it is for the birds, `gen_ai.usage.output_tokens`, `error.type` |
| ours, `creature_audio.*` | room, pause setting, seconds of audio, time in the queue, confidence, number of live updates, and what happened: sent, not for the birds, no words, bird talking, too old, failed |

- Metric: `gen_ai.client.inference.duration`, with the standard's buckets.
- **April's words stay out of telemetry by default.** The setting matches the minds' content capture
  (`off`, `output`, `all`), and only `all` adds her words.
- **Keep the volume down.** Honeycomb throttled the team in December. One small trace per remark, no
  spans for live updates or for silence, and metrics every 5 minutes.
- C++ uses opentelemetry-cpp 1.26.0, the version creature-server uses, sending OTLP over HTTP. Keys
  come from the environment, never from the repository.

## Seeing it

A feature is done when April can see it. The World now keeps `modality` on
each conversation item, and World Viewer marks spoken remarks with a mic. The room and Whisper's
confidence are on the stored utterance, but the conversation row does not show them yet.

## Tests

- The JSON the processor sends decodes with the World's own `PersonUtterance`, checked in both repos.
- A retry reuses its `utterance_id`, and a late remark is dropped.
- With the switch off, nothing is posted. With no World address, nothing is ever posted.
- Name corrections, including words that only look like names.
- Traces: the right names and parents, and no spoken words unless asked for.
- Live, against a test World before the real one.

## Open decisions for April

1. Packaging, before the first Debian package: see `docs/packaging.md` in `creature-audio`.
