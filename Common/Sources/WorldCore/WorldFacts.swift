import Foundation

/// The predicates the world's own reducers produce — a contract shared with the minds, which
/// phrase them for the model and never see the strings themselves.
public enum WorldFacts {
    /// Which region a character's mind is logged into; `null` once it has left.
    public static let characterRegion = "presence.region"
    /// Whether a person is home, away, or unknown.
    public static let personState = "presence.state"
    /// Every fact about where someone is: `presence.state`, and whatever the minds learn -
    /// `presence.location` "at the doctor", `presence.expected` "back by three". An observed
    /// arrival or departure retracts the reported ones.
    public static let presencePrefix = "presence."
    public static let personAudible = "presence.physically_audible"
    /// Someone's pronouns: a bird's as its persona states them, told to the world at login; a
    /// person's from April's address book, through the Bridge. Minds see them beside the name
    /// ("Natty (they/them)"), never as a fact to say.
    public static let pronouns = "identity.pronouns"
    /// What was last said in a region: the trigger and the lines, valid for an hour.
    public static let lastScene = "scene.last"
    /// Who a person is, in a phrase April would use: "April's sister". Stated in `world.json`
    /// until a source (the address book, through the Bridge) can say more.
    public static let personDescription = "person.description"
    /// What a person is to April, in her own words: "Mother", "my contractor".
    public static let personRelationship = "person.relationship"
    /// `person:jesse` `visitor.expected` "this afternoon, to look at the deck" — cast by April
    /// (or the Bridge, from a text), usually with an expiry; a person at the door is then
    /// almost certainly them.
    public static let visitorExpected = "visitor.expected"
    /// `house · house.cameras_quiet` "the yard guy is working", valid an hour: April asked the
    /// birds to let the cameras be for a while. While it holds the house opens no scene for a
    /// camera sighting - the sightings are still recorded - and a bird ends it early with
    /// `none` when she says they may talk about the cameras again. (#220: on 2026-10-06 she
    /// said "ignore the cameras for the next hour" and the world opened 33 camera scenes.)
    public static let camerasQuiet = "house.cameras_quiet"
    /// `house · house.games_quiet` "watching a movie", valid an hour: the same for a team's game
    /// (#272). April: "Beaky, ignore the game for the next hour." The game is still recorded -
    /// `game.playing` keeps the score and the ball - and no scene opens for it.
    public static let gamesQuiet = "house.games_quiet"
    /// `house · house.hearing_quiet` "April asked", valid an hour: the microphones' kill switch
    /// (#357). April: "Beaky, ignore what I say for the next hour." While it holds,
    /// creature-audio-processor turns nothing it hears into text, so nothing reaches the birds
    /// or leaves the house. Nothing she says aloud can end it: a bird ends it with `none` when
    /// she types, or she presses End Now in World Viewer.
    public static let hearingQuiet = "house.hearing_quiet"
    /// `house · house.games_delay` "15", valid until the day ends: how many seconds April's TV
    /// runs behind the game feed (#288). April: "I can just tell Beaky what the latency is of
    /// YouTube TV and she sets it. Have it take effect for just one game." While it holds, every
    /// game event waits that long before the World takes it in; a bird ends it with `none`.
    public static let gamesDelay = "house.games_delay"
    /// `order:*` `order.status`: placed, shipped, out_for_delivery, or delivered (the Bridge).
    public static let orderStatus = "order.status"
    /// `order:*` `order.expected`: the day the mail says it arrives, "September 25, 2026";
    /// gone once it is delivered.
    public static let orderExpected = "order.expected"
    /// Who a person a camera saw turned out to be, as April said: "no Beaky, that was just the
    /// postman". Cast by a mind from her words, on the place.
    public static let sightingIdentified = "sighting.identified"
    /// On an id April's librarian merged away: the id it is now, `place:workshop` for
    /// `thing:workshop-room` (#229). The world's alone - a mind keeping a fact on the merged
    /// id has it filed on the kept one.
    public static let entitySameAs = "entity.same_as"
    /// Where a person's phone says they are: `{latitude, longitude, accuracy_m}`, from the
    /// house (#248). The world's alone, always: a bird is told a place, never a point.
    public static let locationGPS = "location.gps"
    /// Where a person's car says they are: `{latitude, longitude, accuracy_m}`, from the car's
    /// own GPS while she drives and once when it parks (#310). It stands until the car's next
    /// fix: parked, it is still where the car is. The world's alone, always.
    public static let locationCarGPS = "location.car_gps"
    /// On a car's id, whether it is driving: true from `car.trip_started`, false from
    /// `car.parked` (#310). The world's alone: it decides whose fix says where April is.
    public static let carDriving = "car.driving"
    /// Where a person is while out: a link to the place - `person:april presence.place =
    /// place:dentist` - kept by a bird from April's word, for a couple of hours (#248). The
    /// house's arrival or departure ends it, as every reported `presence.*`.
    public static let presencePlace = "presence.place"
    /// Where a place April taught is: `{"type": "Point", "coordinates": [lon, lat], radius_m,
    /// fixes, taught_by}` - GeoJSON, so it can be indexed as it is (#248). Pinned by the world
    /// from her phone's fix when a bird keeps her `presence.place`. The world's alone, always.
    public static let placeGeo = "place.geo"

    // Memory, written by the nightly job (step 4b of the judgement plan).
    /// A human-grained memory on the people, places, or house it is about: `{day, when, what,
    /// salience}` — "Jesse came Sunday afternoon and put the boards on the deck". Kept for
    /// years; handed to a mind while recent and salient.
    public static let memoryEpisode = "memory.episode"
    /// A bird's own paragraph about a day, on the bird: what it came to know.
    public static let memoryReflection = "memory.reflection"
    /// What the flock has come to believe about a person, place, thing, or itself, settled
    /// from many days' episodes by the nightly consolidation: `{kind, what, salience, since,
    /// from}` on the subject, in numbered slots (`memory.belief.1`). `kind` is `habit`,
    /// `preference`, `relationship`, or `self` (a bird's own patterns - what landed, what is
    /// worn out). Kept for good; revised, never aged out.
    public static let memoryBelief = "memory.belief"
    public static let beliefKinds: Set<String> = ["habit", "preference", "relationship", "self"]

    // The calendar, through the Information Bridge: an `event:*` entity per instance.
    /// When an event starts, as a timestamp - the world's own, for its rules and its ranking.
    public static let calendarStartsAt = "calendar.starts_at"
    /// What the event is called, as the calendar has it.
    public static let calendarTitle = "calendar.title"

    /// The kinds of entity a fact's value may point at. A fact whose value is such an id is a
    /// link - `calendar.with = person:jesse` - and the world follows links one hop when it
    /// gathers what a mind is handed.
    public static let linkKinds: Set<String> = [
        "person", "place", "house", "character", "thing", "event", "order", "spell",
    ]

    /// The entity a value points at, if it is a link.
    public static func link(in value: WorldJSONValue) -> EntityID? {
        guard case .string(let raw) = value, let colon = raw.firstIndex(of: ":"),
            linkKinds.contains(String(raw[..<colon])), let id = EntityID(rawValue: raw)
        else { return nil }
        return id
    }

    /// A memory's predicate carries whose it is and its day — `memory.episode.kenny.2026-09-13.2`
    /// — so every bird's memory of every day stands beside the others instead of superseding
    /// them. The family is the predicate without either.
    public static func memoryFamily(of predicate: String) -> String? {
        for family in [memoryEpisode, memoryReflection, memoryBelief]
        where predicate == family || predicate.hasPrefix(family + ".") {
            return family
        }
        return nil
    }

    public static let memoryFamilies = [memoryEpisode, memoryReflection, memoryBelief]

    /// The bird a memory belongs to, from its predicate: `memory.belief.kenny.1` → "kenny".
    /// April: "What was Kenny's reflection?" - there was none; one mind remembered for the
    /// flock. Each bird remembers its own night now, and what it is handed is its own.
    public static func memoryOwner(of predicate: String) -> String? {
        guard let family = memoryFamily(of: predicate) else { return nil }
        let rest = predicate.dropFirst(family.count + 1)
        guard let owner = rest.split(separator: ".").first, !owner.isEmpty,
            !isDayOrSlot(owner)
        else { return nil }
        return String(owner)
    }

    /// Whether a memory's bird lets the others look it up (#243): only `"shared": true` in its
    /// value. Sharing is opt-in, so a memory with no mark - all of those written before the
    /// birds could choose - stays with its bird; they asked for that.
    public static func memoryIsShared(_ value: WorldJSONValue) -> Bool {
        guard case .object(let fields) = value, case .bool(true)? = fields["shared"] else {
            return false
        }
        return true
    }

    /// Whether `fact` may reach the mind whose memories carry `owner` ("kenny"): anything that
    /// is not a memory, that bird's own, or another bird's it shared. `owner` nil - a caller that
    /// did not say which mind it is - sees no bird's private memory.
    public static func memoryVisible(_ fact: Fact, to owner: String?) -> Bool {
        guard let whose = memoryOwner(of: fact.predicate) else { return true }
        return whose == owner || memoryIsShared(fact.value)
    }

    /// `character:kenny` → "kenny": the segment a bird's memories carry.
    public static func memoryOwner(for characterID: EntityID) -> String {
        String(characterID.rawValue.split(separator: ":").last ?? "")
    }

    /// The prefix of everything `characterID` remembers in `family`: `memory.episode.kenny.`
    public static func memoryPrefix(_ family: String, of characterID: EntityID) -> String {
        "\(family).\(memoryOwner(for: characterID))."
    }

    /// A day (`2026-09-13`) or a slot number: the segment that follows the owner, and what
    /// stood where the owner now is before memories were owned.
    private static func isDayOrSlot(_ segment: Substring) -> Bool {
        segment.allSatisfy { $0.isNumber || $0 == "-" }
    }

    // The house, through the Home Assistant adapter (creature-house).
    /// A door's lock: `locked` / `unlocked`.
    public static let doorLock = "door.lock"
    /// A door's contact sensor: `open` / `closed`.
    public static let doorState = "door.state"
    /// Motion in a place right now, `true` / `false`.
    public static let motionActive = "motion.active"
    /// A camera saw someone or something at a place, for a few minutes: `seen.person`,
    /// `seen.vehicle`, `seen.animal`.
    public static let seenPrefix = "seen."
    /// A camera watches this place, so nothing seen is itself a fact.
    public static let cameraWatching = "camera.watching"
    /// A measurement of a place: `environment.<predicate>` (`environment.temperature_f`).
    public static let environmentPrefix = "environment."
    /// What the weather will do: `forecast.today`, `forecast.tomorrow.high_f`, from the Bridge.
    public static let forecastPrefix = "forecast."
    /// A place's readings, folded into one entry for a mind's page - never stored (#231).
    public static let environmentNow = "environment.now"
    /// A place's forecasts, folded into one entry for a mind's page - never stored (#231).
    public static let forecastOutlook = "forecast.outlook"
    /// A calendar event, folded into one entry for a mind's page - never stored (#232).
    public static let calendarEvent = "calendar.event"
    /// A reminder, folded into one entry for a mind's page - never stored (#232).
    public static let reminderItem = "reminder.item"
    /// What a room's screens and speakers are doing, from Home Assistant's media players:
    /// `media.tv` ("on"), `media.source` ("Apple TV, volume 40%"), `media.playing` ("YouTube:
    /// <title>"). State, not story; gone when the device is off.
    public static let mediaPrefix = "media."
    /// The lighting scenes the house offers, on `house:<name>`: an array of names.
    public static let houseScenes = "house.scenes"
    /// The lighting scene the house is set to, on `house:<name>`: a name.
    public static let houseScene = "house.scene"
    /// A scene someone just asked for, on `house:<name>`, valid for a couple of minutes: the
    /// mind is told the house is already doing it.
    public static let houseSceneRequested = "house.scene_requested"

    // A team April follows, from the house's Team Tracker sensor, on `team:<name>` (#269).
    /// The team's next game, once it is published - Team Tracker shows it twelve hours ahead:
    /// `{team, opponent, home_away, kickoff, when}`.
    public static let gameNext = "game.next"
    /// A game the team is playing right now, as `game.next`, with the score, who has the ball
    /// and where (`possession`, `down_distance`), and the game's clock, as of the last score,
    /// change of possession, first down, flag or review.
    public static let gamePlaying = "game.playing"
    /// The team's last game, final: as `game.next`, with `team_score`, `opponent_score` and
    /// `result`, and `ended_at` / `ended` when the house saw the final whistle itself.
    public static let gameLast = "game.last"

    /// What each predicate means, in a sentence a mind can use — the seed for the world's
    /// `fact_kinds`, which a Wizard may edit. Code that produces a predicate is the right place
    /// to say what it means; the world renders facts generically and hands the mind this
    /// glossary for the predicates present, so a new kind of fact needs a sentence here (or a
    /// document in the store), never a phrasing.
    public static let meanings: [String: String] = [
        environmentNow:
            "what the sensors there read right now, all together, each as of its latest reading: temperature, humidity, wind, air (PM2.5 above 35 is unhealthy), pressure, the house's electricity draw, and the daylight outside in lux (under 10 is dark, tens to a few hundred is dusk or dawn, thousands is day; the sky, not the house's lights) with which way it has gone over the last half hour - brightening, steady, or dimming; dimming in the evening is nightfall, at midday a cloud",
        calendarEvent:
            "an event on April's calendar, all in one: what it is called, when (in human terms; a date in another year says so, so one without a year is this year), where, who it is with, and which of her calendars it is on",
        reminderItem:
            "something April means to do, from her Reminders, all in one: what, when it is due (a due date already past is overdue, not done; a date in another year says so), who it concerns, how important, which list, and whether she has done it",
        forecastOutlook:
            "what the weather is expected to do there - today, tonight, tomorrow - in the forecast's own words",
        characterRegion:
            "which room a bird's mind is logged into; the region this scene is in is the room you are in",
        personState: "whether a person is home or away, as far as the house can tell",
        presencePlace:
            "where a person is while out, as a place: April's own word, for a couple of hours, or the world's inference from her phone at a place she taught, until a fix shows her elsewhere; arriving home or leaving ends it",
        pronouns:
            "the pronouns someone uses - a bird's as it states them, a person's from April's address book; always refer to them this way",
        personAudible:
            "whether a person can hear the room right now; the world uses it to choose between speaking aloud and the phone",
        lastScene:
            "what was said aloud in this room last time, in order - a record of words, not of facts: a bird may have been mistaken, and what you know from the world may have changed since. If April asks something again, answer afresh from what you know now, never by repeating a line; a question answered in an earlier scene has not been answered in this one",
        personDescription: "who a person is, in April's words",
        camerasQuiet:
            "April asked the birds to let the cameras be until this ends, and why; the house opens no scene for a camera sighting while it holds, and the sightings are still recorded",
        gamesQuiet:
            "April asked the birds to let the game be until this ends, and why; the house opens no scene for a score or a change of possession while it holds, and the game is still recorded - the score and who has the ball are still known",
        hearingQuiet:
            "April asked the microphones to ignore everything she says until this ends; nothing said aloud is heard while it holds, and she can still type",
        gamesDelay:
            "how many seconds April's TV runs behind the game feed today; the house holds every play that long, so the birds hear of it as she sees it, and the score you know is the score on her screen",
        visitorExpected:
            "someone April is expecting, and when; a person turning up then is almost certainly them",
        "departure.due":
            "somewhere April has to be, away from the house, and when she should leave to make it - from her calendar and the travel time to the place",
        memoryEpisode:
            "something that happened, as you remember it - when (in human terms, not a clock), who, what, and how much it mattered; your own memory, kept for years",
        memoryReflection: "what you came to know on a day, in your own words; your own reflection",
        memoryBelief:
            "what you have come to believe over many days - a habit or preference of theirs, what they are to you, or (on yourself) what you tend to do and what is worn out; your own settled view, not an observation; the days it rests on are listed",
        "delivery.expected":
            "a package on its way to the house today: what it is and who is bringing it",
        "delivery.arrived":
            "a package the carrier says it delivered to the house, in the last few hours",
        locationGPS:
            "where a person's phone says they are: latitude, longitude, and how sure, in meters; the world's alone",
        locationCarGPS:
            "where a person's car says they are: latitude, longitude, and how sure, in meters; the world's alone",
        carDriving: "whether the car is driving right now; the world's alone",
        placeGeo:
            "where a place April taught is: a point and how far it reaches, from her phone each time she said she was there; the world's alone",
        entitySameAs:
            "the id this one was merged into by the librarian, with April's approval: the same person, place, or thing, kept under that id from now on",
        sightingIdentified:
            "who the person a camera saw there is: April's own word, which is certain, or the house's assumption - she is home and lives alone, so most likely her; a camera sees a shape, so anything pointing elsewhere outranks the house's guess",
        doorLock:
            "whether the door's deadbolt is thrown, from the smart lock; says nothing about whether the door is open",
        doorState: "whether the door stands open or closed, from its contact sensor",
        motionActive: "the motion sensor in that place is seeing movement right now",
        "seen.person": "a camera's person detector fired there; it cannot tell who",
        "seen.vehicle": "a camera saw a vehicle there; it cannot tell whose",
        "seen.animal": "a camera saw an animal there",
        cameraWatching:
            "a camera watches that place; when it has seen nothing, nothing is there as far as it can tell",
        houseScenes:
            "the lighting scenes the house can set by name; you cannot set them yourself - the house acts when April names one, and you are told here when it does; never say the lights are changing unless told so",
        houseScene: "the lighting scene the house is currently set to",
        houseSceneRequested:
            "April just asked for these lights and the house is setting them right now",
        "media.tv": "whether the TV in that room is on",
        "media.source":
            "what the room's receiver is switched to and how loud, when it is on (\"Apple TV, volume 40%\")",
        "media.playing":
            "what is playing in that room right now - the app and the title, and whether it is paused",
        "environment.temperature_f": "the temperature there, in degrees Fahrenheit",
        "environment.humidity_percent": "relative humidity there, percent",
        "environment.wind_mph": "average wind speed there, miles an hour",
        "environment.rain_today_in": "rain so far today, inches",
        "environment.pressure_hpa":
            "barometric pressure, hectopascals; falling means weather coming",
        "environment.pm25_ugm3":
            "fine particulate air pollution, micrograms per cubic metre; above 35 is unhealthy",
        "environment.light_lux":
            "how bright the daylight is outside, lux: under 10 is dark, tens to a few hundred is dusk or dawn or a dark storm, a few thousand is an overcast day, tens of thousands is sunshine; it is the sky, not the house's lights",
        "environment.light_trend":
            "which way the daylight outside has gone over the last half hour - brightening, steady, or dimming; dimming in the evening is nightfall, at midday a cloud; absent when there is nothing to compare, as all night",
        "environment.power_w": "the whole house's electricity draw right now, watts",
        gameNext:
            "the team's next game: who they play, home or away, and when; it is published on game day, about twelve hours before kickoff, so no next game here says nothing about later ones",
        gamePlaying:
            "a game the team is playing right now: who against, home or away, when it kicked off, the score, and who has the ball and where, as of the last score, change of possession, first down, flag or replay review, with the game's clock then",
        gameLast:
            "the team's most recent finished game: who they played, both scores, whether they won, lost or tied, when it kicked off, and when it ended if the house saw the final whistle (a game runs about three hours)",
    ]
}

/// The events the house adapter posts, from Home Assistant state changes. Source vocabulary
/// (entity IDs, `on`/`off`) stays in the adapter; the world sees doors, motion, people, and
/// measurements.
public enum HouseEvents {
    public static let sourceKind = "home-assistant"
    public static let doorLocked = WorldEventType(rawValue: "door.locked")!
    public static let doorUnlocked = WorldEventType(rawValue: "door.unlocked")!
    public static let doorOpened = WorldEventType(rawValue: "door.opened")!
    public static let doorClosed = WorldEventType(rawValue: "door.closed")!
    public static let motionDetected = WorldEventType(rawValue: "motion.detected")!
    public static let motionCleared = WorldEventType(rawValue: "motion.cleared")!
    /// A camera's smart detection: the best source of what is happening around the house.
    public static let personSeen = WorldEventType(rawValue: "camera.person_seen")!
    public static let vehicleSeen = WorldEventType(rawValue: "camera.vehicle_seen")!
    public static let animalSeen = WorldEventType(rawValue: "camera.animal_seen")!
    /// The end of a long detection: a vehicle that sat in the driveway for two hours has
    /// gone, a person who was about for an hour is no longer seen. `after_seconds` in the
    /// payload says how long they were there. The moment the cleaners leave.
    public static let personGone = WorldEventType(rawValue: "camera.person_gone")!
    public static let vehicleGone = WorldEventType(rawValue: "camera.vehicle_gone")!
    /// What the cameras report about who or what is about - what a quiet hour silences.
    public static let cameraSightings: Set<WorldEventType> = [
        personSeen, vehicleSeen, animalSeen, personGone, vehicleGone,
    ]
    /// The house says a camera watches a place (at startup, per detection mapping).
    public static let cameraWatching = WorldEventType(rawValue: "camera.watching")!
    /// The house's own word on the calendar: an away event's leave-by time is near
    /// (`departure.soon`, the heads-up) or here (`departure.now`), and April is still home.
    public static let departureSoon = WorldEventType(rawValue: "departure.soon")!
    public static let departureNow = WorldEventType(rawValue: "departure.now")!
    /// A reminder fell due while April was home: "call the vet, due at 4:00 PM".
    public static let reminderDue = WorldEventType(rawValue: "reminder.due")!
    /// The world's own word on the sky: the light outside fell through the dusk line in the
    /// afternoon or evening, or rose through it in the morning - once a day each (#223).
    /// `lux` in the payload.
    public static let dusk = WorldEventType(rawValue: "daylight.dusk")!
    public static let dawn = WorldEventType(rawValue: "daylight.dawn")!
    public static let personArrived = WorldEventType(rawValue: "person.arrived")!
    public static let personLeft = WorldEventType(rawValue: "person.left")!
    /// Where a person's phone is now: `latitude`, `longitude`, `accuracy_m` (#248). The
    /// world's alone - never a happening, never handed to a mind, not even in its timeline.
    public static let personLocated = WorldEventType(rawValue: "person.located")!
    public static let measurementChanged = WorldEventType(
        rawValue: "environment.measurement_changed")!
    /// A media player changed what it is doing: `predicate` and the words for it, or `null`
    /// when it went off. Not a story - never a happening, never a scene.
    public static let mediaChanged = WorldEventType(rawValue: "media.changed")!
    /// The house says which scenes it offers (at startup, and when they change).
    public static let scenesOffered = WorldEventType(rawValue: "house.scenes_offered")!
    /// Someone asked for a scene ("Beaky, set the lights to normal evening"); the house acts.
    public static let sceneRequested = WorldEventType(rawValue: "house.scene_requested")!
    /// The house set the scene.
    public static let sceneActivated = WorldEventType(rawValue: "house.scene_activated")!
    /// A team's game, from a Team Tracker sensor (#269), once each: published (`PRE`), under way
    /// (`IN`), final (`POST`). The payload is the game - `team`, `opponent`, `home_away`,
    /// `kickoff` - with the scores once there are any, and a final's `result` and `ended_at`
    /// when the house saw the final whistle. Never a happening; a scene only by a rule.
    public static let gameScheduled = WorldEventType(rawValue: "game.scheduled")!
    public static let gameStarted = WorldEventType(rawValue: "game.started")!
    public static let gameFinal = WorldEventType(rawValue: "game.final")!
    /// Someone scored in a game under way: the game, both scores, `scored_by` (the team's or
    /// the opponent's name; absent when both moved between two looks), the game's `clock`
    /// ("7:12 - 2nd") and its `last_play`. April: "let's send a scene consider on when one of
    /// the teams in the game scores" - a `consider_on` line, so she can take it out again.
    public static let gameScored = WorldEventType(rawValue: "game.scored")!
    /// A score under way taken back with none scored - a play overturned on review: the score
    /// as it now stands, so the World's is right. Its own `consider_on` line: April looks
    /// forward to Mango's commentary on it.
    public static let gameScoreCorrected = WorldEventType(rawValue: "game.score_corrected")!
    /// The ball changed hands in a game under way: the game, both scores, `possession` (the
    /// name of the side that has it now), `down_distance` ("1st & 10 at CHI 25"), the `clock`
    /// and the `last_play` - a punt, a turnover, a kickoff after a score. April: "Let's do
    /// both" - kept in `game.playing`, and a `consider_on` line so the lead may remark on it,
    /// or let a punt go by.
    public static let gamePossession = WorldEventType(rawValue: "game.possession")!
    /// A play under way came out of a replay review (#287): the game as `game.possession`
    /// carries it, with `challenged_by` (the challenger as ESPN writes it, "SEATTLE"; absent
    /// for the booth) and `outcome` (`reversed`, `upheld`, `stands`). ESPN writes a review up
    /// only once it is decided, so this is the ruling, never the flag. April asked whether the
    /// birds could know when a challenge flag is thrown.
    public static let gameReviewed = WorldEventType(rawValue: "game.reviewed")!
    /// The officials enforced a foul on a play under way (#287): the game, with `penalty_on`
    /// (the side's name, or ESPN's short name when it does not match), `foul` ("Defensive Pass
    /// Interference") and `yards`. Declined and offsetting flags are not told.
    public static let gamePenalty = WorldEventType(rawValue: "game.penalty")!
    /// The side with the ball picked up a first down (#287): the game, with `possession` and
    /// the new `down_distance`. April: "Let's also add a scene opener on every first down. I
    /// might have you tone it down, but let's see if that annoys me."
    public static let gameFirstDown = WorldEventType(rawValue: "game.first_down")!
    /// Any other snap in a game under way (#287): the game, with the new `down_distance` and
    /// the `last_play`. April, wishing the birds said more: "Let's try every play and see how
    /// annoying it is." A house question never interrupts a scene, so plays during one go by.
    public static let gamePlay = WorldEventType(rawValue: "game.play")!
    /// Everything a game tells the World - what the game's quiet hour silences.
    public static let games: Set<WorldEventType> = [
        gameScheduled, gameStarted, gameFinal, gameScored, gameScoreCorrected, gamePossession,
        gameReviewed, gamePenalty, gameFirstDown, gamePlay,
    ]
}

/// The events a car posts (#303, `docs/hopper.md`): its own state, on its character's id.
/// April's position comes as `person.located` from the same source, `kind` `car` (#310).
public enum CarEvents {
    public static let sourceKind = "car"
    /// The car started driving, after switching on or after a stop.
    public static let tripStarted = WorldEventType(rawValue: "car.trip_started")!
    /// In park and stopped.
    public static let parked = WorldEventType(rawValue: "car.parked")!
}
