import Foundation
import HealthKit
import EventKit

struct IntegrationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Apple Health

final class HealthBridge {
    let store = HKHealthStore()

    // Optional rather than force-unwrapped: if HealthKit ever stops vending
    // this type, period import fails with a readable error instead of a crash.
    private var menstrualFlowType: HKCategoryType? {
        HKObjectType.categoryType(forIdentifier: .menstrualFlow)
    }

    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw IntegrationError(message: "HealthKit is unavailable on this device.")
        }
        var read: Set<HKObjectType> = [HKObjectType.workoutType()]
        if let flow = menstrualFlowType { read.insert(flow) }
        let quantityIdentifiers: [HKQuantityTypeIdentifier] = [
            .heartRate, .distanceWalkingRunning, .distanceCycling,
            .distanceSwimming, .activeEnergyBurned,
        ]
        for identifier in quantityIdentifiers {
            if let type = HKObjectType.quantityType(forIdentifier: identifier) {
                read.insert(type)
            }
        }
        try await store.requestAuthorization(toShare: [], read: read)
    }

    private func samples(_ type: HKSampleType, since: Date) async throws -> [HKSample] {
        let predicate = HKQuery.predicateForSamples(
            withStart: since, end: Date(), options: .strictStartDate)
        let sort = NSSortDescriptor(
            key: HKSampleSortIdentifierStartDate, ascending: true)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: predicate,
                limit: HKObjectQueryNoLimit, sortDescriptors: [sort]
            ) { _, results, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: results ?? [])
                }
            }
            store.execute(query)
        }
    }

    func periodStarts() async throws -> [Date] {
        guard let flow = menstrualFlowType else {
            throw IntegrationError(message: "Menstrual flow data is unavailable on this device.")
        }
        let rows = try await samples(flow, since: Days.add(Date(), -180))
            .compactMap { $0 as? HKCategorySample }
            .filter { $0.value != HKCategoryValueMenstrualFlow.none.rawValue }

        // A new start is either flagged by HealthKit or separated from the
        // previous logged day by more than one day.
        var starts: [Date] = []
        var lastEnd: Date?
        for row in rows {
            let flaggedStart = row.metadata?[HKMetadataKeyMenstrualCycleStart] as? Bool == true
            let separated: Bool
            if let lastEnd {
                separated = Days.between(lastEnd, row.startDate) > 1
            } else {
                separated = true
            }
            if flaggedStart || separated {
                starts.append(Days.day(row.startDate))
            }
            lastEnd = max(lastEnd ?? row.endDate, row.endDate)
        }
        return Array(Set(starts)).sorted()
    }

    func workouts() async throws -> [Activity] {
        let rows = try await samples(
            HKObjectType.workoutType(), since: Days.add(Date(), -180))
            .compactMap { $0 as? HKWorkout }
        return rows.map(activity(from:))
    }

    private func activity(from workout: HKWorkout) -> Activity {
        let indoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool
        let (sport, label, distanceType) = classification(
            of: workout.workoutActivityType, indoor: indoor)

        let heartRate = quantity(.heartRate, in: workout)?
            .averageQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))

        var distanceMetres = workout.totalDistance?.doubleValue(for: .meter())
        if distanceMetres == nil, let distanceType {
            distanceMetres = quantity(distanceType, in: workout)?
                .sumQuantity()?.doubleValue(for: .meter())
        }

        var energyKcal = quantity(.activeEnergyBurned, in: workout)?
            .sumQuantity()?.doubleValue(for: .kilocalorie())
        if energyKcal == nil {
            energyKcal = workout.totalEnergyBurned?.doubleValue(for: .kilocalorie())
        }

        let elevation = (workout.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?
            .doubleValue(for: .meter())

        return Activity(
            id: "health-\(workout.uuid)",
            start: workout.startDate,
            minutes: max(1, Int(workout.duration / 60)),
            km: distanceMetres.map { $0 / 1000 },
            elevation: elevation,
            hr: heartRate,
            sport: sport,
            title: label,
            source: workout.sourceRevision.source.name,
            kcal: energyKcal,
            indoor: indoor)
    }

    private func quantity(
        _ identifier: HKQuantityTypeIdentifier, in workout: HKWorkout
    ) -> HKStatistics? {
        guard let type = HKObjectType.quantityType(forIdentifier: identifier) else {
            return nil
        }
        return workout.statistics(for: type)
    }

    private func classification(
        of type: HKWorkoutActivityType, indoor: Bool?
    ) -> (Sport, String, HKQuantityTypeIdentifier?) {
        switch type {
        case .running:
            return (.run, indoor == true ? "Indoor run" : "Run", .distanceWalkingRunning)
        case .hiking:
            return (.hike, "Hike", .distanceWalkingRunning)
        case .walking:
            return (.hike, "Walk", .distanceWalkingRunning)
        case .stairClimbing, .stairs:
            return (.hike, "Stair climbing", nil)
        case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining:
            return (.strength, "Strength training", nil)
        case .cycling:
            return (.cross, indoor == true ? "Indoor cycling" : "Cycling", .distanceCycling)
        case .swimming:
            return (.cross, "Swimming", .distanceSwimming)
        case .elliptical:
            return (.cross, "Elliptical", nil)
        case .boxing:
            return (.cross, "Boxing", nil)
        default:
            return (.cross, "Other workout", nil)
        }
    }
}

// MARK: - Calendar (EventKit)

@MainActor final class CalendarBridge {
    let store = EKEventStore()

    func authorize() async throws {
        guard EKEventStore.authorizationStatus(for: .event) != .fullAccess else { return }
        guard try await store.requestFullAccessToEvents() else {
            throw IntegrationError(
                message: "Full calendar access is needed for two-way editing.")
        }
    }

    var calendars: [EKCalendar] {
        store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .sorted { $0.title < $1.title }
    }

    func selected(_ id: String) throws -> EKCalendar {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              let calendar = store.calendar(withIdentifier: id),
              calendar.allowsContentModifications
        else {
            throw IntegrationError(
                message: "Select a writable training calendar and allow full calendar access.")
        }
        return calendar
    }

    /// TrailPath session ID carried by an event, from its URL or notes marker.
    func id(_ event: EKEvent) -> String? {
        if let url = event.url, url.scheme == "trailpath", url.host == "session" {
            return url.lastPathComponent
        }
        let marker = "TrailPath-ID: "
        return event.notes?
            .split(separator: "\n")
            .first { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) }
    }

    func snapshot(_ event: EKEvent) -> PublishedEvent {
        PublishedEvent(
            date: event.startDate,
            title: event.title ?? "Workout",
            minutes: event.isAllDay
                ? 0
                : max(1, Int(event.endDate.timeIntervalSince(event.startDate) / 60)),
            allDay: event.isAllDay,
            days: event.isAllDay
                ? Days.allDaySpan(start: event.startDate, end: event.endDate)
                : nil)
    }

    // Span is only checked when publishing: an over-long all-day event (the
    // pre-fix two-day Rest events) must be rewritten, but must not be
    // mistaken for an inbound user edit.
    func same(
        _ a: PublishedEvent, _ b: PublishedEvent, checkSpan: Bool = false
    ) -> Bool {
        guard a.title == b.title, a.minutes == b.minutes, a.allDay == b.allDay else {
            return false
        }
        let sameStart = a.allDay
            ? Days.key(a.date) == Days.key(b.date)
            : abs(a.date.timeIntervalSince(b.date)) < 60
        guard sameStart else { return false }
        if checkSpan, a.allDay {
            return (a.days ?? 1) == (b.days ?? 1)
        }
        return true
    }

    func sync(_ input: PlanState, today: Date, allowWrites: Bool) throws -> PlanState {
        var state = input
        let calendar = try selected(state.calendarID)
        let begin = Days.add(today, -365)
        let end = Days.add(today, 365)

        let existing = store.events(matching: store.predicateForEvents(
            withStart: begin, end: end, calendars: [calendar]))
        var indexed: [String: EKEvent] = [:]
        for event in existing {
            if let key = id(event), indexed[key] == nil {
                indexed[key] = event
            }
        }

        importInboundEdits(
            into: &state, indexed: indexed, today: today, begin: begin, end: end)

        guard allowWrites else { return state }

        let rows = Planner.schedule(state, from: today, days: 42, today: today)
        for row in rows {
            try publish(row, into: calendar, indexed: indexed, state: &state)
        }
        try removeSkippedEvents(
            rows: rows, indexed: indexed, today: today, state: &state)

        try store.commit()
        return state
    }

    /// Inbound edits win. Deletions are explicit skips only for previously
    /// published future workouts.
    private func importInboundEdits(
        into state: inout PlanState, indexed: [String: EKEvent],
        today: Date, begin: Date, end: Date
    ) {
        for (key, old) in state.published
        where old.date >= Days.day(today) && old.date < end && old.date >= begin {
            let planned = Planner.session(Days.date(key), state, today: today)
            if let event = indexed[key] {
                let now = snapshot(event)
                guard !same(old, now), !planned.fixed else { continue }
                let minutes = now.allDay
                    ? (state.edits[key]?.minutes ?? planned.minutes)
                    : now.minutes
                state.edits[key] = Edit(
                    date: now.date, title: now.title,
                    minutes: minutes, allDay: now.allDay)
                state.published[key] = now
            } else if !planned.fixed {
                state.edits[key] = Edit(
                    date: old.date, title: old.title, minutes: old.minutes,
                    allDay: old.allDay, skipped: true)
                state.published.removeValue(forKey: key)
            }
        }
    }

    private func publish(
        _ row: Session, into calendar: EKCalendar,
        indexed: [String: EKEvent], state: inout PlanState
    ) throws {
        // Calendar titles never reveal the cause of a rest day.
        let allDay = row.allDay || row.minutes == 0
        let start: Date
        if allDay {
            start = Days.day(row.date)
        } else if state.edits[row.id] != nil {
            start = row.date
        } else {
            start = Days.time(row.date)
        }
        let title = row.sport == .rest ? "Rest" : row.title
        let desired = PublishedEvent(
            date: start, title: title,
            minutes: allDay ? 0 : row.minutes,
            allDay: allDay, days: allDay ? 1 : nil)

        if let event = indexed[row.id],
           same(snapshot(event), desired, checkSpan: true) {
            state.published[row.id] = desired
            return
        }

        let event = indexed[row.id] ?? EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.isAllDay = allDay
        event.startDate = start
        event.endDate = allDay
            ? Days.allDayEnd(start)
            : start.addingTimeInterval(Double(row.minutes) * 60)
        var components = URLComponents()
        components.scheme = "trailpath"
        components.host = "session"
        components.path = "/\(row.id)"
        event.url = components.url
        event.notes = "TrailPath-ID: \(row.id)\nOpen TrailPath for workout details."
        try store.save(event, span: .thisEvent, commit: false)
        state.published[row.id] = desired
    }

    /// Never delete arbitrary or externally edited events; only remove
    /// untouched owned events that disappeared from the active window
    /// because of a local skip or collision.
    private func removeSkippedEvents(
        rows: [Session], indexed: [String: EKEvent],
        today: Date, state: inout PlanState
    ) throws {
        let activeIDs = Set(rows.map(\.id))
        let windowEnd = Days.add(today, 42)
        for (key, event) in indexed
        where !activeIDs.contains(key)
            && event.startDate >= Days.day(today)
            && event.startDate < windowEnd {
            guard let old = state.published[key],
                  same(snapshot(event), old),
                  state.edits[key]?.skipped == true
            else { continue }
            try store.remove(event, span: .thisEvent, commit: false)
            state.published.removeValue(forKey: key)
        }
    }
}
