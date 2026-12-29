import Foundation
import HealthKit
import EventKit

struct IntegrationError: LocalizedError { let message: String; var errorDescription: String? { message } }

final class HealthBridge {
    let store = HKHealthStore()
    private let flow = HKObjectType.categoryType(forIdentifier: .menstrualFlow)!
    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw IntegrationError(message:"HealthKit is unavailable on this device.") }
        var read: Set<HKObjectType> = [HKObjectType.workoutType(), flow]
        for identifier: HKQuantityTypeIdentifier in [.heartRate, .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .activeEnergyBurned] {
            if let type = HKObjectType.quantityType(forIdentifier: identifier) { read.insert(type) }
        }
        try await store.requestAuthorization(toShare: [], read: read)
    }
    private func samples(_ type: HKSampleType, since: Date) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType:type,predicate:HKQuery.predicateForSamples(withStart:since,end:Date(),options:.strictStartDate),limit:HKObjectQueryNoLimit,sortDescriptors:[NSSortDescriptor(key:HKSampleSortIdentifierStartDate,ascending:true)]) { _, results, error in
                if let error { continuation.resume(throwing:error) } else { continuation.resume(returning:results ?? []) }
            }; store.execute(query)
        }
    }
    func periodStarts() async throws -> [Date] {
        let rows = try await samples(flow,since:Days.add(Date(),-180)).compactMap { $0 as? HKCategorySample }.filter { $0.value != HKCategoryValueMenstrualFlow.none.rawValue }
        var starts: [Date] = []; var end: Date?
        for row in rows {
            if (row.metadata?[HKMetadataKeyMenstrualCycleStart] as? Bool == true) || end == nil || Days.between(end!,row.startDate)>1 { starts.append(Days.day(row.startDate)) }
            end = max(end ?? row.endDate,row.endDate)
        }
        return Array(Set(starts)).sorted()
    }
    func workouts() async throws -> [Activity] {
        let rows = try await samples(HKObjectType.workoutType(),since:Days.add(Date(),-180)).compactMap { $0 as? HKWorkout }
        return rows.map { w in
            let sport: Sport
            let label: String
            let distanceType: HKQuantityTypeIdentifier?
            let indoor = w.metadata?[HKMetadataKeyIndoorWorkout] as? Bool
            switch w.workoutActivityType {
            case .running: sport = .run; label = indoor == true ? "Indoor run" : "Run"; distanceType = .distanceWalkingRunning
            case .hiking: sport = .hike; label = "Hike"; distanceType = .distanceWalkingRunning
            case .walking: sport = .hike; label = "Walk"; distanceType = .distanceWalkingRunning
            case .stairClimbing, .stairs: sport = .hike; label = "Stair climbing"; distanceType = nil
            case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining: sport = .strength; label = "Strength training"; distanceType = nil
            case .cycling: sport = .cross; label = indoor == true ? "Indoor cycling" : "Cycling"; distanceType = .distanceCycling
            case .swimming: sport = .cross; label = "Swimming"; distanceType = .distanceSwimming
            case .elliptical: sport = .cross; label = "Elliptical"; distanceType = nil
            case .boxing: sport = .cross; label = "Boxing"; distanceType = nil
            default: sport = .cross; label = "Other workout"; distanceType = nil
            }
            let hr = HKObjectType.quantityType(forIdentifier: .heartRate).flatMap { w.statistics(for: $0)?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) }
            let distance = w.totalDistance?.doubleValue(for: .meter()) ?? distanceType.flatMap { HKObjectType.quantityType(forIdentifier: $0) }.flatMap { w.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .meter()) }
            let energy = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned).flatMap { w.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .kilocalorie()) } ?? w.totalEnergyBurned?.doubleValue(for: .kilocalorie())
            return Activity(id: "health-\(w.uuid)", start: w.startDate, minutes: max(1,Int(w.duration/60)), km: distance.map { $0 / 1000 }, elevation: (w.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?.doubleValue(for: .meter()), hr: hr, sport: sport, title: label, source: w.sourceRevision.source.name, kcal: energy, indoor: indoor)
        }
    }
}
@MainActor final class CalendarBridge {
    let store=EKEventStore()
    func authorize() async throws { if EKEventStore.authorizationStatus(for:.event) != .fullAccess { guard try await store.requestFullAccessToEvents() else { throw IntegrationError(message:"Full calendar access is needed for two-way editing.") } } }
    var calendars:[EKCalendar] { store.calendars(for:.event).filter(\.allowsContentModifications).sorted{$0.title<$1.title} }
    func selected(_ id:String) throws -> EKCalendar { guard EKEventStore.authorizationStatus(for:.event) == .fullAccess, let cal=store.calendar(withIdentifier:id),cal.allowsContentModifications else { throw IntegrationError(message:"Select a writable training calendar and allow full calendar access.") }; return cal }
    func id(_ e:EKEvent) -> String? { if let u=e.url,u.scheme=="trailpath",u.host=="session" { return u.lastPathComponent }; return e.notes?.split(separator:"\n").first(where:{$0.hasPrefix("TrailPath-ID: ")}).map { String($0.dropFirst("TrailPath-ID: ".count)) } }
    func snapshot(_ e:EKEvent)->PublishedEvent { PublishedEvent(date:e.startDate,title:e.title ?? "Workout",minutes:e.isAllDay ? 0 : max(1,Int(e.endDate.timeIntervalSince(e.startDate)/60)),allDay:e.isAllDay,days:e.isAllDay ? Days.allDaySpan(start:e.startDate,end:e.endDate) : nil) }
    // Span is only checked when publishing: an over-long all-day event (the pre-fix two-day
    // Rest events) must be rewritten, but must not be mistaken for an inbound user edit.
    func same(_ a:PublishedEvent,_ b:PublishedEvent,checkSpan:Bool=false)->Bool { a.title==b.title && a.minutes==b.minutes && a.allDay==b.allDay && (a.allDay ? Days.key(a.date)==Days.key(b.date) : abs(a.date.timeIntervalSince(b.date))<60) && (!checkSpan || !a.allDay || (a.days ?? 1)==(b.days ?? 1)) }
    func sync(_ input:PlanState,today:Date,allowWrites:Bool) throws -> PlanState {
        var s=input; let cal=try selected(s.calendarID); let begin=Days.add(today,-365),end=Days.add(today,365); let existing=store.events(matching:store.predicateForEvents(withStart:begin,end:end,calendars:[cal])); var indexed:[String:EKEvent]=[:]
        for e in existing { if let key=id(e),indexed[key]==nil { indexed[key]=e } }
        // Inbound edits win. Deletions are explicit skips only for previously published future workouts.
        for (key,old) in s.published where old.date>=Days.day(today) && old.date<end && old.date>=begin {
            if let event=indexed[key] { let now=snapshot(event); if !same(old,now) { if Planner.session(Days.date(key),s,today:today).fixed { continue }; s.edits[key]=Edit(date:now.date,title:now.title,minutes:now.allDay ? (s.edits[key]?.minutes ?? Planner.session(Days.date(key),s,today:today).minutes) : now.minutes,allDay:now.allDay); s.published[key]=now } }
            else if !Planner.session(Days.date(key),s,today:today).fixed { s.edits[key]=Edit(date:old.date,title:old.title,minutes:old.minutes,allDay:old.allDay,skipped:true); s.published.removeValue(forKey:key) }
        }
        guard allowWrites else { return s }
        let rows=Planner.schedule(s,from:today,days:42,today:today)
        for row in rows {
            // Publish fixed events and sessions; calendar titles never reveal the cause of a rest day.
            let allDay=row.allDay || row.minutes==0
            let start=allDay ? Days.day(row.date) : (s.edits[row.id] != nil ? row.date : Days.time(row.date))
            let title=row.sport == .rest ? "Rest" : row.title
            let desired=PublishedEvent(date:start,title:title,minutes:allDay ? 0 : row.minutes,allDay:allDay,days:allDay ? 1 : nil)
            let event=indexed[row.id] ?? EKEvent(eventStore:store)
            if indexed[row.id] != nil && same(snapshot(event),desired,checkSpan:true) { s.published[row.id]=desired; continue }
            event.calendar=cal; event.title=title; event.isAllDay=allDay; event.startDate=start; event.endDate=allDay ? Days.allDayEnd(start) : start.addingTimeInterval(Double(row.minutes)*60); event.url=URL(string:"trailpath://session/\(row.id)"); event.notes="TrailPath-ID: \(row.id)\nOpen TrailPath for workout details."; try store.save(event,span:.thisEvent,commit:false); s.published[row.id]=desired
        }
        // Never delete arbitrary or externally edited events; only remove untouched owned events
        // that disappeared from the active window because of local skip or collision.
        let ids=Set(rows.map(\.id)); for (key,e) in indexed where !ids.contains(key) && e.startDate>=Days.day(today) && e.startDate<Days.add(today,42) { if let old=s.published[key],same(snapshot(e),old),s.edits[key]?.skipped==true { try store.remove(e,span:.thisEvent,commit:false); s.published.removeValue(forKey:key) } }
        try store.commit(); return s
    }
}
