# Information Bridge — Manual

What April's Mac knows, the world learns. The Bridge is a macOS app that reads private things
*here* — on this Mac, under this Mac's permissions — and sends only distilled facts to Creature
World. It is a source of facts for Beaky, never a bird; it does not speak. The plan it follows is
[`information-bridge-plan.md`](information-bridge-plan.md).

## Where it runs

April's M1 MacBook Pro (48 GB), logged in as April, kept from sleeping. Bundle
`io.opsnlops.Information-Bridge`, in the Creature Console Xcode project as the **Information
Bridge** scheme, macOS only. Not sandboxed (Messages' `chat.db` and Full Disk Access need that);
hardened runtime on. Build and run it from Xcode; it lives in the menu bar and keeps working with
its window closed. The build number is the git commit count, stamped at build time like the
Console's (`0.10.0 (756)` in the heartbeat and the window), so the Viewer says exactly which
commit a Mac is running.

It wears the Workshop icon (`0.18.1`, #341): the white rabbit, gear and wrench on **Moss**, a leaf
green into deep forest, beside the Console's Lagoon, the Flock's Copper, and the Viewer's Iris.
The source is `Information Bridge/AppIcon.icon` (Icon Composer); the family's notes and
previews are in `Assets/Workshop-Icons/`.

## Keep Running (`0.10.0`)

The Bridge is meant to run unattended. Settings → **Keep Running** → *Start at login and come
back if it stops* registers a launch agent that ships inside the app bundle
(`Contents/Library/LaunchAgents/io.opsnlops.Information-Bridge.agent.plist`, `RunAtLoad` +
`KeepAlive`) through `SMAppService`: launchd starts the Bridge at login and relaunches it
within seconds if it ever quits or crashes. macOS lists it under System Settings → General →
Login Items, where it can be allowed or turned off as well; the settings line says which
state it is in. The Bridge's heartbeat (`thing:information-bridge · bridge.online`) is cast
every five minutes and valid for fifteen, and the World Viewer's health corner shows it —
"Information Bridge 0.10.0 on cottontail · heard 2 minutes ago", or in orange, "not heard
from since 5:44 PM" — so a Bridge that has stopped is noticed by the world, not discovered.
*Keep this Mac awake while it is on power* registers a second agent that keeps
`/usr/bin/caffeinate -s` running, so the Mac on its charger does not sleep, lid closed or not
(the first night proved a closed lid puts the Bridge to sleep — the heartbeat stopped at 04:18
and came back at 04:35 when the lid opened, and again with `pmset disablesleep` set: the
world's log showed the 30-second health polls stop the minute the lid closed and resume the
minute it opened). **On the laptop, leave the lid open and let the display sleep**, or plug in a
display (a headless HDMI plug will do) so macOS treats a closed lid as clamshell mode. Nothing
in the app can run while the Mac sleeps; `sudo pmset -g` shows whether `SleepDisabled` took. The app also holds a
user-initiated activity assertion for its whole life (`0.10.2`): without it App Nap stretched
the five-minute heartbeat to ten once the window was closed, and it asks macOS not to idle-sleep
while the Bridge runs.

## Telemetry (`0.16.0`, #212)

Settings → **Telemetry** sends the Bridge's traces and logs to Honeycomb, like every other part
of Beaky's World: turn it on, leave the endpoint at `https://api.honeycomb.io` (or point it at a
collector), and paste an ingest key for the production environment - it goes to the Keychain,
beside the mail passwords, never to the defaults. A GUI app started by launchd never sees the
`OTEL_EXPORTER_OTLP_*` variables the services use, which is why it lives here. OpenTelemetry
starts once per launch, so a change applies at the next one; with Keep Running on, **Relaunch**
quits and the launch agent brings the Bridge straight back. Off, the Bridge logs only to the
Mac's unified log, as before; on, it logs there too, so Console.app still shows everything.

The service is `information-bridge`. What it sends:

- `bridge.<source>.poll` - one span per run of mail, messages, calendar, reminders, weather,
  contacts. Messages' carries `messages.rows`, `messages.read`, `messages.cast`, and a
  `message.read` event per text with **`message.lag_seconds`**: the poll's time less the time
  Messages stamped on the text. A late text is one query - a big lag with steady polls means
  Messages delivered it late; a gap between polls means the Bridge.
- `bridge.outbox.send` - each send to the world: batch size, attempts, and how long the facts
  waited (`outbox.waited_seconds`).
- `bridge.heartbeat` - each `bridge.online`; a sleeping laptop is a gap.
- Every fact carries the trace it was made in, and since world `0.44.1` the world's
  `world.event.accept` for it carries a **span link** to that trace (a link, not a parent: one
  delivery holds facts from many polls). From a Bridge poll in Honeycomb, follow the links to
  the world's handling of each fact it cast.

## One voice (`0.10.3`)

The world must hear one Bridge: two, each with its own ledger, would take turns re-casting
and retracting the same facts. Two guards. **On one Mac**, a second copy launched beside a
running one (launchd relaunching next to a copy run from Xcode, say) quits at once. **Across
Macs**, before it says a word the Bridge reads the world's `bridge.online`; if another host's
heartbeat is in force it **stands by** — the window and the menu bar say so — checks every
minute, and takes over only when that heartbeat lapses (a quarter hour after the other Bridge
last spoke). So the laptop can be the Bridge while cottontail's copy, run for development,
waits politely — and if the laptop dies, cottontail's takes over within fifteen minutes.

The heartbeat and every poll are timed by a strict dispatch timer (`Pace.sleep`): plain
`Task.sleep` on an idle Mac with the display off was stretched to double by timer coalescing,
whatever assertions the app held. And the test host never starts the Bridge - a test run on
cottontail was casting a heartbeat and the weather to production. And the world is reached
through a session with real timeouts (`0.10.4`): `URLSession.shared` gives a request sixty
seconds and a *resource* seven days, so a connection left half-open when the laptop's lid
closed hung the outbox's delivery indefinitely - and the outbox delivers in order, so the
heartbeat behind it never went. Twenty seconds, then the outbox retries on a fresh connection.

## Mail (`0.6.0`, plan step 5)

Settings → **Mail** → turn it on, add each IMAP account (host, user name, password — the
password goes to the Creature family's shared Keychain, synchronizable, so it is there on the
next Mac too, and readable while the Mac is locked so the read goes on while April is out —
since `0.7.2`; before that a locked Mac read as "no password" until the next poll), and list the carriers and merchants whose mail may be read (one domain per line;
the defaults are the usual suspects). No Mail.app in the loop: the Bridge reads each account
itself. The first read of a mailbox goes back 120 days; every read after — every five minutes,
or **Read now** — asks only for what is newer than the last UID seen, remembered per mailbox on
this Mac. The senders list decides whose mail counts as orders and shipments; appointments are
recognised from anyone by their subject, and **every mail from a person mapped in the address
book** is read for one, whatever its subject. The inbox is also watched with **IMAP IDLE** on a
connection of its own (since `0.9.0`): when the server says a message arrived, the Bridge reads
at once — the cleaning lady's reply is in the world in seconds — and the five-minute poll stays
as the safety net and covers the folders your server-side rules file mail into. Every mailbox is read but Sent, Drafts, Trash, and Junk (April's rules file mail into
folders such as Amazon and Deliveries).

Each message is classified cheaply by sender and subject (order, shipping, appointment, receipt,
or irrelevant — the last is forgotten at once), read for the parts with a shape (order and
tracking numbers, the status in the subject, items named on the subject line), and then read by
**Apple Intelligence on this Mac** into the same shape for the rest — item names, totals, the
carrier's window. When the model is not available the Mail row says so and the shaped parts
stand alone. Mails about one order fold into one `order:<merchant>-<number>` entity — a
carrier's tracking number joins the merchant's order — with `order.merchant`, `order.number`,
`order.items`, `order.status`, `order.carrier`, `order.tracking` (world-only), `order.total`,
`order.placed`, `order.expected` (the carrier's window as a day — "arriving tomorrow" on a June 7
mail is `June 8, 2026`, and the window is dropped once the order is delivered), `order.last_heard`
(the day the mail last spoke of it, so a bird knows a shipped order from June is old news, not
news), `order.updated_at` (world-only; the same, as a timestamp for the world's rules),
`order.for = person:april`; kept for good. A tracking number the model offers is taken only if it
looks like one (letters and digits, at least six digits). Every fact line a mind reads is stamped
with when the *world* learned it, which for a re-read is minutes ago — so the order meanings say
outright that `order.status` and `order.expected` are as of `order.last_heard`, and that the mail
rarely says when a package actually came. Item names are tidied (bidi marks, ellipses, Amazon's
"and 1 more item", the model's "Shipment"/"Item" placeholders dropped); totals read "$21.69".
Amazon's category placeholders on the subject — "1 Personal Care item", "5 Kitchen, Essentials,
and other items" — are no names at all: they are left empty so Apple Intelligence names the
goods from the body (`0.10.5`, reading version 12; the toothpaste that Beaky could not see).
Since `0.9.0` only the headers of most mail are fetched; the body is read for orders, shipments,
and appointments. When the readers improve, the Bridge's *reading version* is bumped and the mail is read again,
the order book rebuilt from scratch, and orders that no longer exist taken back. The Sources card
lists the orders it knows and, on the Mac, `mail-readings.log` says what each message became
(date, kind, sender, subject — never a body). The world's own rule turns *out for delivery* into
`delivery.expected` on the house — "April, the robot parts are here!" is the world's, not the
Bridge's.

## Calendar (`0.4.0`, plan step 4)

Settings → **Calendar** → turn it on; macOS asks once for full access to Calendars. The Sources
card then lists every calendar with a checkbox — all read until you untick one. Everything ahead
and the last 90 days becomes an `event:<id>-<day>` entity (one per occurrence of a repeating
event) with `calendar.title`, `calendar.when` ("Thursday, September 17 at 2:00 PM"),
`calendar.location`, `calendar.calendar`, `calendar.all_day`, world-only `calendar.starts_at` /
`calendar.ends_at` for the world's rules, and `calendar.with = person:jesse` when an attendee's
email or name matches a mapped card, or a mapped person's first name is in the title. **Your own
word wins:** a line `Beaky: person:jesse` in the event's notes says who it is with whatever the
guess was, and `Beaky: nobody` says there is no one — edit the event in Calendar on any device.
The rest of the notes never leave the Mac. Each event's facts hold until 90 days after it ends, so "when was Jesse last here?"
has an answer. Re-read hourly and, since `0.10.6`, the moment EventKit says the store changed
(a couple of seconds after iCloud brings the change to this Mac) — April deleted tomorrow's
bloodwork and Beaky still announced it, because the hourly poll was the only reader; a moved
event re-casts, a cancelled one is taken back. The world's
own rule turns an event at the house with a person into `visitor.expected` — that is the world's,
not the Bridge's.

## Reminders (`0.11.0`)

Settings → Reminders → *Read your reminders from EventKit* (macOS asks for Reminders access
the first time). Every list: what is not done, and what was done in the last two days, as
`reminder:<id>` entities — `reminder.title`, `reminder.list`, `reminder.due` in words
("Friday, September 18 at 4:00 PM", or the day), `reminder.due_at` (world only),
`reminder.all_day` when it has a day but no time, `reminder.priority` (high / medium / low),
`reminder.completed`, `reminder.completed_at` (world only), and `reminder.for` when a line
`Beaky: person:jesse` in the notes says who it concerns. The notes themselves never leave the
Mac. An undone reminder stays a fortnight past its due date, then the world lets it go as
abandoned; a done one stays two days ("did I call the vet?"). Re-read hourly and the moment
EventKit reports a change; a reminder deleted is taken back.

What the birds do with them is the world's: only the day's reminders ride in a mind's envelope
unasked (April: "we should only send her that day's reminders, to save on tokens"), and the
world's reminders' rule nudges her once when one falls due while she is home.

## Address Book (`0.3.0`, plan step 3; the card keeps its own word since `0.7.0`)

Settings → **Address Book** → turn it on; macOS asks once whether the Bridge may read Contacts.
Then **People…** in the Sources card opens the map: every card in the address book, a field for
the person it is in the world (`person:jesse`), and a field for what they are to April ("my
contractor") which becomes `person.relationship` in her words. **The map lives on the card
itself** — a URL labeled **Beaky** reading `person:jesse; my contractor` — so it syncs with the
address book, can be edited in Contacts on any device (change the value, or delete the field to
unmap), and goes with the Bridge when it moves to another Mac; the People window is just a
convenient editor for that field, and re-reads the cards after every change. (The Notes field
would have been nicer, but Apple gates it behind an entitlement the Bridge does not have.) A
`contacts-map.json` from before `0.7.0` is written onto the cards once, then set aside as
`contacts-map.moved`. **A card becomes a person in the world only when it is mapped**; the rest
of the address book stays on the Mac. Where the world already knows a person by that first name
and no other card is mapped to them, a **Use person:jesse** button pre-fills it.

**Pronouns** (`0.15.0`, #211) go on the same link, after the relationship or on their own:
`person:natty; friend; they/them` or `person:natty; they/them` (the People window has a field for
them too). Pronoun words joined by slashes are read as pronouns - "friend/neighbor" stays the
relationship - and `pronouns: any pronouns` says anything a list cannot. They are cast as the
world's `identity.pronouns`, the predicate the birds' own pronouns use, and the minds see them
beside the name: "Natty (they/them)". Contacts' own pronouns field cannot be used: Apple offers no
API for it, leaves it out of vCards, and keeps it encrypted in the address book database.

A card with pronouns set **in Contacts** cannot be changed by the Bridge (`0.17.0`, #213):
Contacts cannot load the card's protected part for another app and refuses the save (Core Data
error 134092 "during faulting"). The alert says so; add the Beaky link in Contacts itself and
the Bridge reads it. Since `0.17.0` the address book is re-read a couple of seconds after any
card changes - in Contacts on this Mac, or by iCloud sync - not only hourly.

A mapped card's whole content is cast on the person, with no expiry: `contact.name`,
`contact.nickname`, `contact.phone`, `contact.email`, `contact.address` (each by the card's own
labels), `contact.organization`, `contact.job_title`, `contact.birthday` ("March 4"), and
`person.relationship` (April's word, else the card's related names read the other way round).
The glossary is seeded with **phone, email, and address as world-only** — stored, on the entity
page, never in a prompt — and the rest for the minds; flip any of them in the Viewer's Meanings.
The book is re-read hourly; a changed card re-casts what changed, a card unmapped (or gone from
the book) has every fact taken back, and a card mapped to someone else moves.

### Appointments (`0.9.0`)

Mail from anyone whose subject says *appointment*, *reminder: your*, *is scheduled*, *service
reminder* and the like is read too — the pest control company's "Appointment Reminder" is the
case in point. (Since `0.9.0` the Bridge fetches the headers of all new mail and the bodies only
of orders, shipments, and appointments, so an appointment can come from any sender.) Apple
Intelligence reads it into who, what, the date and time *copied as written*, and whether it is
at April's home; the copied date must be in the mail or the reading is refused, and the day and
window are then resolved by the Bridge, not the model ("Sep 15, 2026", "Thursday, September
17", "9/18", "tomorrow", "between 8 and 10 am"). **At home is decided by evidence:** the mail
prints the street from April's own card in Contacts (the Me card) — the model's guess only
stands when there is no Me card. Each becomes `event:mail-<business>-<yyyyMMdd>` with the
calendar's own predicates (`calendar.title = "Monthly Service (Whidbey Pest Control)"`,
`calendar.when`, `calendar.starts_at`/`ends_at`, `calendar.calendar = Mail`, `calendar.location
= home`), so "what's on this week?" includes it; and an appointment at the house also puts
`visitor.expected = "Whidbey Pest Control for Monthly Service, Tuesday, September 15 (time not
given)"` on the house for the window (the working day when no time is given) plus two hours —
so a truck in the driveway that Tuesday is "that'll be the pest people". A cancellation mail
takes it back; a day past is let go. The Sources card lists the appointments ahead.

A **reply is read as a thread**: the sender's latest words, then what they quoted (April's own
earlier message, usually) marked as April's, with the "On … at 7:05 PM, April wrote:" line
dropped so its date and time can never pass for the appointment's. April's quoted words are
real-world knowledge — "I might not be home when the crew arrives, I'll leave the front door
unlocked" is how the Bridge knows the cleaning crew comes to the house. When the first reading
leaves "at home" unsettled, the model is asked that one question separately and must quote the
words that say so; the quote must be in the thread *and* be about the house (home, door,
crew, arrive…) — "on the mainland" is a place, but not this one. A person's mail names no
business, so the business on their card (else their name) stands in. A day written with no
month ("the 16th") is the next such day.

## Messages (`0.8.0`, plan step 6)

Settings → **Messages** → turn it on. The Bridge reads Messages' own database
(`~/Library/Messages/chat.db`) directly, read-only and `immutable` so Messages is never blocked
— which needs **Full Disk Access**: System Settings → Privacy & Security → Full Disk Access →
add Information Bridge (the Xcode build's `Information Bridge.app`), then turn the source off and
on. Without it the row says so. Every minute, whatever is new is read; the first run starts from
the last day only, never the archive. **Only texts from people mapped in the address book are
looked at**, and the **senders** April allows by number; April's own texts, strangers, and group
chats (unless ticked) are skipped unread.

**Notices from the businesses you allow** (`0.14.0`). An allowed sender used to mean a
delivery or nothing, so the pharmacy's "your prescription is ready" was read and thrown away.
Now a text from an allowed sender can be a *notice*: something a business or service tells
you to know or act on (a prescription ready, an appointment confirmed or moved, a bill due).
It's cast on the sender as a `thing:` (Walgreens → `thing:walgreens`, the name you gave it in
Senders): `notice.latest = "Walgreens: prescription ready for pickup (texted 2:10 PM)"`, for a
day. A carrier's "arriving tomorrow 10–2" is a notice on the carrier; "left at the front door"
is still a delivery on the house. A person's text is never a notice, and a business's is never
a person's visit, request, or news. One-time codes, sign-in links, marketing, and surveys are
nothing, and a fact with four digits in a row is dropped, so a code never leaves the Mac.

**A carrier's "delivered" ends the order** (`0.18.0`, #338). FedEx now texts over RCS, as a
verified business chat ("FedEx Delivery Manager"), and Messages files those under the business's
agent — `fedex_delivery_manager_…_agent@rbm.goog` — not a phone number. The Bridge took that for
an email address, so FedEx's "delivered" on 2026-12-14 was skipped unseen and the birds expected
the package all the next day. Now a business chat is a sender like a number: FedEx's two agents
are built in, a saved Senders list gains them once (and a removed one stays removed), and any
other business chat that texts you shows up under **texted lately, not read**. And when a
carrier's "delivered" carries a tracking number — FedEx's `fedex.com/t/<number>/` link, a UPS or
USPS tracking link, or a number with a carrier's shape — it goes to the **order** with that
tracking number rather than the house: the order is `delivered` as of the text, so the world's
delivery rule says what came ("the robot parts"), the expectation ends, and the order settles
three days later. What the carriers said is kept on this Mac a month (`carrier-words.json`), so
it holds when the mail is read again from scratch and joins an order whose mail comes later.
A "delivered" no order knows is still `delivery.arrived` on the house. Mail must be on for the
order to hear it.

**A date in another year says so** (`0.13.0`, #206). `calendar.when`, `reminder.due`, and a
mail appointment's `calendar.when` name the year when it is not the current one — "Tuesday,
September 21, 2027 at 3:45 PM" — so a date far off is never read as this week. A date with no
year is this year, and the glossary says so. The birds worked this out themselves: all three
reflections on 2026-09-21 said *"check calendar years before offering departure advice"*.

**Senders** (`0.12.0`) — the Sources card's **Senders…** button (also Settings → Messages). The
top list is the numbers read without a card: the carriers that text a delivery come built in
(FedEx Delivery Manager 1-800-463-3339 and its two RCS business agents, UPS My Choice 69877,
USPS 28777, Amazon 262966) and can be removed; below it, **texted lately, not read** — every number that texted in the last two
weeks and was skipped, with how many texts and how lately, never the words — so allowing one is
a name ("Instacart") and **Read**, not a number copied off the phone. The name is what the birds
hear: `house · delivery.arrived = "FedEx: package left at the front door (texted 2:10 PM)"`. An
allowed sender's texts are read for a delivery or a **notice** (`0.14.0`) - see below; a person is mapped in People, not allowed
here. (A FedEx package came on 2026-09-18 and the birds never knew: nothing was listed, and
nothing meant nobody.)

Each such text is read by **Apple Intelligence on this Mac** into a kind and a few words —
*visit* ("on the way", "running late, there by 6"), *request* ("asked April to grab milk"),
*news* ("got the job"), *delivery* — or *nothing*, which is most of them. The words go to the
world on the person, with when they were texted beside them: `person:jesse · visitor.expected =
"on the way (texted 1:40 PM)"` for two hours (or until three hours past a time the text names,
so "there by 6" holds until 9); `person.asked_april` for a day; `person.news` for a week;
`house · delivery.arrived` for six hours, the same fact the mail's rule makes. What runs out is
let go; the world had the `valid_to` all along. **The text itself is never written down and
never leaves the Mac**; `message-readings.log` records when, from which number, and what it
became. Without Apple Intelligence nothing is read — there is no deterministic reading of a
text — and the row says so. The Sources card lists what the texts have said lately.

The moment this is for, from the plan: Jesse texts "on my way" at 1:40; the driveway camera at
1:58; "Hi Jesse! April, Jesse's here." — the text is the fact, the truck is the happening, and
the greeting is the bird's own.

## Weather (`0.2.0`, plan step 2)

Settings → **Weather**: turn it on. The house is wherever this Mac is: macOS asks once whether
the Bridge may know its location (System Settings → Privacy & Security → Location Services if
you said no), the Bridge remembers the fix so a restart does not wait for one, and re-checks on
each start in case the Mac moved. Turn off "The house is wherever this Mac is" to type
coordinates instead. The Bridge asks WeatherKit once an hour — the daily forecast, the next two days by the
hour, any alerts — and casts facts on `place:outside` (the Place field, if the house's outside is
called something else), each holding until the end of the period it describes, and only when its
value changes:

- `forecast.today` — "Partly cloudy, high 61°, low 52°, 30% chance of rain (about a quarter
  inch)", with `forecast.today.high_f`, `.low_f`, `.rain_chance_percent`, `.rain_in` beside it;
- `forecast.tonight` — the evening hours summed up; `forecast.tomorrow` and its numbers;
- `forecast.next_rain` — "this evening around 6 PM, 70% chance", or "not in the next two days";
  holds only until the rain comes;
- `sun.rise`, `sun.set` — clock times, which here are the fact;
- `weather.alert` — an alert in force, until it expires.

The meanings are seeded into the world's glossary when a source starts; a meaning the Bridge
itself wrote last is brought up to date when its words change (since `0.7.1`), and a Wizard's
rewording is never overwritten. **Read now** in the Sources card reads the sky without waiting for the hour. The
Apple Weather mark and the data-sources link are shown in the Sources card, as Apple's terms
require. A failed reading shows the source as degraded with the reason; the Bridge tries again on
the hour.

## What it does (`0.1.0`, plan step 1)

- **Talks to one world.** Settings (⌘,) hold the world's address (default
  `server.prod.chirpchirp.dev:443`, TLS), the proxy if any, and the house it speaks for
  (`house:aprils-nest`). The window's title bar shows the effective `/world/v1`.
- **A durable outbox.** Every fact goes to `~/Library/Application Support/Information
  Bridge/outbox.json` first, then to the world in order, at least once, with backoff from two
  seconds to five minutes — a hundred at a time through `events:batch` when there is a backlog
  (`0.5.1`), so a first read of a calendar clears in seconds. A world that is down, a laptop asleep, a proxy that blinks: the fact
  waits and goes when it can. The world deduplicates on the source's item id, so a retry that
  already landed is a no-op. The window shows what is waiting, what was delivered, the last error,
  and when it will try again.
- **Its own heartbeat.** `thing:information-bridge · bridge.online = "Information Bridge 0.1.0 on
  <mac>"`, valid an hour, re-cast every thirty minutes: a Bridge that stops is a fact that
  expires. The Viewer shows the Bridge as an entity.
- **Cast a test fact** (toolbar, or the menu bar): `house:aprils-nest · bridge.hello`, valid a
  minute, through the real outbox. Watch it arrive on the Viewer's timeline as `bridge:app`,
  and Forget it if you like.
- **Sources**, all off — Weather, Address Book, Calendar, Mail, Messages — each with the step of
  the plan that brings it to life. Nothing is read until then.
- **Sent to the world:** the last fifty facts, as `subject · predicate = value`. Never the
  sources.

## The world, read back (`0.11.1`; both ways since `0.11.3`)

A source's ledger is the Bridge's memory of what it cast; the world is the truth it must
match - in both directions. An event the calendars have whose facts the world lacks is cast
again whatever the ledger remembers (`0.11.3`: the ghost sweep's first night took the
calendar down, and the ledger, remembering it had cast everything, would never have put it
back). When the two part - a Bridge moved to another Mac whose ledger never cast what the old
one did, a ledger lost - a deleted event would linger, because nothing knew to take it back.
April deleted tomorrow's bloodwork; the laptop's ledger had never cast it (cottontail's
Bridge had), and the world kept announcing it. So on every poll the calendar and reminders
sources also read back what the world holds under their family (`calendar.*`, `reminder.*`)
and retract any entity they no longer want - for the calendar, only inside its read window
(90 days back, a year ahead). The retraction's `source_event_id` starts with `ghost:`. **Only a
source that saw something takes anything back** (`0.11.2`): a read that found nothing says
nothing about the world. On its first night the mirror ran on a laptop whose allowed-calendars
list matched none of the calendars there - the read returned nothing, every event in the
window looked like a ghost, and the calendar came down; that read now fails loudly instead
("none of the allowed calendars (…) is on this Mac; here: …") and the poll retracts nothing.
Check the Calendar source's line in the window after moving the Bridge to a new Mac.

## Every fact the Bridge sends

A `facts.given` event: source `bridge:<source>` of kind `bridge`, `source_event_id` the item's own
stable id, epistemic `reported`, and usually `valid_for_seconds` — a delivery is today's, a visitor
is Thursday's. April can Forget any of it in the Viewer.

## Provisioning

Automatic signing on the Creature developer team. The App ID has **WeatherKit** ticked under App
Services on developer.apple.com (April registered it by hand on 2026-09-14) and the entitlement is
in `Information_Bridge.entitlements`. TCC
permissions — Contacts, Calendars, Full Disk Access — are asked for by the step that needs them.
