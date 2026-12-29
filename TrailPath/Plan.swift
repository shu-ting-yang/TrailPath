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
    var peak: Int { switch self { case .half: 240; case .marathon: 300; case .trail25: 280; case .hike: 280; case .ultra50: 360; case .ultra100: 480; case .ultra100M: 600 } }
    var prerequisite: RaceKind? { switch self { case .ultra100: .ultra50; case .ultra100M: .ultra100; default: nil } }
}
struct Race: Codable, Identifiable, Equatable {
    var id = UUID(); var name: String; var kind: RaceKind; var start: Date; var end: Date; var completed = false
    static func defaults() -> [Race] { [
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
        if s.painHold { results.append("Pain / recovery hold is active. No running or racing is recommended until symptoms settle and you are cleared when needed.") }
        return results
    }
    static func session(_ date: Date, _ s: PlanState, today: Date) -> Session {
        let d = Days.day(date), id = Days.key(d)
        func make(_ title: String, _ sport: Sport, _ minutes: Int, _ detail: String, _ phase: String, fixed: Bool = false) -> Session { Session(id:id,date:d,title:title,sport:sport,minutes:minutes,detail:detail,phase:phase,fixed:fixed,allDay:fixed) }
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
        let trail = kind != .marathon && kind != .half
        func dose(_ fraction: Double, cap: Int = 600) -> Int { max(10,min(cap,Int((Double(target)*fraction/5).rounded())*5)) }
        if taper && left<=2 { return make("Rest / race preparation",.rest,0,"Sleep, prepare gear and nutrition. Do not add missed training.",phase) }
        switch weekday {
        case 0: return make("Rest or mobility",.rest,0,"Optional gentle mobility, no required workout.",phase)
        case 1: return make("Easy run",.run,dose(0.22),"Conversational RPE 2–4/10. Flat or easy treadmill; walk breaks are fine.",phase)
        case 2: return make(taper || afterPause ? "Light mobility" : "Strength",taper || afterPause ? .rest : .strength,taper || afterPause ? 0 : 30,"Controlled step-ups, calf raises, hip hinge, glute work and core. Pain-free range, 2 sets of 8–12, no failure; follow physio advice.",phase)
        case 3:
            let uphill = trail && !taper && !afterPause && !afterPeriod && !deload
            return make(uphill ? "Uphill endurance" : "Easy run",uphill ? .hike : .run,dose(0.23),uphill ? "Incline treadmill 5–10% or stepper, easy effort. Hike instead of forcing pace. Build gentle downhill practice outdoors when pain-free." : "Conversational effort, no speed target.",phase)
        case 4: return make(taper ? "Rest" : "Easy cross-training",taper ? .rest : .cross,taper ? 0 : 25,"Easy swim, cycling or elliptical. Skip if tired.",phase)
        case 5:
            let long = dose(0.40,cap:kind == .marathon ? 180 : kind == .half ? 150 : 240)
            return make(trail ? "Long trail / hike-run" : "Long easy run",trail ? .trail : .run,long,"Easy time on feet, practice kit and fueling. Walk steep climbs; descend gently. Stop if pain changes gait." + ((kind == .ultra100 || kind == .ultra100M) && week%4==2 && !taper ? " Include safe headlamp practice on a familiar route with a companion if appropriate." : ""),phase)
        default:
            if taper || deload || afterPause { return make("Rest or gentle walk",.rest,0,"No back-to-back load this week.",phase) }
            return make(trail ? "Easy hike / run-walk" : "Easy recovery run",trail ? .hike : .run,dose(0.15),"Keep this very easy; optional after a difficult long session. Skip if not recovered.",phase)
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
    init(_ s: PlanState) {
        races=s.races; pauses=s.pauses; manualPeriods=s.manualPeriods; restDays=s.restDays
        baseline=s.baseline; anchor=s.anchor; edits=s.edits; done=s.done; painHold=s.painHold
    }
    // Apply onto local state, preserving device-local fields.
    func applied(to s: PlanState) -> PlanState {
        var out=s; out.races=races; out.pauses=pauses; out.manualPeriods=manualPeriods; out.restDays=restDays
        out.baseline=baseline; out.anchor=anchor; out.edits=edits; out.done=done; out.painHold=painHold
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
