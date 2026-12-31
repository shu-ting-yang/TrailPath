import Foundation

// Calendar-day arithmetic deliberately uses local civil dates, not 86,400-second offsets.
enum Days {
    static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; return c }
    static func day(_ d: Date) -> Date { cal.startOfDay(for: d) }
    static func add(_ d: Date, _ n: Int) -> Date {
        // Adding whole days to a civil date cannot fail in practice; fall
        // back to the same day rather than crashing if it ever does.
        cal.date(byAdding: .day, value: n, to: day(d)) ?? day(d)
    }
    static func between(_ a: Date, _ b: Date) -> Int { cal.dateComponents([.day], from: day(a), to: day(b)).day ?? 0 }
    static func key(_ d: Date) -> String {
        let p = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }
    static func date(_ s: String) -> Date { let p = s.split(separator: "-").compactMap { Int($0) }; guard p.count == 3, let d = cal.date(from: DateComponents(year:p[0],month:p[1],day:p[2])) else { return day(Date()) }; return d }
    static func monday(_ d: Date) -> Date { add(d, -((cal.component(.weekday, from:d)+5)%7)) }
    static func time(_ d: Date, hour: Int = 7, minute: Int = 0) -> Date { cal.date(bySettingHour:hour, minute:minute, second:0, of:day(d)) ?? day(d) }
    // EventKit treats an all-day event's end as the last moment of its final day, not as an
    // exclusive next-day midnight (Google Calendar's convention). Writing next-day midnight
    // therefore produced two-day events once synced to Google, so end all-day events at
    // 23:59:59 on their only day.
    static func allDayEnd(_ d: Date) -> Date { cal.date(bySettingHour:23, minute:59, second:59, of:day(d)) ?? day(d) }
    // Whole days covered by an all-day event, accepting either end convention on read-back:
    // 23:59:59 on the final day (EventKit) or midnight after it (Google). The pre-fix
    // two-day Rest events read back as a span of 2 under both conventions.
    static func allDaySpan(start: Date, end: Date) -> Int {
        if end == day(end) { return max(1, between(start, end)) }
        return max(1, between(start, end) + 1)
    }
}

enum RaceKind: String, Codable, CaseIterable, Identifiable {
    case half = "Half marathon", marathon = "Road marathon", trail25 = "25K trail", hike = "Multi-day hike", ultra50 = "50K", ultra100 = "100K", ultra100M = "100 miles"
    var id: String { rawValue }
    // Unknown future kinds decode as marathon rather than failing the whole plan/sync payload.
    init(from decoder: Decoder) throws { let raw=try decoder.singleValueContainer().decode(String.self); self=RaceKind(rawValue:raw) ?? .marathon }
    var taper: Int { switch self { case .half: 5; case .marathon: 14; case .trail25: 7; case .hike: 7; case .ultra50: 14; case .ultra100: 21; case .ultra100M: 21 } }
    var recovery: Int { switch self { case .half: 5; case .marathon: 14; case .trail25: 7; case .hike: 10; case .ultra50: 14; case .ultra100: 21; case .ultra100M: 28 } }
    var minimumBuild: Int { switch self { case .half: 6; case .marathon: 12; case .trail25: 4; case .hike: 8; case .ultra50: 16; case .ultra100: 20; case .ultra100M: 24 } }
    // Peak weekly minutes on feet. OCC peak is 8-10 h/week; growth from the
    // measured baseline still bounds how fast the target can rise.
    var peak: Int { switch self { case .half: 240; case .marathon: 300; case .trail25: 330; case .hike: 480; case .ultra50: 540; case .ultra100: 600; case .ultra100M: 660 } }
    var prerequisite: RaceKind? { switch self { case .ultra100: .ultra50; case .ultra100M: .ultra100; default: nil } }
    var isTrail: Bool { self != .marathon && self != .half }
    // Peak weekly vertical gain budget (metres) in the specific block.
    // OCC is ~3,500 m+ over 60 km; 2,500-3,800 m/week is the research range
    // for its peak weeks, scaled down for shorter/flatter targets.
    var verticalPeak: Int {
        switch self {
        case .half: return 600
        case .marathon: return 800
        case .trail25: return 1800
        case .hike: return 2500
        case .ultra50: return 3200
        case .ultra100: return 4000
        case .ultra100M: return 5000
        }
    }
    // Descent budget as a fraction of ascent. Trail targets need descent
    // tracked separately (gym ascent work has no descent); road targets less.
    var descentRatio: Double { isTrail ? 0.85 : 0.5 }
    // Fuelling ceiling to gut-train toward, grams of carbohydrate per hour.
    var fuelCap: Int {
        switch self {
        case .half: return 60
        case .marathon: return 75
        case .trail25: return 70
        case .hike: return 70
        case .ultra50, .ultra100, .ultra100M: return 90
        }
    }
    // UTMB Index category required to enter a Final of this kind.
    var requiredIndex: UTMBCategory? {
        switch self {
        case .ultra50: return .k20
        case .ultra100: return .k50
        case .ultra100M: return .k100
        default: return nil
        }
    }
}

// UTMB World Series race categories. Finishing earns Running Stones
// (1/2/3/4 by category, doubled at a Major) and a UTMB Index in that
// category; both need a finish within the previous 24 months to enter a
// Final lottery, and each stone is an extra lottery chance.
enum UTMBCategory: String, Codable, CaseIterable, Identifiable {
    case k20 = "20K", k50 = "50K", k100 = "100K", k100M = "100M"
    var id: String { rawValue }
    var rank: Int {
        switch self { case .k20: return 1; case .k50: return 2; case .k100: return 3; case .k100M: return 4 }
    }
    var baseStones: Int { rank }
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = UTMBCategory(rawValue: raw) ?? .k20
    }
}

struct StoneRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var eventName: String
    var date: Date
    var category: UTMBCategory
    var stones: Int
    var isMajor = false
}
struct Race: Codable, Identifiable, Equatable {
    var id = UUID(); var name: String; var kind: RaceKind; var start: Date; var end: Date; var completed = false
    // Race-demand model and UTMB entry data, filled in when known.
    var distanceKm: Double? = nil
    var elevationGain: Int? = nil
    var elevationLoss: Int? = nil
    var cutoffMinutes: Int? = nil
    var utmbCategory: UTMBCategory? = nil
    // Stones this finish would earn if completed (doubled at a Major).
    // Planned races project the bank; banked stones live in StoneRecords.
    var stonesAwarded: Int? = nil
    var isMajor: Bool? = nil
    var kmEffort: Double? {
        guard let distanceKm else { return nil }
        return distanceKm + Double(elevationGain ?? 0) / 100
    }
    static func defaults() -> [Race] { [
        Race(name:"Cambridge Half",kind:.half,start:Days.date("2027-03-14"),end:Days.date("2027-03-14")),
        Race(name:"Paris Marathon",kind:.marathon,start:Days.date("2027-04-04"),end:Days.date("2027-04-04")),
        Race(name:"Eryri 25K",kind:.trail25,start:Days.date("2027-05-16"),end:Days.date("2027-05-16")),
        Race(name:"Tour du Mont Blanc",kind:.hike,start:Days.date("2027-08-26"),end:Days.date("2027-09-06")) ] }
}
struct Pause: Codable, Identifiable, Equatable {
    var id = UUID(); var start: Date; var end: Date; var label = "Travel / recovery"
    func contains(_ d: Date) -> Bool { Days.day(start) <= Days.day(d) && Days.day(d) <= Days.day(end) }
}
enum Sport: String, Codable, CaseIterable {
    case run, trail, hike, strength, cross, rest, race
    var title: String { switch self { case .run: "Easy run"; case .trail: "Trail / hills"; case .hike: "Uphill hike"; case .strength: "Strength"; case .cross: "Cross-training"; case .rest: "Rest"; case .race: "Event" } }
    var aerobic: Bool { [.run,.trail,.hike,.cross,.race].contains(self) }
    var foot: Bool { [.run,.trail,.hike,.race].contains(self) }
}
struct Activity: Codable, Identifiable, Equatable {
    var id: String; var start: Date; var minutes: Int; var km: Double?; var elevation: Double?; var hr: Double?; var sport: Sport; var title: String; var source: String; var kcal: Double? = nil; var indoor: Bool? = nil
    var dataScore: Int { (km == nil ? 0 : 2) + (elevation == nil ? 0 : 2) + (hr == nil ? 0 : 1) + (kcal == nil ? 0 : 1) }
}
struct Session: Identifiable, Codable, Equatable {
    var id: String; var date: Date; var title: String; var sport: Sport; var minutes: Int; var detail: String; var phase: String; var fixed = false; var allDay = false
    // Prescribed vertical gain/loss (metres) and fuelling target
    // (grams of carbohydrate per hour), where relevant.
    var verticalGain: Int? = nil
    var verticalLoss: Int? = nil
    var fuelGramsPerHour: Int? = nil
}
struct Edit: Codable, Equatable {
    var date: Date; var title: String; var minutes: Int; var allDay = false; var skipped = false
}
// `days` is the all-day span (nil for timed events, and in state saved before it existed,
// so old local state still decodes). It lets sync spot and repair over-long all-day events.
struct PublishedEvent: Codable, Equatable { var date: Date; var title: String; var minutes: Int; var allDay: Bool; var days: Int? = nil }
struct PlanState: Codable {
    var races = Race.defaults(); var pauses: [Pause] = []; var periodStarts: [Date] = []; var manualPeriods: [Date] = []; var restDays = 4
    var baseline = 140; var activityHistoryConfirmed = false; var anchor = Days.date("2026-12-21")
    var activities: [Activity] = []; var edits: [String:Edit] = [:]; var done: Set<String> = []; var calendarID = ""; var published: [String:PublishedEvent] = [:]
    var painHold = false
    // UTMB entry planning and readiness inputs.
    var stoneRecords: [StoneRecord] = []
    var targetStones = 10
    var mobilityBoost = false
    var ferritinChecked: Date? = nil
    // Swimming/boxing access ends late February 2027; until then Friday is
    // easy cross-training, after that it becomes the second strength session.
    var crossTrainingUntil: Date? = Days.date("2027-02-28")
    // Usual start time for unedited sessions. Shuting trains in the evening
    // after work; 18:30 every day (weekends included) is her chosen default.
    // Individually edited sessions keep their own date/time.
    var sessionHour = 18
    var sessionMinute = 30

    init() {}

    // Tolerant decoding: state saved by older app versions (missing newer
    // keys) must still load, with defaults for anything absent.
    enum CodingKeys: String, CodingKey {
        case races, pauses, periodStarts, manualPeriods, restDays, baseline
        case activityHistoryConfirmed, anchor, activities, edits, done
        case calendarID, published, painHold
        case stoneRecords, targetStones, mobilityBoost, ferritinChecked
        case crossTrainingUntil, sessionHour, sessionMinute
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        races = try c.decodeIfPresent([Race].self, forKey: .races) ?? Race.defaults()
        pauses = try c.decodeIfPresent([Pause].self, forKey: .pauses) ?? []
        periodStarts = try c.decodeIfPresent([Date].self, forKey: .periodStarts) ?? []
        manualPeriods = try c.decodeIfPresent([Date].self, forKey: .manualPeriods) ?? []
        restDays = try c.decodeIfPresent(Int.self, forKey: .restDays) ?? 4
        baseline = try c.decodeIfPresent(Int.self, forKey: .baseline) ?? 140
        activityHistoryConfirmed = try c.decodeIfPresent(Bool.self, forKey: .activityHistoryConfirmed) ?? false
        anchor = try c.decodeIfPresent(Date.self, forKey: .anchor) ?? Days.date("2026-12-21")
        activities = try c.decodeIfPresent([Activity].self, forKey: .activities) ?? []
        edits = try c.decodeIfPresent([String: Edit].self, forKey: .edits) ?? [:]
        done = try c.decodeIfPresent(Set<String>.self, forKey: .done) ?? []
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID) ?? ""
        published = try c.decodeIfPresent([String: PublishedEvent].self, forKey: .published) ?? [:]
        painHold = try c.decodeIfPresent(Bool.self, forKey: .painHold) ?? false
        stoneRecords = try c.decodeIfPresent([StoneRecord].self, forKey: .stoneRecords) ?? []
        targetStones = try c.decodeIfPresent(Int.self, forKey: .targetStones) ?? 10
        mobilityBoost = try c.decodeIfPresent(Bool.self, forKey: .mobilityBoost) ?? false
        ferritinChecked = try c.decodeIfPresent(Date.self, forKey: .ferritinChecked)
        crossTrainingUntil = try c.decodeIfPresent(Date.self, forKey: .crossTrainingUntil)
            ?? Days.date("2027-02-28")
        sessionHour = min(23, max(0, try c.decodeIfPresent(Int.self, forKey: .sessionHour) ?? 18))
        sessionMinute = min(59, max(0, try c.decodeIfPresent(Int.self, forKey: .sessionMinute) ?? 30))
    }
}

enum Planner {
    // The preference is four days from a logged start, not a predicted 28-day cycle.
    static func period(_ s: PlanState, _ d: Date) -> Bool { (s.periodStarts+s.manualPeriods).contains { (0..<s.restDays).contains(Days.between($0,d)) } }
    static func merge(_ records: [Activity]) -> [Activity] {
        // HealthKit can contain the same workout written by multiple apps.
        // Prefer the most complete record; never add duplicate durations or distances.
        var output: [Activity] = []
        for a in records.sorted(by: { $0.dataScore == $1.dataScore ? $0.id < $1.id : $0.dataScore > $1.dataScore }) {
            if output.contains(where: { b in
                if a.id == b.id { return true }
                guard abs(a.start.timeIntervalSince(b.start)) < 120,
                      abs(a.minutes-b.minutes) <= max(2,Int(Double(max(a.minutes,b.minutes))*0.10)),
                      (a.sport == b.sport || ([Sport.run,.trail].contains(a.sport) && [Sport.run,.trail].contains(b.sport))) else { return false }
                if let x=a.km, let y=b.km { return abs(x-y) <= max(0.25,max(x,y)*0.10) }
                return true
            }) { continue }
            output.append(a)
        }
        return output.sorted { $0.start > $1.start }
    }
    static func base(_ s: PlanState, today: Date) -> Int {
        guard s.activityHistoryConfirmed else { return max(40,min(600,s.baseline)) }
        let totals = (0..<4).map { w in s.activities.filter { a in let age = Days.between(a.start,today); return age >= w*7+1 && age <= w*7+7 && a.sport.foot && !s.races.contains(where: { Days.day($0.start)<=Days.day(a.start) && Days.day(a.start)<=Days.day($0.end) }) }.reduce(0) { $0+$1.minutes } }
        guard totals.filter({$0>0}).count >= 2 else { return min(s.baseline,90) }
        return max(40,min(600,totals.reduce(0,+)/4))
    }
    // MARK: Vertical, fuelling, guardrails

    /// Weekly vertical gain budget. Builds from ~35% of the kind's peak
    /// toward the full peak over the build, reduced in deload/taper weeks.
    /// A known race climb overrides the generic peak at ~75% of race gain
    /// (OCC: 3,500 m+ -> ~2,625 m peak week, inside the 2,500-3,800 range).
    static func weeklyVertical(kind: RaceKind, race: Race?, week: Int,
                               deload: Bool, taper: Bool, daysLeft: Int) -> Int {
        var peak = Double(kind.verticalPeak)
        if let gain = race?.elevationGain, gain > 0 {
            peak = min(4000, max(400, Double(gain) * 0.75))
        }
        let buildFraction = min(1.0, 0.35 + 0.05 * Double(max(0, week)))
        var target = peak * buildFraction
        if deload { target *= 0.65 }
        if taper { target *= daysLeft <= 7 ? 0.3 : 0.5 }
        return Int((target / 50).rounded()) * 50
    }

    /// Fuelling target for a session, gut-trained upward by ~5 g/h every
    /// two build weeks toward the kind's ceiling. Only sessions of 90+
    /// minutes carry a target; feed every 20-30 min from minute 30.
    static func fuelTarget(kind: RaceKind, week: Int, minutes: Int) -> Int? {
        guard minutes >= 90 else { return nil }
        let progressed = 50 + 5 * (max(0, week) / 2)
        return min(kind.fuelCap, progressed)
    }

    /// Longest completed foot session in the 30 days before a date.
    static func longestRecent(_ s: PlanState, before date: Date) -> Int? {
        s.activities
            .filter { $0.sport.foot && (1...30).contains(Days.between($0.start, date)) }
            .map(\.minutes).max()
    }

    /// Long-run spike guardrail: a single run more than ~10% longer than
    /// the longest of the previous 30 days carries materially higher
    /// overuse-injury risk. Applied only with confirmed history, so an
    /// incomplete import cannot silently shrink the plan.
    static func longRunCap(_ s: PlanState, before date: Date) -> Int? {
        guard s.activityHistoryConfirmed,
              let longest = longestRecent(s, before: date), longest >= 60
        else { return nil }
        return Int(Double(longest) * 1.10)
    }

    // MARK: Running Stones / UTMB Index / lottery

    static func bankedStones(_ s: PlanState) -> Int {
        s.stoneRecords.reduce(0) { $0 + $1.stones }
    }
    /// Stones earned within the last 24 months; entry requires at least one
    /// fresh stone even though the bank itself never expires.
    static func freshStones(_ s: PlanState, at date: Date) -> Int {
        s.stoneRecords
            .filter { (0...730).contains(Days.between($0.date, date)) }
            .reduce(0) { $0 + $1.stones }
    }
    /// Bank plus stones planned future races would earn if finished.
    static func projectedStones(_ s: PlanState, today: Date) -> Int {
        bankedStones(s) + s.races
            .filter { !$0.completed && Days.day($0.start) >= Days.day(today) }
            .reduce(0) { $0 + ($1.stonesAwarded ?? 0) }
    }
    /// A valid Index needs a finish in at least the required category
    /// within the previous 24 months (stone records or completed races).
    static func indexValid(_ s: PlanState, category: UTMBCategory, at date: Date) -> Bool {
        let fromRecords = s.stoneRecords.contains {
            $0.category.rank >= category.rank
                && (0...730).contains(Days.between($0.date, date))
        }
        let fromRaces = s.races.contains {
            $0.completed && ($0.utmbCategory?.rank ?? 0) >= category.rank
                && (0...730).contains(Days.between($0.end, date))
        }
        return fromRecords || fromRaces
    }

    static func warnings(_ s: PlanState, today: Date) -> [String] {
        var results: [String] = []
        for r in s.races.sorted(by: {$0.start<$1.start}) where Days.day(r.start)>=Days.day(today) {
            let prev = s.races.filter { $0.id != r.id && $0.end < r.start }.max(by: {$0.end<$1.end})
            let gapStart = prev?.kind == .half ? s.anchor : max(s.anchor,prev.map {Days.add($0.end,$0.kind.recovery+1)} ?? s.anchor)
            let weeks = Days.between(gapStart,r.start)/7
            if weeks < r.kind.minimumBuild && r.kind != .trail25 { results.append("\(r.name): only \(max(0,weeks)) build weeks remain; do not compress missed training. Consider postponing or treating as a non-competitive event.") }
            if let p = r.kind.prerequisite, !s.races.contains(where: {$0.kind == p && $0.completed && $0.end < r.start}) { results.append("\(r.name): complete and recover from a \(p.rawValue) first. Higher-distance training is held at the previous stage until confirmed.") }
        }
        for (id,e) in s.edits where !e.skipped && Days.day(e.date)>=Days.day(today) && Days.key(e.date) != id { let target=session(e.date,s,today:today); if target.fixed || (target.sport == .rest && ["Recovery","Pause","Post-event recovery"].contains(target.phase)) { results.append("Moved session \(e.title) conflicts with protected recovery or an event on \(Days.key(e.date)); move it in Calendar or restore the plan. It is not recommended.") } }
        // UTMB entry readiness for the next ultra Final target.
        if let target = s.races.sorted(by: { $0.start < $1.start })
            .first(where: { !$0.completed && Days.day($0.start) >= Days.day(today)
                            && $0.kind.requiredIndex != nil }),
           let required = target.kind.requiredIndex {
            let banked = bankedStones(s)
            let fresh = freshStones(s, at: target.start)
            let projected = projectedStones(s, today: today)
            if fresh == 0 {
                results.append("\(target.name): no Running Stone earned within 24 months of the race yet — entry needs at least one fresh stone plus a valid \(required.rawValue) UTMB Index. Plan a World Series finish before the January lottery.")
            }
            if !indexValid(s, category: required, at: target.start) {
                results.append("\(target.name): no valid \(required.rawValue) UTMB Index yet. A \(required.rawValue)-category (or higher) finish within 24 months is required; non-Series ultras earn no stones and may not count.")
            }
            if projected < s.targetStones {
                results.append("Lottery bank: \(banked) stones banked, \(projected) projected including planned races, target \(s.targetStones). Each stone is an extra chance; a Major finish earns double. \(s.mobilityBoost ? "Low-carbon travel mobility boost (+30%) is on." : "Consider the low-carbon travel mobility boost (+30%) — train travel to Chamonix qualifies.")")
            }
            // Readiness gates and female-health guardrails. No weight-loss
            // or deficit is ever prescribed; adequacy is the intervention.
            let ferritinStale = s.ferritinChecked.map { Days.between($0, today) > 180 } ?? true
            if ferritinStale {
                results.append("Readiness: ferritin not checked in the last 6 months. Ask for ferritin (not just haemoglobin) at the next blood test; iron decisions are medical, not the app's.")
            }
            results.append("Fuelling gate for \(target.name): long days practised at 70-90 g carbohydrate/hour without GI distress above 4/10, protein 104-143 g/day, carbohydrate 5-8 g/kg on moderate days and 8-12 g/kg on heavy days. Never run a deliberate energy deficit in build or peak weeks.")
        }
        // Cycle regularity is a low-energy-availability signal, in-app only.
        let starts = (s.periodStarts + s.manualPeriods)
            .filter { Days.day($0) <= Days.day(today) }.sorted()
        if starts.count >= 2 {
            let gaps = zip(starts.dropFirst(), starts).map { Days.between($1, $0) }
            let recentGaps = Array(gaps.suffix(6))
            let sinceLast = starts.last.map { Days.between($0, today) } ?? 0
            if recentGaps.contains(where: { $0 > 38 || $0 < 21 }) || sinceLast > 45 {
                results.append("Cycle pattern has changed (irregular or missed period). With heavy training this can signal low energy availability — prioritise fuelling and discuss with a GP or sports-medicine clinician rather than training through it.")
            }
        }
        if s.painHold { results.append("Pain / recovery hold is active. No running or racing is recommended until symptoms settle and you are cleared when needed.") }
        return results
    }

    // MARK: Goal progress (simple, honest: time through the build and
    // sessions done/matched so far — never an invented readiness score)
    struct GoalProgress: Equatable {
        var fraction: Double          // 0...1 through build to event start
        var weeksRemaining: Int
        var buildWeek: Int            // 1-based, clamped to totalBuildWeeks
        var totalBuildWeeks: Int
        var phaseLabel: String        // Not started / Build / Taper / Event / Recovery / Completed / Past
        var sessionsDone: Int         // past build sessions marked done or matched
        var sessionsSoFar: Int        // past build sessions prescribed
    }
    static func goalProgress(_ race: Race, _ s: PlanState, today: Date) -> GoalProgress {
        let t = Days.day(today), start = Days.day(race.start), end = Days.day(race.end)
        let prev = s.races.filter { $0.id != race.id && Days.day($0.end) < start }
            .max(by: { $0.end < $1.end })
        // Same build-clock rule as warnings/session: a tune-up half does
        // not restart the next build; other events start after recovery.
        let buildStart = prev?.kind == .half ? s.anchor
            : max(s.anchor, prev.map { Days.add($0.end, $0.kind.recovery + 1) } ?? s.anchor)
        let totalDays = max(1, Days.between(buildStart, start))
        let elapsed = min(max(0, Days.between(buildStart, t)), totalDays)
        let totalWeeks = max(1, (totalDays + 6) / 7)
        let phase: String
        if race.completed { phase = "Completed" }
        else if t > end { phase = "Past — mark completed if you finished" }
        else if t >= start { phase = "Event" }
        else if t < buildStart { phase = "Not started" }
        else if Days.between(t, start) <= race.kind.taper { phase = "Taper" }
        else { phase = "Build" }
        // Count only sessions already prescribed (build start to yesterday,
        // capped at event eve) so the ratio never counts the future.
        var done = 0, soFar = 0
        let lastCounted = min(Days.add(t, -1), Days.add(start, -1))
        if lastCounted >= buildStart {
            var d = buildStart
            while d <= lastCounted {
                let row = session(d, s, today: today)
                if row.minutes > 0 && row.sport != .rest && !row.fixed {
                    soFar += 1
                    if s.done.contains(row.id) || !matches(row, s.activities).isEmpty { done += 1 }
                }
                d = Days.add(d, 1)
            }
        }
        return GoalProgress(
            fraction: race.completed ? 1 : Double(elapsed) / Double(totalDays),
            weeksRemaining: max(0, (Days.between(t, start) + 6) / 7),
            buildWeek: min(totalWeeks, max(1, elapsed / 7 + 1)),
            totalBuildWeeks: totalWeeks,
            phaseLabel: phase,
            sessionsDone: done, sessionsSoFar: soFar)
    }
    /// Pathway stage status for the long-term 50K -> 100K -> 100M ladder.
    static func pathwayStatus(_ kind: RaceKind, _ s: PlanState) -> String {
        if s.races.contains(where: { $0.kind == kind && $0.completed }) { return "Done" }
        if s.races.contains(where: { $0.kind == kind }) { return "Planned" }
        return "Unscheduled"
    }
    static func session(_ date: Date, _ s: PlanState, today: Date) -> Session {
        let d = Days.day(date), id = Days.key(d)
        func make(_ title: String, _ sport: Sport, _ minutes: Int, _ detail: String, _ phase: String, fixed: Bool = false, gain: Int? = nil, loss: Int? = nil, fuel: Int? = nil) -> Session {
            Session(id: id, date: d, title: title, sport: sport, minutes: minutes,
                    detail: detail, phase: phase, fixed: fixed, allDay: fixed,
                    verticalGain: gain, verticalLoss: loss, fuelGramsPerHour: fuel)
        }
        let events = s.races.sorted { $0.start < $1.start }
        let active = events.first { Days.day($0.start)<=d && d<=Days.day($0.end) }
        if let r = active { return make(r.name,r.kind == .hike ? .hike : .race,0, s.painHold || period(s,d) || s.pauses.contains(where:{$0.contains(d)}) ? "Event conflicts with recovery. Reassess participation; do not force it." : "Event day. Follow race/hike logistics and your practiced fueling. Duration is intentionally unset.","Event",fixed:true) }
        if s.painHold { return make("Recovery hold",.rest,0,"Rest or clinician-approved activity; do not catch up later.","Recovery") }
        if period(s,d) { return make("Rest",.rest,0,"Your personal four-day recovery preference. Optional gentle movement if comfortable.","Recovery") }
        if let p = s.pauses.first(where:{$0.contains(d)}) { return make("Rest",.rest,0,"\(p.label). No missed workouts to repay.","Pause") }
        let prev = events.filter { Days.day($0.end)<d }.max(by:{$0.end<$1.end})
        let next = events.first { Days.day($0.start)>d }
        let age = prev.map { Days.between($0.end,d) } ?? 9999
        let left = next.map { Days.between(d,$0.start) } ?? 9999
        let weekday = (Days.cal.component(.weekday,from:d)+5)%7
        if let p = prev, age<=p.kind.recovery {
            let fullRest = p.kind == .half ? 2 : p.kind == .trail25 ? 3 : p.kind == .hike ? 4 : 7
            if age<=fullRest || weekday==0 || weekday==4 { return make("Rest",.rest,0,"Prioritize sleep, food, and symptom recovery after \(p.name).", "Post-event recovery") }
            return make("Gentle recovery",.cross,20,"Easy walk, pool or gentle cycling only if comfortable. No intense exercise.","Post-event recovery")
        }
        let afterPause = s.pauses.contains { (1...7).contains(Days.between($0.end,d)) }
        let afterPeriod = (s.periodStarts+s.manualPeriods).contains { (s.restDays..<(s.restDays+3)).contains(Days.between($0,d)) }
        let anchor = max(s.anchor,prev.map {Days.add($0.end,$0.kind.recovery+1)} ?? s.anchor)
        let week = max(0,Days.between(Days.monday(anchor),Days.monday(d))/7)
        let deload = week%4==3
        let taper = next.map { left <= $0.kind.taper } ?? false
        var kind = next?.kind ?? .ultra50
        if let prerequisite = kind.prerequisite, !events.contains(where:{$0.kind==prerequisite && $0.completed && $0.end<d}) { kind = prerequisite == .ultra100 && !events.contains(where:{$0.kind == .ultra50 && $0.completed && $0.end<d}) ? .ultra50 : prerequisite }
        let baseline = base(s,today:today)
        // Conservative growth bounded by recent actual load; future estimates are not a commitment.
        let futureWeeks = max(0,Days.between(today,d)/7)
        let growthWeeks = min(week, min(18, futureWeeks + 1))
        let cap = next == nil ? min(kind.peak,360) : kind.peak
        var target = min(cap,Int(Double(baseline)*pow(1.055,Double(growthWeeks))))
        if let p = prev, age <= p.kind.recovery+7 { target = Int(Double(target)*0.65) }
        if deload { target = Int(Double(target)*0.75) }
        if taper { target = Int(Double(target)*(left<=7 ? 0.45 : 0.65)) }
        if afterPause { target = Int(Double(target)*0.65) }
        if afterPeriod { target = Int(Double(target)*0.8) }
        let phase = taper ? "Taper" : afterPause ? "Return after break" : afterPeriod ? "Return after rest" : deload ? "Recovery week" : kind == .marathon ? "Marathon build" : kind == .half ? "Half marathon build" : kind == .hike ? "Mountain endurance" : "Trail foundation / build"
        let trail = kind.isTrail
        func dose(_ fraction: Double, cap: Int = 600) -> Int { max(10,min(cap,Int((Double(target)*fraction/5).rounded())*5)) }
        // Weekly vertical budget, allocated across the week's key sessions.
        let verticalWeek = weeklyVertical(kind: kind, race: next, week: week,
                                          deload: deload, taper: taper, daysLeft: left)
        func gainShare(_ fraction: Double) -> Int? {
            let value = Int((Double(verticalWeek) * fraction / 10).rounded()) * 10
            return value > 0 ? value : nil
        }
        func lossShare(_ fraction: Double) -> Int? {
            guard let gain = gainShare(fraction) else { return nil }
            return Int((Double(gain) * kind.descentRatio / 10).rounded()) * 10
        }
        func fuelNote(_ minutes: Int) -> String {
            guard let fuel = fuelTarget(kind: kind, week: week, minutes: minutes) else { return "" }
            return " Fuel at ~\(fuel) g carbohydrate/hour: start by minute 30, then every 20-30 minutes, practising race products; log GI comfort 0-10. Fluid roughly 400-800 ml/hour to thirst/sweat rate."
        }
        if taper && left<=2 { return make("Rest / race preparation",.rest,0,"Sleep, prepare gear and nutrition. Carbohydrate load 8-12 g/kg over the final 36-48 hours. Do not add missed training.",phase) }
        switch weekday {
        case 0: return make("Rest or mobility",.rest,0,"Optional gentle mobility, no required workout. Monday rest is essential after back-to-back weekends.",phase)
        case 1:
            // Tuesday quality: hill threshold for trail targets, strides for road.
            if trail && !taper && !deload && !afterPause && !afterPeriod {
                let minutes = dose(0.22)
                return make("Hill threshold",.trail,minutes,"Warm up easy, then 4-6 x 6 min uphill at threshold effort (treadmill 10-15% or local hill), easy jog/hike down between. Power-hike steep sections with purpose; poles if practising. Finish conversational.",phase,gain:gainShare(0.2),loss:lossShare(0.2),fuel:fuelTarget(kind:kind,week:week,minutes:minutes))
            }
            return make("Easy run + strides",.run,dose(0.22),"Conversational RPE 2-4/10. Flat or easy treadmill; walk breaks are fine. Add 4-6 relaxed 20-second strides if legs feel good.",phase,gain:trail ? gainShare(0.1) : nil,loss:trail ? lossShare(0.1) : nil)
        case 2:
            if taper || afterPause || deload {
                return make("Light mobility",.rest,0,"Gentle mobility and physio exercises only. No heavy lifting in taper, deload or return weeks.",phase)
            }
            return make("Strength A — heavy single-leg",.strength,45,"Office gym. Main lift 3-5 sets of 3-6 at RPE 7-9 (squat or trap-bar deadlift), single-leg RDL and split squat/step-up, slow eccentric step-downs, calf raises straight and bent knee, hip work. Physio exercises and pain-free range come first; stop a set if symptoms flare. Protein 104-143 g today.",phase)
        case 3:
            // Thursday alternates uphill endurance and downhill/eccentric work.
            if trail && !taper && !afterPause && !afterPeriod && !deload {
                let minutes = dose(0.23)
                if week % 2 == 1 {
                    let reps = week < 6 ? "4-6 x 30-60 seconds" : "6-10 x 2-3 minutes"
                    return make("Downhill technique",.trail,minutes,"Warm up, then \(reps) controlled descending on a gentle local slope or stairs: quick light steps, tall posture, walk back up. Soreness beyond 72 hours or strength loss means the dose was too big — halve it next time. Easy running otherwise.",phase,gain:gainShare(0.1),loss:lossShare(0.25),fuel:fuelTarget(kind:kind,week:week,minutes:minutes))
                }
                return make("Uphill endurance",.hike,minutes,"Incline treadmill 10-15% or stepper at easy aerobic effort; hike rather than forcing pace, hands on knees or poles on steep grades. Count machine vertical toward the target. Descent must come from outdoor sessions — gym climbing alone leaves a gap.",phase,gain:gainShare(0.2),loss:lossShare(0.1),fuel:fuelTarget(kind:kind,week:week,minutes:minutes))
            }
            return make("Easy run",.run,dose(0.23),"Conversational effort, no speed target.",phase,gain:trail ? gainShare(0.15) : nil,loss:trail ? lossShare(0.15) : nil)
        case 4:
            if taper { return make("Rest",.rest,0,"Rest before the weekend. In the final three weeks, short heat exposure (overdressed easy movement or sauna) only if already practised and never stacked with hard sessions.",phase) }
            if let until = s.crossTrainingUntil, d <= Days.day(until) {
                return make("Easy cross-training",.cross,25,"Easy swim, cycling or boxing while access lasts (to late February 2027). Keep it genuinely easy before the long session; skip if tired. Cross-training replaces easy volume only, never the long or vertical work.",phase)
            }
            if deload || afterPause || afterPeriod {
                return make("Rest or gentle walk",.rest,0,"No second strength session this week.",phase)
            }
            return make("Strength B — single-leg durability",.strength,40,"Second weekly strength session: split squat, single-leg RDL, step-ups, eccentric calf and step-down work, trunk/hip accessories, 2-4 sets, RPE 6-8 and finish fresh — tomorrow is the long session. Follow physio guidance over this template.",phase)
        case 5:
            var long = dose(0.40,cap:kind == .marathon ? 180 : kind == .half ? 150 : kind == .ultra50 ? 330 : kind == .ultra100 ? 360 : kind == .ultra100M ? 420 : 240)
            var guardrailNote = ""
            if let cap = longRunCap(s, before: d), long > cap {
                long = max(30, cap)
                guardrailNote = " Capped near 1.10x your longest run of the last 30 days — progress duration gradually rather than spiking."
            }
            let detail = (trail
                ? "Long time on feet with climbing: walk steep ascents with purpose, descend gently and technically, practise poles, kit and race fuelling. Stop if pain changes gait."
                : "Easy long run, practise kit and fuelling. Stop if pain changes gait.")
                + fuelNote(long) + guardrailNote
                + ((kind == .ultra100 || kind == .ultra100M) && week%4==2 && !taper ? " Include safe headlamp practice on a familiar route with a companion if appropriate." : "")
            return make(trail ? "Long trail / hike-run" : "Long easy run",trail ? .trail : .run,long,detail,phase,gain:gainShare(trail ? 0.45 : 0.2),loss:lossShare(trail ? 0.45 : 0.2),fuel:fuelTarget(kind:kind,week:week,minutes:long))
        default:
            if taper || deload || afterPause { return make("Rest or gentle walk",.rest,0,"No back-to-back load this week.",phase) }
            // Back-to-back day 2 in the specific block: every third weekend,
            // within 12 weeks of a trail target, at 40-60% of Saturday.
            let backToBack = trail && left <= 84 && week % 3 == 2 && !afterPeriod
            if backToBack {
                let minutes = dose(0.20)
                return make("Back-to-back endurance",.hike,minutes,"Second long day on tired legs: easy hike/run-walk, rolling terrain, keep effort conversational and eat well before, during and after. Monday is full rest." + fuelNote(minutes),phase,gain:gainShare(0.15),loss:lossShare(0.15),fuel:fuelTarget(kind:kind,week:week,minutes:minutes))
            }
            return make(trail ? "Easy hike / run-walk" : "Easy recovery run",trail ? .hike : .run,dose(0.15),"Keep this very easy; optional after a difficult long session. Skip if not recovered.",phase,gain:trail ? gainShare(0.1) : nil,loss:trail ? lossShare(0.1) : nil)
        }
    }
    static func schedule(_ s: PlanState, from: Date, days: Int, today: Date) -> [Session] {
        let start = Days.day(from), end = Days.add(start,days)
        let originals = Set((0..<max(0,days)).map{Days.key(Days.add(start,$0))}).union(s.edits.filter { $0.value.date>=start && $0.value.date<end }.map(\.key))
        var rows: [Session] = []
        for id in originals {
            var a = session(Days.date(id),s,today:today)
            if let e = s.edits[id], !a.fixed { if a.sport == .rest && ["Recovery","Pause","Post-event recovery"].contains(a.phase) { // protected source rest: don't resurrect workouts
                    // The rest row stays even if there was an old override.
                } else { if e.skipped { continue }; a.date=e.date; a.title=e.title; a.minutes=max(0,e.minutes); a.allDay=e.allDay }
            }
            if a.date>=start && a.date<end { rows.append(a) }
        }
        // Do not stack workouts when a move lands on a protected day. Fixed events stay visible.
        return rows.filter { a in a.fixed || a.sport == .rest || !rows.contains(where: { b in Days.key(b.date)==Days.key(a.date) && b.id != a.id && (b.fixed || (b.sport == .rest && ["Recovery","Pause","Post-event recovery"].contains(b.phase))) }) }.sorted { ($0.date,$0.id)<($1.date,$1.id) }
    }
    // Calendar start for a session: all-day stays all-day, an individually
    // edited session keeps its edited time, everything else uses the usual
    // session time setting (default 18:30).
    static func sessionStart(_ row: Session, _ s: PlanState) -> Date {
        if row.allDay || row.minutes == 0 { return Days.day(row.date) }
        if s.edits[row.id] != nil { return row.date }
        return Days.time(row.date, hour: s.sessionHour, minute: s.sessionMinute)
    }
    static func matches(_ a: Session, _ records: [Activity]) -> [Activity] {
        guard a.sport != .rest, a.minutes > 0 else { return [] }
        return records.filter { r in Days.key(r.start)==Days.key(a.date) && (r.sport == a.sport || ([Sport.run,.trail,.hike].contains(r.sport) && [Sport.run,.trail,.hike].contains(a.sport))) }
    }
}

// MARK: - Cloud plan sync payload
// Only plan-defining fields sync. Device-local data stays on the phone:
// imported Health activities and period starts (re-imported from Apple Health),
// and the calendar ID / published-event bookkeeping (specific to this device's calendar).
struct CloudPlan: Codable, Equatable {
    var races: [Race]; var pauses: [Pause]; var manualPeriods: [Date]; var restDays: Int
    var baseline: Int; var anchor: Date; var edits: [String:Edit]; var done: Set<String>; var painHold: Bool
    // Added later; optional in the payload so older cloud documents decode
    // here and older installed apps ignore these keys entirely.
    var stoneRecords: [StoneRecord]? = nil
    var targetStones: Int? = nil
    var mobilityBoost: Bool? = nil
    var ferritinChecked: Date? = nil
    var crossTrainingUntil: Date? = nil
    var sessionHour: Int? = nil
    var sessionMinute: Int? = nil
    init(_ s: PlanState) {
        races=s.races; pauses=s.pauses; manualPeriods=s.manualPeriods; restDays=s.restDays
        baseline=s.baseline; anchor=s.anchor; edits=s.edits; done=s.done; painHold=s.painHold
        stoneRecords=s.stoneRecords; targetStones=s.targetStones
        mobilityBoost=s.mobilityBoost; ferritinChecked=s.ferritinChecked
        crossTrainingUntil=s.crossTrainingUntil
        sessionHour=s.sessionHour; sessionMinute=s.sessionMinute
    }
    // Apply onto local state, preserving device-local fields. Absent newer
    // fields (older cloud document) keep the local values.
    func applied(to s: PlanState) -> PlanState {
        var out=s; out.races=races; out.pauses=pauses; out.manualPeriods=manualPeriods; out.restDays=restDays
        out.baseline=baseline; out.anchor=anchor; out.edits=edits; out.done=done; out.painHold=painHold
        if let stoneRecords { out.stoneRecords=stoneRecords }
        if let targetStones { out.targetStones=targetStones }
        if let mobilityBoost { out.mobilityBoost=mobilityBoost }
        if let ferritinChecked { out.ferritinChecked=ferritinChecked }
        if let crossTrainingUntil { out.crossTrainingUntil=crossTrainingUntil }
        if let sessionHour { out.sessionHour=min(23,max(0,sessionHour)) }
        if let sessionMinute { out.sessionMinute=min(59,max(0,sessionMinute)) }
        return out
    }
}
struct SyncDocument: Codable, Equatable { var version: Int; var updatedAt: String?; var state: CloudPlan? }
struct SyncUpload: Codable, Equatable { var baseVersion: Int; var state: CloudPlan }
enum SyncDecision: Equatable { case uploadFirst, download, push, inSync, conflict }
// Decide what to do after fetching the cloud document.
// localVersion is the cloud version this device last synced with (0 = never).
// dirty means plan fields changed locally since then.
func syncDecision(localVersion: Int, dirty: Bool, remote: SyncDocument) -> SyncDecision {
    if remote.state == nil { return .uploadFirst }            // empty cloud: first migration uploads this phone
    if remote.version == localVersion { return dirty ? .push : .inSync }
    if remote.version > localVersion { return dirty ? .conflict : .download }
    return .conflict                                            // cloud went backwards (e.g. reset): never auto-overwrite
}

// MARK: - Adventure (removable, visual only)
// Two rules, read-only: run/hike km moves the wolf along a real route;
// each completed strength session clears fog ahead. It only reads
// imported activities / done marks and never changes the plan, goals
// or calendar. No deadline, streak, leaderboard or penalty: rest
// loses nothing. Deleting the tab + this section removes the feature.
// Checkpoint coordinates are real places on each route (2 dp, checked
// against public sources 2026-12-30); km-along values are approximate.
struct AdventureCheckpoint: Identifiable, Equatable {
    var name: String; var km: Double; var lat: Double; var lon: Double
    var id: String { name }
    init(_ name: String, _ km: Double, _ lat: Double, _ lon: Double) {
        self.name = name; self.km = km; self.lat = lat; self.lon = lon
    }
}
struct AdventurePoint: Equatable { var lat: Double; var lon: Double }
struct AdventureRoute: Identifiable, Equatable {
    var id: String; var flag: String; var name: String
    var distanceKm: Double; var checkpoints: [AdventureCheckpoint]
    static let all: [AdventureRoute] = [
        .init(id: "larapinta", flag: "", name: "Larapinta", distanceKm: 231, checkpoints: [
            .init("Alice Springs", 0, -23.70, 133.88), .init("Simpsons Gap", 25, -23.67, 133.72),
            .init("Standley Chasm", 65, -23.72, 133.47), .init("Ellery Creek", 130, -23.78, 133.07),
            .init("Ormiston Gorge", 180, -23.63, 132.73), .init("Redbank Gorge", 215, -23.56, 132.52),
            .init("Mount Sonder", 231, -23.60, 132.47)]),
        .init(id: "coast-to-coast", flag: "", name: "Coast to Coast", distanceKm: 306, checkpoints: [
            .init("St Bees", 0, 54.49, -3.59), .init("Ennerdale Bridge", 24, 54.53, -3.43),
            .init("Grasmere", 62, 54.46, -3.02), .init("Patterdale", 77, 54.53, -2.93),
            .init("Shap", 102, 54.53, -2.68), .init("Kirkby Stephen", 134, 54.47, -2.35),
            .init("Reeth", 152, 54.39, -1.94), .init("Richmond", 170, 54.40, -1.74),
            .init("Ingleby Cross", 215, 54.42, -1.31), .init("Blakey Ridge", 247, 54.39, -0.97),
            .init("Grosmont", 268, 54.44, -0.72), .init("Robin Hood's Bay", 306, 54.43, -0.53)]),
        .init(id: "john-muir", flag: "", name: "John Muir Trail", distanceKm: 340, checkpoints: [
            .init("Yosemite Valley", 0, 37.73, -119.56), .init("Tuolumne Meadows", 37, 37.87, -119.35),
            .init("Reds Meadow", 97, 37.62, -119.08), .init("Muir Trail Ranch", 177, 37.27, -118.88),
            .init("Muir Pass", 225, 37.11, -118.67), .init("Rae Lakes", 275, 36.82, -118.41),
            .init("Forester Pass", 310, 36.69, -118.37), .init("Mount Whitney", 340, 36.58, -118.29)]),
        .init(id: "kungsleden", flag: "", name: "Kungsleden", distanceKm: 450, checkpoints: [
            .init("Abisko", 0, 68.35, 18.82), .init("Alesjaure", 35, 68.15, 18.41),
            .init("Sälka", 60, 67.95, 18.29), .init("Nikkaluokta", 107, 67.85, 19.02),
            .init("Saltoluokta", 175, 67.40, 18.52), .init("Kvikkjokk", 245, 66.95, 17.72),
            .init("Jäkkvik", 320, 66.45, 16.97), .init("Ammarnäs", 385, 65.97, 16.20),
            .init("Hemavan", 450, 65.82, 15.09)]),
        .init(id: "lycian-way", flag: "", name: "Lycian Way", distanceKm: 540, checkpoints: [
            .init("Ovacık", 0, 36.58, 29.15), .init("Kabak", 25, 36.47, 29.12),
            .init("Patara", 90, 36.27, 29.31), .init("Kalkan", 115, 36.27, 29.41),
            .init("Kaş", 155, 36.20, 29.64), .init("Demre", 215, 36.24, 29.98),
            .init("Finike", 255, 36.30, 30.15), .init("Adrasan", 330, 36.31, 30.47),
            .init("Çıralı", 375, 36.40, 30.48), .init("Tahtalı Dağı", 430, 36.54, 30.44),
            .init("Geyikbayırı", 540, 36.88, 30.46)]),
        .init(id: "camino", flag: "", name: "Camino Francés", distanceKm: 770, checkpoints: [
            .init("Saint-Jean-Pied-de-Port", 0, 43.16, -1.24), .init("Pamplona", 68, 42.82, -1.64),
            .init("Logroño", 161, 42.47, -2.45), .init("Burgos", 285, 42.34, -3.70),
            .init("León", 465, 42.60, -5.57), .init("Ponferrada", 565, 42.55, -6.59),
            .init("Sarria", 655, 42.78, -7.41), .init("Santiago de Compostela", 770, 42.88, -8.54)]),
        .init(id: "gr10", flag: "", name: "GR10 Pyrenees", distanceKm: 920, checkpoints: [
            .init("Hendaye", 0, 43.37, -1.77), .init("Saint-Jean-Pied-de-Port", 100, 43.16, -1.24),
            .init("Lescun", 230, 42.94, -0.63), .init("Gavarnie", 380, 42.73, -0.01),
            .init("Bagnères-de-Luchon", 520, 42.79, 0.59), .init("Aulus-les-Bains", 620, 42.79, 1.34),
            .init("Mérens-les-Vals", 700, 42.65, 1.83), .init("Vernet-les-Bains", 830, 42.55, 2.39),
            .init("Banyuls-sur-Mer", 920, 42.48, 3.13)]),
        .init(id: "shikoku-88", flag: "", name: "Shikoku 88", distanceKm: 1200, checkpoints: [
            .init("Ryōzen-ji 1", 0, 34.16, 134.50), .init("Yakuō-ji 23", 150, 33.73, 134.53),
            .init("Cape Muroto", 240, 33.25, 134.18), .init("Kōchi", 380, 33.56, 133.53),
            .init("Cape Ashizuri", 560, 32.72, 133.02), .init("Uwajima", 710, 33.22, 132.56),
            .init("Matsuyama", 850, 33.84, 132.77), .init("Takamatsu", 1050, 34.34, 134.05),
            .init("Ōkubo-ji 88", 1200, 34.19, 134.21)]),
    ]
    // Saved state from a removed route lands here; km is recomputed
    // from activities, so nothing accumulated is lost.
    static var fallback: AdventureRoute { all[1] }
    static func named(_ id: String) -> AdventureRoute { all.first { $0.id == id } ?? fallback }
}
struct AdventureProgress: Equatable {
    var kmDone: Double; var fraction: Double; var finished: Bool
    var strengthSessions: Int; var revealedKm: Double
    var unlockedCount: Int
    var elevationGain: Double = 0; var viewpoints: Int = 0
    var viewpointProgress: Double = 0
    /// Clear-circle radius (map points at zoom 1) around the team's
    /// CURRENT position only. Elevation widens this and nothing else:
    /// it never opens spots elsewhere on the map.
    var visibilityRadius: Double = Adventure.baseVisibilityRadius
}

/// Partner contribution to Adventure: aggregate totals only.
/// Deliberately no health data, GPS, dates or per-activity detail,
/// and no per-person split is ever derived or shown — these numbers
/// are only summed into the one team progress. This is the payload
/// a second phone can later sync; until then it is a local mimic /
/// test partner set on this phone only.
struct AdventurePartnerTotals: Codable, Equatable {
    var km: Double = 0
    var strength: Int = 0
    var elevation: Double = 0
    var character: String = "penguin"
    init(km: Double = 0, strength: Int = 0, elevation: Double = 0,
         character: String = "penguin") {
        self.km = max(0, km.isFinite ? km : 0)
        self.strength = max(0, strength)
        self.elevation = max(0, elevation.isFinite ? elevation : 0)
        self.character = Adventure.validCharacter(character, fallback: "penguin")
    }
    // Tolerant decoding: missing keys default, negatives clamp,
    // an unknown character falls back instead of breaking the tab.
    enum CodingKeys: String, CodingKey { case km, strength, elevation, character }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(km: try c.decodeIfPresent(Double.self, forKey: .km) ?? 0,
                  strength: try c.decodeIfPresent(Int.self, forKey: .strength) ?? 0,
                  elevation: try c.decodeIfPresent(Double.self, forKey: .elevation) ?? 0,
                  character: try c.decodeIfPresent(String.self, forKey: .character) ?? "penguin")
    }
}

/// Persisted counters for ONE route. Each map owns its walking km,
/// strength sessions, elevation and partner totals (including the
/// partner character); switching maps never carries numbers across.
/// Own totals are RECOMPUTED from activities/done marks inside a
/// fixed window (windowStart / doneFromDay) on top of a frozen base,
/// so edits, deletions, duplicates and same-count Health replacements
/// are always reflected and storage stays bounded — no seen-ID lists.
/// The base only carries totals accumulated by the old incremental
/// counter before migration; new activity is never frozen into it.
struct AdventureRouteCounter: Codable, Equatable {
    var km: Double = 0
    var strength: Int = 0
    var elevation: Double = 0
    var partnerKm: Double = 0
    var partnerStrength: Int = 0
    var partnerElevation: Double = 0
    var partnerCharacter: String = "penguin"
    var baseKm: Double = 0
    var baseStrength: Int = 0
    var baseElevation: Double = 0
    /// Epoch seconds; only activities starting at/after this count.
    var windowStart: Double = 0
    /// yyyy-MM-dd; only done marks on/after this day count.
    var doneFromDay: String = ""
    /// True once the recompute window above has been set.
    var versioned: Bool = false
    var started: Bool = false
    enum CodingKeys: String, CodingKey {
        case km, strength, elevation, partnerKm, partnerStrength
        case partnerElevation, partnerCharacter, baseKm, baseStrength
        case baseElevation, windowStart, doneFromDay, versioned, started
    }
}
extension AdventureRouteCounter {
    // Tolerant decoding: legacy counters (with seenActivities /
    // seenStrengthDays keys, now ignored) and partial payloads decode
    // with defaults instead of wiping every route's progress.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        km = try c.decodeIfPresent(Double.self, forKey: .km) ?? 0
        strength = try c.decodeIfPresent(Int.self, forKey: .strength) ?? 0
        elevation = try c.decodeIfPresent(Double.self, forKey: .elevation) ?? 0
        partnerKm = try c.decodeIfPresent(Double.self, forKey: .partnerKm) ?? 0
        partnerStrength = try c.decodeIfPresent(Int.self, forKey: .partnerStrength) ?? 0
        partnerElevation = try c.decodeIfPresent(Double.self, forKey: .partnerElevation) ?? 0
        partnerCharacter = Adventure.validCharacter(
            try c.decodeIfPresent(String.self, forKey: .partnerCharacter) ?? "penguin",
            fallback: "penguin")
        baseKm = try c.decodeIfPresent(Double.self, forKey: .baseKm) ?? 0
        baseStrength = try c.decodeIfPresent(Int.self, forKey: .baseStrength) ?? 0
        baseElevation = try c.decodeIfPresent(Double.self, forKey: .baseElevation) ?? 0
        windowStart = try c.decodeIfPresent(Double.self, forKey: .windowStart) ?? 0
        doneFromDay = try c.decodeIfPresent(String.self, forKey: .doneFromDay) ?? ""
        versioned = try c.decodeIfPresent(Bool.self, forKey: .versioned) ?? false
        started = try c.decodeIfPresent(Bool.self, forKey: .started) ?? false
    }
}

/// Own-activity totals inside one route window, before partner sums.
struct AdventureTotals: Equatable {
    var km: Double = 0
    var strength: Int = 0
    var elevation: Double = 0
}

enum Adventure {
    static let fogPerStrengthKm = 25.0
    // One team, one shared km: each member picks an icon and all
    // icons travel together at the team position. No per-person
    // position or split km is ever shown.
    static let teamIcons = ["moro", "san", "ashitaka", "yakul", "catbus", "noface", "jiji", "penguin"]
    static let defaultIcon = "moro"
    static let elevationPerViewpoint = 500.0
    // Elevation visibility: base clear radius around the team, plus
    // one step per 500 m climbed, capped so the whole map never
    // clears from one spot. Applied at the current position only.
    static let baseVisibilityRadius = 48.0
    static let visibilityPerViewpoint = 14.0
    static let maxVisibilityRadius = 132.0
    static func visibilityRadius(elevation: Double) -> Double {
        let gain = max(0, elevation.isFinite ? elevation : 0)
        let steps = Int(gain / elevationPerViewpoint)
        return min(maxVisibilityRadius,
                   baseVisibilityRadius + Double(steps) * visibilityPerViewpoint)
    }
    // Sanity caps per single activity, inclusive at the edge.
    static let maxActivityKm = 300.0
    static let maxActivityElevation = 10000.0

    /// Strength rule, explicit: a strength workout counts; a
    /// cross-training workout counts only when its title says it was
    /// gym/weights work (swim/boxing cross-training does not); a foot
    /// activity titled "gym" is foot km only, never strength as well.
    static func isStrength(_ a: Activity) -> Bool {
        if a.sport == .strength { return true }
        guard a.sport == .cross else { return false }
        return ["strength", "weight", "resistance", "gym"]
            .contains { a.title.localizedCaseInsensitiveContains($0) }
    }

    /// Duplicate imports of the same workout (different Health IDs
    /// from two sources) must count once: same start minute, same
    /// duration and same kind collapse, keeping the largest km /
    /// elevation seen. Same-ID repeats keep the richest record.
    static func deduped(_ activities: [Activity]) -> [Activity] {
        var byID: [String: Activity] = [:]
        for a in activities.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            if let e = byID[a.id], e.dataScore >= a.dataScore { continue }
            byID[a.id] = a
        }
        var groups: [String: Activity] = [:]
        for a in byID.values.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) {
            let kind = a.sport.foot ? "foot" : (isStrength(a) ? "strength" : "other")
            guard kind != "other" else { continue }
            let minute = Int((a.start.timeIntervalSince1970 / 60).rounded())
            let key = "\(kind)|\(minute)|\(a.minutes)"
            if var e = groups[key] {
                e.km = [e.km, a.km].compactMap { $0 }.max()
                e.elevation = [e.elevation, a.elevation].compactMap { $0 }.max()
                groups[key] = e
            } else {
                groups[key] = a
            }
        }
        return Array(groups.values)
    }

    /// Totals from source data inside one route window. Recomputed on
    /// every sync, so edited/deleted activities subtract again,
    /// historical imports before the window and future activities
    /// at/after `until` never count, and duplicates count once.
    /// Strength counts at most once per day (imported, or a manually
    /// marked-done strength plan day).
    static func totals(activities: [Activity], done: Set<String>,
                       state: PlanState, windowStart: Date,
                       doneFromDay: Date, until: Date,
                       today: Date) -> AdventureTotals {
        let mine = deduped(activities.filter {
            $0.start >= windowStart && $0.start < until
        })
        var t = AdventureTotals()
        t.km = mine.filter { $0.sport.foot }
            .compactMap(\.km).filter { $0 > 0 && $0 <= maxActivityKm }.reduce(0, +)
        t.elevation = mine.filter { $0.sport.foot }
            .compactMap(\.elevation).filter { $0 > 0 && $0 <= maxActivityElevation }.reduce(0, +)
        var strengthDays = Set(mine.filter { isStrength($0) }.map { Days.day($0.start) })
        for id in done where Days.date(id) >= Days.day(doneFromDay)
            && Days.date(id) <= Days.day(today) {
            if Planner.session(Days.date(id), state, today: today).sport == .strength {
                strengthDays.insert(Days.date(id))
            }
        }
        t.strength = strengthDays.count
        return t
    }

    /// The km-0 start checkpoint is where the team stands, not a
    /// collected postcard: only checkpoints actually reached count.
    static func unlockedCount(route: AdventureRoute, km: Double) -> Int {
        route.checkpoints.filter { $0.km > 0 && $0.km <= km }.count
    }

    static func makeProgress(route: AdventureRoute, km: Double,
                             strength: Int, elevation: Double) -> AdventureProgress {
        let done = min(route.distanceKm, max(0, km.isFinite ? km : 0))
        let sessions = max(0, strength)
        let gain = max(0, elevation.isFinite ? elevation : 0)
        let next = route.checkpoints.first { $0.km > done }?.km ?? route.distanceKm
        return AdventureProgress(
            kmDone: done,
            fraction: route.distanceKm > 0 ? min(1, done / route.distanceKm) : 0,
            finished: done >= route.distanceKm,
            strengthSessions: sessions,
            revealedKm: min(next, done + Double(sessions) * fogPerStrengthKm),
            unlockedCount: unlockedCount(route: route, km: done),
            elevationGain: gain,
            viewpoints: Int(gain / elevationPerViewpoint),
            viewpointProgress: gain.truncatingRemainder(dividingBy: elevationPerViewpoint) / elevationPerViewpoint,
            visibilityRadius: visibilityRadius(elevation: gain))
    }

    /// Rule 1: foot km since `since` (known km only — missing distance
    /// is never invented) moves the team; passing a checkpoint
    /// unlocks it. Rule 2: each completed strength session clears
    /// `fogPerStrengthKm` more fog ahead — but never beyond the next
    /// checkpoint ahead of the team, so extra sessions simply bank
    /// for later checkpoints. Nothing else counts, nothing is lost.
    static func progress(route: AdventureRoute, activities: [Activity],
                         done: Set<String>, state: PlanState,
                         since: Date, today: Date) -> AdventureProgress {
        let t = totals(activities: activities, done: done, state: state,
                       windowStart: Days.day(since), doneFromDay: Days.day(since),
                       until: Days.add(today, 1), today: today)
        return makeProgress(route: route, km: t.km,
                            strength: t.strength, elevation: t.elevation)
    }

    /// Team progress from a route counter: own totals plus partner
    /// aggregate totals, capped at the route.
    static func progress(route: AdventureRoute, counter: AdventureRouteCounter) -> AdventureProgress {
        makeProgress(route: route, km: counter.km + counter.partnerKm,
                     strength: counter.strength + counter.partnerStrength,
                     elevation: counter.elevation + counter.partnerElevation)
    }

    /// Approved characters only; legacy saved values migrate
    /// ("wolf" from the first prototype is Moro).
    static func validCharacter(_ name: String, fallback: String = defaultIcon) -> String {
        if teamIcons.contains(name) { return name }
        if name == "wolf" { return "moro" }
        return teamIcons.contains(fallback) ? fallback : defaultIcon
    }

    /// Partner totals clamped to this route, so the test-partner
    /// stepper can never store more km than the route has.
    static func clampedPartner(_ t: AdventurePartnerTotals,
                               route: AdventureRoute) -> AdventurePartnerTotals {
        AdventurePartnerTotals(km: min(route.distanceKm, t.km),
                               strength: min(200, t.strength),
                               elevation: min(50000, t.elevation),
                               character: t.character)
    }

    /// One team progress: my progress plus the partner's aggregate
    /// totals, summed with the same rules. The result carries team
    /// sums only — no split, health, GPS or dates.
    static func teamProgress(route: AdventureRoute, mine: AdventureProgress,
                             partner: AdventurePartnerTotals) -> AdventureProgress {
        makeProgress(route: route, km: mine.kmDone + partner.km,
                     strength: mine.strengthSessions + partner.strength,
                     elevation: mine.elevationGain + partner.elevation)
    }

    /// Team position at `km` along the route, interpolated between
    /// checkpoints and clamped to the route ends.
    static func position(route: AdventureRoute, km: Double) -> AdventurePoint {
        let pts = route.checkpoints
        guard let first = pts.first, let last = pts.last else { return AdventurePoint(lat: 0, lon: 0) }
        if km <= first.km { return AdventurePoint(lat: first.lat, lon: first.lon) }
        if km >= last.km { return AdventurePoint(lat: last.lat, lon: last.lon) }
        for i in 1..<pts.count where km <= pts[i].km {
            let a = pts[i - 1], b = pts[i]
            let t = b.km > a.km ? (km - a.km) / (b.km - a.km) : 0
            return AdventurePoint(lat: a.lat + (b.lat - a.lat) * t,
                                  lon: a.lon + (b.lon - a.lon) * t)
        }
        return AdventurePoint(lat: last.lat, lon: last.lon)
    }
}
