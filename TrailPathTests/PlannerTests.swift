import XCTest

// The test target compiles TrailPath/Plan.swift directly (the planner is
// Foundation-only), so these run without hosting the app. The same
// behaviours are covered by the standalone Tests/main.swift checks that CI
// runs; keep the two in step when planner behaviour changes.
final class PlannerTests: XCTestCase {
    private let today = Days.date("2026-12-22")

    func testFixedRaceDates() {
        let state = PlanState()
        XCTAssertEqual(
            Planner.session(Days.date("2027-04-04"), state, today: today).title,
            "Paris Marathon")
        XCTAssertEqual(
            Planner.session(Days.date("2027-05-16"), state, today: today).title,
            "Eryri 25K")
        XCTAssertTrue(Planner.session(Days.date("2027-08-26"), state, today: today).fixed)
        XCTAssertTrue(Planner.session(Days.date("2027-09-06"), state, today: today).fixed)
    }

    func testHalfMarathonTuneUpTreatment() {
        var state = PlanState()
        state.races = [
            Race(name: "Cambridge Half", kind: .half,
                 start: Days.date("2027-03-14"), end: Days.date("2027-03-14")),
            Race(name: "Paris Marathon", kind: .marathon,
                 start: Days.date("2027-04-04"), end: Days.date("2027-04-04")),
        ]
        XCTAssertEqual(RaceKind.half.taper, 5)
        XCTAssertEqual(RaceKind.half.recovery, 5)
        XCTAssertEqual(
            Planner.session(Days.date("2027-03-15"), state, today: today).sport, .rest)
        XCTAssertNotEqual(
            Planner.session(Days.date("2027-03-20"), state, today: today).phase,
            "Post-event recovery")
        XCTAssertFalse(Planner.warnings(state, today: today)
            .contains { $0.contains("Paris Marathon: only") })
    }

    func testAllDayRestSpan() {
        let day = Days.date("2026-12-28")
        XCTAssertEqual(Days.key(Days.allDayEnd(day)), "2026-12-28")
        XCTAssertEqual(Days.allDaySpan(start: day, end: Days.allDayEnd(day)), 1)
        XCTAssertEqual(Days.allDaySpan(start: day, end: Days.add(day, 1)), 1)
        XCTAssertEqual(
            Days.allDaySpan(start: day, end: Days.allDayEnd(Days.add(day, 1))), 2)
    }

    func testSyncDecisionsNeverOverwrite() {
        let cloud = CloudPlan(PlanState())
        XCTAssertEqual(
            syncDecision(localVersion: 0, dirty: false,
                         remote: SyncDocument(version: 0, updatedAt: nil, state: nil)),
            .uploadFirst)
        XCTAssertEqual(
            syncDecision(localVersion: 2, dirty: true,
                         remote: SyncDocument(version: 3, updatedAt: nil, state: cloud)),
            .conflict)
        XCTAssertEqual(
            syncDecision(localVersion: 2, dirty: false,
                         remote: SyncDocument(version: 2, updatedAt: nil, state: cloud)),
            .inSync)
    }

    func testUnknownRaceKindDecodesTolerantly() throws {
        let kind = try JSONDecoder().decode(
            RaceKind.self, from: Data("\"Future kind\"".utf8))
        XCTAssertEqual(kind, .marathon)
    }

    func testVerticalAndFuellingBudgets() {
        XCTAssertEqual(Planner.weeklyVertical(kind: .ultra50, race: nil, week: 20,
                                              deload: false, taper: false, daysLeft: 60), 3200)
        XCTAssertEqual(Planner.fuelTarget(kind: .ultra50, week: 16, minutes: 240), 90)
        XCTAssertNil(Planner.fuelTarget(kind: .ultra50, week: 16, minutes: 60))
    }

    func testStoneFreshnessAndIndex() {
        var state = PlanState()
        state.stoneRecords = [StoneRecord(eventName: "Eryri 25K",
                                          date: Days.date("2027-05-16"),
                                          category: .k20, stones: 1)]
        XCTAssertEqual(Planner.bankedStones(state), 1)
        XCTAssertEqual(Planner.freshStones(state, at: Days.date("2028-08-26")), 1)
        XCTAssertEqual(Planner.freshStones(state, at: Days.date("2030-01-01")), 0)
        XCTAssertTrue(Planner.indexValid(state, category: .k20, at: Days.date("2028-08-26")))
        XCTAssertFalse(Planner.indexValid(state, category: .k100, at: Days.date("2028-08-26")))
    }

    func testOldStateDecodesWithDefaults() throws {
        let old = Data(#"{"races":[],"baseline":140}"#.utf8)
        let decoded = try JSONDecoder().decode(PlanState.self, from: old)
        XCTAssertEqual(decoded.targetStones, 10)
        XCTAssertTrue(decoded.stoneRecords.isEmpty)
    }

    func testGoalProgressAndPathway() {
        var state = PlanState()
        state.anchor = Days.date("2027-01-04")
        state.races = [Race(name: "Paris Marathon", kind: .marathon,
                            start: Days.date("2027-04-04"), end: Days.date("2027-04-04"))]
        let mid = Planner.goalProgress(state.races[0], state, today: Days.date("2027-02-15"))
        XCTAssertTrue(mid.fraction > 0.3 && mid.fraction < 0.6)
        XCTAssertEqual(mid.phaseLabel, "Build")
        XCTAssertEqual(Planner.pathwayStatus(.ultra50, state), "Unscheduled")
    }

    func testAdventureTwoRulesFogAndMigration() {
        XCTAssertEqual(AdventureRoute.all.count, 8)
        XCTAssertTrue(AdventureRoute.all.allSatisfy { $0.distanceKm > 200 })
        XCTAssertEqual(AdventureRoute.named("inca-trail").id, "coast-to-coast")
        let route = AdventureRoute.named("coast-to-coast")
        let acts = [
            Activity(id: "a", start: Days.date("2027-01-05"), minutes: 60, km: 10,
                     elevation: nil, hr: nil, sport: .run, title: "Run", source: "test"),
            Activity(id: "b", start: Days.date("2027-01-06"), minutes: 45, km: nil,
                     elevation: nil, hr: nil, sport: .strength, title: "Strength", source: "test"),
            Activity(id: "c", start: Days.date("2027-01-07"), minutes: 30, km: nil,
                     elevation: nil, hr: nil, sport: .cross, title: "Swim", source: "test"),
        ]
        let p = Adventure.progress(route: route, activities: acts, done: [],
                                   state: PlanState(), since: Days.date("2027-01-01"),
                                   today: Days.date("2027-01-10"))
        XCTAssertEqual(p.kmDone, 10)
        XCTAssertEqual(p.strengthSessions, 1)
        XCTAssertEqual(p.revealedKm, 24) // capped at next checkpoint
        XCTAssertEqual(p.unlockedCount, 0) // start checkpoint is not collected
        let clamped = Adventure.position(route: route, km: 9999)
        XCTAssertEqual(clamped.lon, -0.53, accuracy: 0.001)
    }

    func testAdventureTeamTotalsSumWithoutSplit() {
        XCTAssertEqual(Adventure.teamIcons,
                       ["moro", "san", "ashitaka", "yakul",
                        "catbus", "noface", "jiji", "penguin"])
        XCTAssertEqual(Adventure.validCharacter("wolf"), "moro")
        XCTAssertEqual(Adventure.validCharacter("shishigami"), "moro")
        let route = AdventureRoute.named("coast-to-coast")
        let mine = Adventure.progress(
            route: route,
            activities: [Activity(id: "a", start: Days.date("2027-01-05"),
                                  minutes: 60, km: 15, elevation: nil, hr: nil,
                                  sport: .run, title: "Run", source: "test")],
            done: [], state: PlanState(), since: Days.date("2027-01-01"),
            today: Days.date("2027-01-10"))
        let partner = AdventurePartnerTotals(km: 20, strength: 2,
                                            elevation: 1200,
                                            character: "penguin")
        let team = Adventure.teamProgress(route: route, mine: mine, partner: partner)
        XCTAssertEqual(team.kmDone, 35)
        XCTAssertEqual(team.strengthSessions, 2)
        var counter = AdventureRouteCounter(); counter.km = 10; counter.elevation = 1000
        XCTAssertEqual(Adventure.progress(route: route, counter: counter).viewpoints, 2)
        XCTAssertEqual(Adventure.progress(route: route, counter: counter).visibilityRadius, 76)
        XCTAssertEqual(Adventure.progress(route: route, counter: AdventureRouteCounter()).kmDone, 0)
        XCTAssertEqual(team.revealedKm, 62) // fog capped at next checkpoint
        XCTAssertEqual(team.viewpoints, 2)
        XCTAssertEqual(team.unlockedCount, 1)
        let capped = Adventure.teamProgress(
            route: route, mine: mine,
            partner: AdventurePartnerTotals(km: 9999, strength: 99,
                                            elevation: 99999))
        XCTAssertEqual(capped.kmDone, route.distanceKm)
        XCTAssertTrue(capped.finished)
        let clamped = AdventurePartnerTotals(km: -1, strength: -1,
                                             elevation: -1,
                                             character: "shishigami")
        XCTAssertEqual(clamped.km, 0)
        XCTAssertEqual(clamped.character, "penguin")
    }

    func testAdventureAuditFixes() throws {
        let route = AdventureRoute.named("coast-to-coast")
        let windowStart = Days.time(Days.date("2027-01-01"), hour: 12)
        func totals(_ acts: [Activity]) -> AdventureTotals {
            Adventure.totals(activities: acts, done: [], state: PlanState(),
                             windowStart: windowStart,
                             doneFromDay: Days.date("2027-01-01"),
                             until: Days.date("2027-01-10"),
                             today: Days.date("2027-01-10"))
        }
        let run = Activity(id: "a", start: Days.time(Days.date("2027-01-05"), hour: 18),
                           minutes: 60, km: 10, elevation: 600, hr: nil,
                           sport: .run, title: "Run", source: "watch")
        var dup = run; dup.id = "b"; dup.source = "phone"; dup.elevation = 590
        XCTAssertEqual(totals([run, dup]).km, 10) // duplicate IDs count once
        XCTAssertEqual(totals([run, dup]).elevation, 600)
        var edited = run; edited.km = 4
        XCTAssertEqual(totals([edited]).km, 4) // edits subtract on recompute
        XCTAssertEqual(totals([]).km, 0) // deletions subtract
        var historical = run; historical.id = "h"
        historical.start = Days.date("2026-12-20"); historical.km = 50
        var future = run; future.id = "f"
        future.start = Days.date("2027-02-01"); future.km = 50
        XCTAssertEqual(totals([historical, future, run]).km, 10)
        var footGym = run; footGym.id = "g"; footGym.title = "Gym run"; footGym.km = 5
        XCTAssertEqual(totals([footGym]).strength, 0)
        XCTAssertEqual(totals([footGym]).km, 5)
        var crossGym = run; crossGym.id = "c"; crossGym.sport = .cross
        crossGym.title = "Gym weights"; crossGym.km = nil
        XCTAssertEqual(totals([crossGym]).strength, 1)
        var edge = run; edge.id = "e"; edge.km = 300; edge.elevation = 10000
        XCTAssertEqual(totals([edge]).km, 300)
        XCTAssertEqual(totals([edge]).elevation, 10000)
        XCTAssertEqual(Adventure.progress(route: route,
                                          counter: AdventureRouteCounter()).unlockedCount, 0)
        var counter = AdventureRouteCounter(); counter.elevation = 1000
        let progress = Adventure.progress(route: route, counter: counter)
        // Elevation only widens the radius at the current position:
        // no corridor, no checkpoint spots elsewhere, no postcard.
        XCTAssertEqual(progress.visibilityRadius, 76)
        XCTAssertEqual(progress.revealedKm, 0)
        XCTAssertEqual(progress.unlockedCount, 0)
        XCTAssertEqual(Adventure.visibilityRadius(elevation: 0),
                       Adventure.baseVisibilityRadius)
        XCTAssertEqual(Adventure.visibilityRadius(elevation: 100000),
                       Adventure.maxVisibilityRadius)
        let legacy = try JSONDecoder().decode(
            AdventureRouteCounter.self,
            from: Data(#"{"km":42,"seenActivities":["a"],"started":true}"#.utf8))
        XCTAssertEqual(legacy.km, 42)
        let encoded = String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self)
        XCTAssertFalse(encoded.contains("seenActivities"))
        XCTAssertEqual(Adventure.clampedPartner(
            AdventurePartnerTotals(km: 2000), route: route).km, route.distanceKm)
    }
}
