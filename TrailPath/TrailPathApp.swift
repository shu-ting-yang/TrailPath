import SwiftUI
import MapKit
import EventKit
import Security

@MainActor final class Model: ObservableObject {
    @Published var state=PlanState() { didSet { persist(); if !applyingRemote && CloudPlan(oldValue) != CloudPlan(state) { syncDirty=true; queueCloudPush() }; if !applyingCalendar && autoPublish && !state.calendarID.isEmpty && (oldValue.races != state.races || oldValue.pauses != state.pauses || oldValue.periodStarts != state.periodStarts || oldValue.manualPeriods != state.manualPeriods || oldValue.restDays != state.restDays || oldValue.baseline != state.baseline || oldValue.activityHistoryConfirmed != state.activityHistoryConfirmed || oldValue.edits != state.edits || oldValue.painHold != state.painHold || oldValue.sessionHour != state.sessionHour || oldValue.sessionMinute != state.sessionMinute) { queueCalendar() } } }
    @Published var autoPublish=UserDefaults.standard.bool(forKey:"autoPublish") { didSet { UserDefaults.standard.set(autoPublish,forKey:"autoPublish"); if autoPublish { queueCalendar() } } }
    private var applyingCalendar=false
    private var pending:Task<Void,Never>?
    func queueCalendar() { pending?.cancel(); pending=Task { try? await Task.sleep(nanoseconds:700_000_000); guard !Task.isCancelled, !busy, autoPublish, !state.calendarID.isEmpty else {return}; syncCalendar() } }
    @Published var status="No live data imported yet. Connect in Settings."
    // Launch/loading screen state. Progress is tied to the real startup
    // steps in refresh(initial:): local plan, cloud sync, Health, calendar.
    @Published var isLaunching=true
    @Published var launchStep="Loading your plan…"
    @Published var launchProgress=0.0
    private var launchDeadline:Task<Void,Never>?
    @Published var busy=false
    @Published var healthEnabled=UserDefaults.standard.bool(forKey:"healthEnabled")
    @Published var calendarChoices:[EKCalendar]=[]
    let health=HealthBridge(); let calendar=CalendarBridge()
    private var url:URL { let d=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("TrailPath",isDirectory:true); try? FileManager.default.createDirectory(at:d,withIntermediateDirectories:true); return d.appendingPathComponent("plan.json") }
    init() { if let data = try? Data(contentsOf: url), let loaded = try? JSONDecoder().decode(PlanState.self, from: data) { state = loaded; if state.activities.contains(where: { !$0.id.hasPrefix("health-") }) { state.activities.removeAll { !$0.id.hasPrefix("health-") }; state.activityHistoryConfirmed = false; persist() } }; if EKEventStore.authorizationStatus(for: .event) == .fullAccess { calendarChoices = calendar.calendars } }
    func persist() { do { let data=try JSONEncoder().encode(state); var f=url; try data.write(to:f,options:[.atomic,.completeFileProtection]); var values=URLResourceValues(); values.isExcludedFromBackup=true; try f.setResourceValues(values) } catch { status="Local save failed: \(error.localizedDescription)" } }
    var today:Date { Days.day(Date()) }
    func rows(_ from:Date,_ count:Int)->[Session] { Planner.schedule(state,from:from,days:count,today:today) }
    func update(_ row:Session,date:Date,title:String,minutes:Int,allDay:Bool,skip:Bool=false) { state.edits[row.id]=Edit(date:date,title:title,minutes:minutes,allDay:allDay,skipped:skip) }
    func connectHealth() async { guard !busy else { return }; do { try await health.authorize(); healthEnabled=true; UserDefaults.standard.set(true,forKey:"healthEnabled"); await refresh() } catch { status=error.localizedDescription } }
    func connectCalendar() async { do { try await calendar.authorize(); calendarChoices=calendar.calendars; status="Choose a dedicated writable training calendar below." } catch { status=error.localizedDescription } }
    func setCalendar(_ id:String) { if state.calendarID != id { autoPublish=false; state.calendarID=id; state.published=[:]; status="Calendar selected. Tap Sync calendar to publish." } }
    func syncCalendar(write:Bool=true) { guard !busy else { return }; do { applyingCalendar=true; defer { applyingCalendar=false }; state=try calendar.sync(state,today:today,allowWrites:write); status=write ? "Calendar refreshed and next 42 days reconciled." : "Calendar changes imported." } catch { status=error.localizedDescription } }
    func refresh(initial:Bool=false) async {
        guard !busy else {
            // Another refresh (e.g. scene became active) beat the initial
            // one; keep the loading screen until it finishes.
            if initial { while busy { try? await Task.sleep(nanoseconds:100_000_000) }; launchProgress=1; finishLaunch() }
            return
        }; busy=true; defer { busy=false }; var messages:[String]=[]
        // Count only the startup steps that will actually run, so the
        // loading bar is determinate and honest.
        let launchTotal=initial ? 1+(syncToken != nil ? 1:0)+(healthEnabled ? 1:0)+(!state.calendarID.isEmpty ? 1:0) : 0
        var launchDone=0
        func launchAdvance(_ step:String) {
            guard initial else { return }
            launchDone+=1; launchStep=step
            launchProgress=min(1,Double(launchDone)/Double(max(1,launchTotal)))
        }
        if initial {
            launchProgress=0; launchStep="Loading your plan…"
            // Never trap the user on the loading screen: if startup takes
            // unusually long (e.g. slow network), open the local plan and
            // let refresh finish in the background.
            launchDeadline?.cancel()
            launchDeadline=Task { [weak self] in
                try? await Task.sleep(nanoseconds:8_000_000_000)
                guard !Task.isCancelled, let self, self.isLaunching else { return }
                self.launchStep="Taking longer than usual — opening your local plan…"
                try? await Task.sleep(nanoseconds:600_000_000)
                self.finishLaunch()
            }
            launchAdvance("Your plan is ready on this phone.")
        }
        if syncToken != nil { if initial { launchStep="Syncing your cloud plan…" }; await syncCloud(); messages.append(syncStatus); launchAdvance("Cloud plan checked.") }
        if healthEnabled {
            if initial { launchStep="Checking Apple Health…" }
            do {
                let r=Planner.merge(try await health.workouts())
                if r.isEmpty {
                    // HealthKit returns an empty result both when no matching samples exist
                    // and when read access is denied, so don't erase a useful local import.
                    if state.activities.isEmpty {
                        state.activityHistoryConfirmed=false
                        messages.append("Apple Health returned no workouts. Confirm that workouts exist in Health and that TrailPath has Workouts read access in Health > profile > Apps and Services. HealthKit does not tell apps whether read access was denied.")
                    } else {
                        messages.append("Apple Health returned no workouts; keeping the previous \(state.activities.count) imported workouts. Check Health app data and TrailPath's Workouts read access.")
                    }
                } else {
                    state.activities=r
                    messages.append("Apple Health: \(r.count) workouts. Verify against Suunto before using imported history.")
                }
            } catch {
                state.activityHistoryConfirmed=false
                messages.append("Workout import failed; previous records retained, manual baseline used. \(error.localizedDescription)")
            }
            do { state.periodStarts=try await health.periodStarts() }
            catch { messages.append("Period import failed; previous records retained. \(error.localizedDescription)") }
            launchAdvance("Apple Health checked.")
        }
        if !state.calendarID.isEmpty { if initial { launchStep="Reconciling your calendar…" }; do { applyingCalendar=true; defer { applyingCalendar=false }; state=try calendar.sync(state,today:today,allowWrites:autoPublish); messages.append(autoPublish ? "Calendar reconciled." : "Calendar changes imported.") } catch { messages.append(error.localizedDescription) }; launchAdvance("Calendar checked.") }
        status=messages.isEmpty ? "No integrations connected yet." : messages.joined(separator:" ")
        if initial { launchStep="Ready."; launchProgress=1; finishLaunch() }
    }
    private func finishLaunch() {
        guard isLaunching else { return }
        launchDeadline?.cancel(); launchDeadline=nil
        isLaunching=false
    }
    func removeHealth() { healthEnabled=false; UserDefaults.standard.set(false,forKey:"healthEnabled"); state.periodStarts=[]; state.activities=[]; state.activityHistoryConfirmed=false; status="Health cache cleared. Revoke access in Apple Health if desired." }

    // MARK: Cloud plan sync (private Worker in the owner's Cloudflare account)
    // The token is set by the owner as the Worker's SYNC_TOKEN secret and entered
    // once here; it is stored in the Keychain, never in plan state or UserDefaults.
    static let syncEndpoint: URL = {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "trailpath-sync.pages.dev"
        components.path = "/state"
        // URLComponents only fails for malformed components; these are
        // literals, and the fallback keeps the type non-optional.
        return components.url ?? URL(fileURLWithPath: "/state")
    }()
    @Published var syncStatus = "Cloud sync not set up."
    @Published var syncConflict = false
    var syncVersion: Int { get { UserDefaults.standard.integer(forKey:"syncVersion") } set { UserDefaults.standard.set(newValue,forKey:"syncVersion") } }
    var syncDirty: Bool { get { UserDefaults.standard.bool(forKey:"syncDirty") } set { UserDefaults.standard.set(newValue,forKey:"syncDirty") } }
    private var applyingRemote=false
    private var pendingPush:Task<Void,Never>?
    var syncToken: String? { Keychain.read("syncToken") }
    func setSyncToken(_ token:String) { Keychain.write("syncToken",token.trimmingCharacters(in:.whitespacesAndNewlines)); syncStatus = token.isEmpty ? "Cloud sync not set up." : "Sync token saved. Tap Sync now." }
    func queueCloudPush() { guard syncToken != nil else { return }; pendingPush?.cancel(); pendingPush=Task { try? await Task.sleep(nanoseconds:1_500_000_000); guard !Task.isCancelled else { return }; await syncCloud() } }
    private func syncRequest(method:String, body:Data? = nil) -> URLRequest? {
        guard let token=syncToken, !token.isEmpty else { return nil }
        var r=URLRequest(url:Self.syncEndpoint); r.httpMethod=method; r.httpBody=body
        r.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization"); r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        r.timeoutInterval=20; return r
    }
    // Fetch, then upload-first / download / push / report conflict. Local copy always
    // remains usable offline; nothing is overwritten on conflict.
    func syncCloud(force:SyncDecision? = nil) async {
        guard let get=syncRequest(method:"GET") else { syncStatus="Cloud sync not set up. Add your sync token in Settings."; return }
        do {
            let (data,response)=try await URLSession.shared.data(for:get)
            guard let http=response as? HTTPURLResponse else { syncStatus="Cloud sync failed: no response."; return }
            if http.statusCode==401 { syncStatus="Cloud sync rejected the token. Check it matches the server's SYNC_TOKEN secret."; return }
            if http.statusCode==503 { syncStatus="Cloud sync token is not configured on the server yet."; return }
            guard http.statusCode==200 else { syncStatus="Cloud sync failed (HTTP \(http.statusCode)). Local plan unchanged."; return }
            let remote=try JSONDecoder().decode(SyncDocument.self,from:data)
            switch force ?? syncDecision(localVersion:syncVersion,dirty:syncDirty,remote:remote) {
            case .inSync: syncStatus="Cloud plan in sync (version \(remote.version))."; syncConflict=false
            case .download:
                guard let cloud=remote.state else { return }
                applyingRemote=true; state=cloud.applied(to:state); applyingRemote=false
                syncVersion=remote.version; syncDirty=false; syncConflict=false
                syncStatus="Downloaded cloud plan (version \(remote.version))."
                if autoPublish && !state.calendarID.isEmpty { queueCalendar() }
            case .uploadFirst, .push:
                try await pushCloud(baseVersion:remote.version)
            case .conflict:
                syncConflict=true
                syncStatus="Cloud plan changed elsewhere (version \(remote.version)) and this phone has unsynced edits. Nothing overwritten — choose below in Settings."
            }
        } catch { syncStatus="Cloud sync failed: \(error.localizedDescription) Local plan unchanged." }
    }
    private func pushCloud(baseVersion:Int) async throws {
        let body=try JSONEncoder().encode(SyncUpload(baseVersion:baseVersion,state:CloudPlan(state)))
        guard let put=syncRequest(method:"PUT",body:body) else { return }
        let (data,response)=try await URLSession.shared.data(for:put)
        guard let http=response as? HTTPURLResponse else { syncStatus="Cloud upload failed: no response."; return }
        if http.statusCode==409 { syncConflict=true; syncStatus="Cloud plan changed during upload. Nothing overwritten — sync again and resolve in Settings."; return }
        guard http.statusCode==200 else { syncStatus="Cloud upload failed (HTTP \(http.statusCode))."; return }
        struct Ack:Decodable{var version:Int}
        let ack=try JSONDecoder().decode(Ack.self,from:data)
        syncVersion=ack.version; syncDirty=false; syncConflict=false
        syncStatus="Cloud plan uploaded (version \(ack.version))."
    }
    func resolveConflict(useCloud:Bool) async { syncConflict=false; await syncCloud(force:useCloud ? .download : .push) }
}
enum Keychain {
    static func read(_ key:String) -> String? {
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:key,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var item:CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess, let data=item as? Data else { return nil }
        return String(data:data,encoding:.utf8)
    }
    static func write(_ key:String,_ value:String) {
        let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:key]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add=q; add[kSecValueData as String]=Data(value.utf8); add[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary,nil)
    }
}

@main struct TrailPathApp: App {
    @StateObject private var model=Model()
    @Environment(\.scenePhase) var phase
    var body: some Scene { WindowGroup { Root().environmentObject(model).task { await model.refresh(initial:true) }.onChange(of:phase) { _,p in if p == .active { Task { await model.refresh() } } }.onReceive(NotificationCenter.default.publisher(for:.EKEventStoreChanged)) { _ in if !model.state.calendarID.isEmpty && !model.busy { model.syncCalendar(write:false) } } } }
}
struct Root:View {
    @EnvironmentObject var m:Model
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body:some View {
        ZStack {
            TabView { TodayView().tabItem { Label("Today",systemImage:"sun.max") }; ScheduleView().tabItem { Label("Plan",systemImage:"calendar") }; GoalsView().tabItem { Label("Goals",systemImage:"mountain.2") }; LogView().tabItem { Label("Progress",systemImage:"chart.bar.xaxis") }; AdventureView().tabItem { Label("Adventure",systemImage:"map") }; SettingsView().tabItem { Label("Settings",systemImage:"gearshape") } }
                .tint(Color(red:0.10,green:0.42,blue:0.36))
            if m.isLaunching {
                LoadingView(step:m.launchStep,progress:m.launchProgress)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration:0.35),value:m.isLaunching)
    }
}
// Shown after the static launch screen while the first refresh runs.
// Progress reflects the real startup steps (local plan, cloud sync,
// Apple Health, calendar) that are enabled for this user.
struct LoadingView:View {
    let step:String
    let progress:Double
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body:some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            VStack(spacing:20) {
                Spacer()
                Image("LaunchMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width:150,height:150)
                    .accessibilityHidden(true)
                VStack(spacing:6) {
                    Text("TrailPath")
                        .font(.largeTitle.bold())
                    Text("Your path to the mountains")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(spacing:10) {
                    ProgressView(value:min(max(progress,0),1))
                        .progressViewStyle(.linear)
                        .tint(Color(red:0.10,green:0.42,blue:0.36))
                        .animation(reduceMotion ? nil : .easeInOut(duration:0.3),value:progress)
                    HStack {
                        Text(step)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((min(max(progress,0),1)*100).rounded()))%")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth:300)
                .padding(.bottom,48)
            }
            .padding(.horizontal,32)
        }
        .accessibilityElement(children:.combine)
        .accessibilityLabel("TrailPath is loading. \(step) \(Int((min(max(progress,0),1)*100).rounded())) percent complete.")
    }
}
struct TodayView:View {
    @EnvironmentObject var m:Model
    @State private var edit:Session?
    var body:some View { NavigationStack { ScrollView { VStack(alignment:.leading,spacing:18) {
        Text(m.today.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.subheadline).foregroundStyle(.secondary)
        if let r=m.state.races.filter({Days.day($0.end)>=m.today}).sorted(by:{$0.start<$1.start}).first { VStack(alignment:.leading,spacing:5) { Text("NEXT MILESTONE").font(.caption.weight(.semibold)).tracking(1); Text(r.name).font(.title2.bold()); Text("\(max(0,Days.between(m.today,r.start))) days to go").font(.subheadline) }.frame(maxWidth:.infinity,alignment:.leading).padding(20).background(.teal.opacity(0.12),in:RoundedRectangle(cornerRadius:20)) }
        let rows=m.rows(m.today,1)
        if rows.isEmpty { Text("No scheduled workout today. Rest or gentle movement is fine.").font(.headline) }
        if rows.filter({$0.minutes>0 && $0.sport != .rest}).count>1 { Label("Schedule conflict — choose only one session, do not stack.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
        ForEach(rows) { row in VStack(alignment:.leading,spacing:10) { Text(row.phase.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary); Text(row.title).font(.largeTitle.bold()); Text(row.minutes>0 ? "\(row.minutes) min  ·  \(row.sport.title)" : row.fixed ? "Event day" : "No required workout").font(.title3); if row.verticalGain != nil || row.fuelGramsPerHour != nil { Text([row.verticalGain.map{"↑ \($0) m"}, row.verticalLoss.map{"↓ \($0) m"}, row.fuelGramsPerHour.map{"\($0) g carb/hour"}].compactMap{$0}.joined(separator:"  ·  ")).font(.subheadline).foregroundStyle(.secondary) }; Text(row.detail).font(.body); let actual=Planner.matches(row,m.state.activities); if !actual.isEmpty { Label("Logged \(actual.reduce(0){$0+$1.minutes}) min matching activity",systemImage:"checkmark.circle").foregroundStyle(.teal) }; if m.state.done.contains(row.id) { Label("Manually marked complete",systemImage:"checkmark.circle.fill").foregroundStyle(.teal) }; if !row.fixed && row.sport != .rest { Button(m.state.done.contains(row.id) ? "Undo completion" : "Mark complete manually") { if m.state.done.contains(row.id) { m.state.done.remove(row.id) } else { m.state.done.insert(row.id) } }.buttonStyle(.bordered); Button("Move or shorten") { edit=row }.buttonStyle(.bordered) } }.frame(maxWidth:.infinity,alignment:.leading).padding(20).background(.thinMaterial,in:RoundedRectangle(cornerRadius:20)) }
        Button { m.state.painHold.toggle() } label: { Label(m.state.painHold ? "End recovery hold" : "I need recovery / pain hold",systemImage:"heart.text.square") }.buttonStyle(.bordered)
        Text("Coming up").font(.title2.bold()); ForEach(m.rows(Days.add(m.today,1),6)) { row in SessionLine(row:row) }
        Text(m.status).font(.footnote).foregroundStyle(.secondary)
    }.padding() }.navigationTitle("TrailPath").toolbar { Button { Task { await m.refresh() } } label:{ Image(systemName:"arrow.clockwise") }.disabled(m.busy) }.sheet(item:$edit) { EditView(row:$0) } } }
}
struct SessionLine:View { let row:Session; var body:some View { HStack { VStack(alignment:.leading,spacing:4) { Text(row.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(.caption).foregroundStyle(.secondary); Text(row.title).font(.headline); Text(row.verticalGain.map{"\(row.phase) · ↑\($0) m"} ?? row.phase).font(.caption).foregroundStyle(.secondary) }; Spacer(); if row.minutes>0 { Text("\(row.minutes)m").monospacedDigit() } else { Text(row.fixed ? "Event" : "Rest").foregroundStyle(.secondary) } } } }
struct ScheduleView:View {
    @EnvironmentObject var m:Model
    @State private var offset=0; @State private var edit:Session?; @State private var pause=false
    var body:some View { NavigationStack { List {
        Section { HStack { Button {offset-=1} label:{Image(systemName:"chevron.left")}.buttonStyle(.borderless); Spacer(); Text(Days.add(Days.monday(m.today),offset*7).formatted(.dateTime.day().month().year())).font(.headline); Spacer(); Button {offset+=1} label:{Image(systemName:"chevron.right")}.buttonStyle(.borderless) }; let rows=m.rows(Days.add(Days.monday(m.today),offset*7),7); Text("\(rows.filter{$0.sport.foot}.reduce(0){$0+$1.minutes}) min on feet · ↑\(rows.compactMap(\.verticalGain).reduce(0,+)) m · ↓\(rows.compactMap(\.verticalLoss).reduce(0,+)) m planned").font(.subheadline).foregroundStyle(.secondary); ForEach(rows) { r in Button {edit=r} label:{SessionLine(row:r)}.buttonStyle(.plain).disabled(r.fixed || (r.sport == .rest && ["Recovery","Pause","Post-event recovery"].contains(r.phase))) }; if rows.isEmpty { Text("No sessions") } }
        Section { DisclosureGroup("Schedule tools") { Button("Pause for travel / rest") {pause=true}; Button("Return to this week") {offset=0}; Button("Sync calendar (42 days)") {m.syncCalendar()}.disabled(m.state.calendarID.isEmpty || m.busy); Text("Moving a workout may conflict with another. Never stack missed sessions; shorten or skip instead. Calendar edits are imported on refresh.").font(.footnote).foregroundStyle(.secondary) } }
        if !m.state.pauses.isEmpty { Section("Travel / recovery blocks") { ForEach(m.state.pauses) { p in VStack(alignment:.leading) {Text(p.label);Text("\(p.start.formatted(date:.abbreviated,time:.omitted)) – \(p.end.formatted(date:.abbreviated,time:.omitted))").font(.caption)} }.onDelete { m.state.pauses.remove(atOffsets:$0) } } }
    }.navigationTitle("Training plan").sheet(item:$edit){EditView(row:$0)}.sheet(isPresented:$pause){PauseView()} } }
}
struct EditView:View {
    @EnvironmentObject var m:Model; @Environment(\.dismiss) var dismiss
    let row:Session; @State var date:Date; @State var title:String; @State var minutes:Int; @State var allDay:Bool
    init(row:Session) {self.row=row; _date=State(initialValue:row.allDay ? row.date : (Calendar.current.component(.hour,from:row.date)==0 ? Days.time(row.date) : row.date)); _title=State(initialValue:row.title); _minutes=State(initialValue:row.minutes); _allDay=State(initialValue:row.allDay)}
    var blocked:Bool { let other=Planner.session(date,m.state,today:m.today); return Days.key(date) != Days.key(row.date) && (other.fixed || (other.sport == .rest && ["Recovery","Pause","Post-event recovery"].contains(other.phase))) }
    var body:some View { NavigationStack { Form { Text(row.detail); TextField("Workout title",text:$title); Toggle("All-day",isOn:$allDay); DatePicker("Date / time",selection:$date,displayedComponents:allDay ? [.date] : [.date,.hourAndMinute]); Stepper("Duration: \(minutes) min",value:$minutes,in:0...600,step:5); if blocked { Text("That day is reserved for an event or recovery.").foregroundStyle(.red) }; Button("Skip this workout",role:.destructive){m.update(row,date:date,title:title,minutes:minutes,allDay:allDay,skip:true);dismiss()}; Button("Restore automatic plan"){m.state.edits.removeValue(forKey:row.id);dismiss()} }.onAppear{ if !allDay && m.state.edits[row.id]==nil && Calendar.current.component(.hour,from:date)==0 && Calendar.current.component(.minute,from:date)==0 { date=Days.time(date,hour:m.state.sessionHour,minute:m.state.sessionMinute) } }.navigationTitle("Adjust session").toolbar { ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}; ToolbarItem(placement:.confirmationAction){Button("Save"){m.update(row,date:date,title:title,minutes:minutes,allDay:allDay);dismiss()}.disabled(blocked || title.isEmpty)} } } }
}
struct PauseView:View { @EnvironmentObject var m:Model; @Environment(\.dismiss) var dismiss; @State var start=Days.day(Date()); @State var end=Days.add(Date(),6); @State var label="Overseas travel"; var body:some View { NavigationStack { Form { TextField("Reason (private)",text:$label);DatePicker("Start",selection:$start,displayedComponents:.date);DatePicker("End (inclusive)",selection:$end,in:Days.day(start)...,displayedComponents:.date);Text("The app removes workouts inside the block, preserves race dates and reduces the following week's load. It will not squeeze missed workouts into later days.") }.navigationTitle("Pause training").toolbar { ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Save"){m.state.pauses.append(Pause(start:Days.day(start),end:Days.day(end),label:label));dismiss()}.disabled(end<start)} } } } }
struct GoalsView:View {
    @EnvironmentObject var m:Model; @State private var show=false; @State private var selection:Race?; @State private var addStone=false; @State private var presetKind:RaceKind?
    var body:some View { NavigationStack { List {
        Section("Your events") {
            ForEach(m.state.races.sorted{$0.start<$1.start}){r in
                Button{selection=r}label:{VStack(alignment:.leading,spacing:5){
                    HStack{Text(r.name).font(.headline);Spacer();Text(r.completed ? "Completed" : r.kind.rawValue).font(.caption).foregroundStyle(.secondary)}
                    Text("\(r.start.formatted(date:.abbreviated,time:.omitted))\(r.end==r.start ? "" : " – \(r.end.formatted(date:.abbreviated,time:.omitted))")").font(.subheadline).foregroundStyle(.secondary)
                    GoalProgressLine(race:r)
                }}.buttonStyle(.plain)
            }
            Button("Add race / hike") {show=true}
        }
        Section {
            ForEach([RaceKind.ultra50,.ultra100,.ultra100M]) { k in
                NavigationLink { PathwayDetail(kind:k) } label: {
                    HStack { VStack(alignment:.leading,spacing:2){Text(k.rawValue).font(.headline);Text(pathwaySubtitle(k)).font(.caption).foregroundStyle(.secondary)}; Spacer(); Text(Planner.pathwayStatus(k,m.state)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        } header: { Text("Long-term pathway") } footer: { Text("Tap a stage to see what it means and what it needs. Stages unlock in order: finish and recover from one before the next build is prescribed.") }
        Section("Running Stones & lottery") {
            HStack { Text("Projected bank"); Spacer(); Text("\(Planner.projectedStones(m.state,today:m.today)) / \(m.state.targetStones) target") }
            HStack { Text("Fresh (earned <24 months)"); Spacer(); Text("\(Planner.freshStones(m.state,at:m.today))") }
            DisclosureGroup("Records & how entry works") {
                HStack { Text("Banked"); Spacer(); Text("\(Planner.bankedStones(m.state))") }
                HStack { Text("Mobility boost (+30%)"); Spacer(); Text(m.state.mobilityBoost ? "On" : "Off").foregroundStyle(.secondary) }
                ForEach(m.state.stoneRecords.sorted{$0.date>$1.date}) { r in VStack(alignment:.leading,spacing:2) { Text("\(r.eventName) — \(r.stones) stone\(r.stones==1 ? "" : "s")\(r.isMajor ? " (Major)" : "")").font(.subheadline); Text("\(r.category.rawValue) · \(r.date.formatted(date:.abbreviated,time:.omitted))").font(.caption).foregroundStyle(.secondary) } }.onDelete { offsets in let sorted=m.state.stoneRecords.sorted{$0.date>$1.date}; let ids=offsets.map{sorted[$0].id}; m.state.stoneRecords.removeAll{ ids.contains($0.id) } }
                Button("Add stone record") { addStone=true }
                Text("Entry to an OCC/CCC/UTMB Final needs at least one stone earned within 24 months plus a valid UTMB Index (OCC 20K+, CCC 50K+, UTMB 100K+). Each stone is an extra lottery chance; a Major finish earns double; a successful draw resets the bank.").font(.caption).foregroundStyle(.secondary)
            }
        }
        let warnings=Planner.warnings(m.state,today:m.today); if !warnings.isEmpty { Section("Readiness checks") { ForEach(warnings,id:\.self){Text($0).font(.subheadline)} } }
    }.navigationTitle("Race goals").sheet(isPresented:$show){RaceEditor(race:nil)}.sheet(item:$selection){RaceEditor(race:$0)}.sheet(item:$presetKind){k in RaceEditor(race:nil,presetKind:k)}.sheet(isPresented:$addStone){StoneEditor()} } }
    func pathwaySubtitle(_ k:RaceKind)->String {
        switch k {
        case .ultra50: return "e.g. UTMB OCC · at least \(k.minimumBuild) build weeks"
        case .ultra100: return "e.g. UTMB CCC · at least \(k.minimumBuild) build weeks"
        case .ultra100M: return "e.g. UTMB 170K · at least \(k.minimumBuild) build weeks"
        default: return "At least \(k.minimumBuild) build weeks"
        }
    }
}
// One simple progress line per event: a bar for time through the build,
// plus sessions done/matched so far. No invented readiness score.
struct GoalProgressLine:View {
    @EnvironmentObject var m:Model; let race:Race
    var body:some View {
        let g=Planner.goalProgress(race,m.state,today:m.today)
        VStack(alignment:.leading,spacing:3) {
            ProgressView(value:g.fraction).tint(.teal)
            Text(progressText(g)).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children:.ignore).accessibilityLabel("\(race.name): \(progressText(g))")
    }
    func progressText(_ g:Planner.GoalProgress)->String {
        if race.completed { return "Completed" }
        var parts=["\(g.phaseLabel)"]
        if g.weeksRemaining>0 { parts.append("\(g.weeksRemaining) week\(g.weeksRemaining==1 ? "" : "s") to go") }
        if g.phaseLabel=="Build" || g.phaseLabel=="Taper" { parts.append("build week \(g.buildWeek) of \(g.totalBuildWeeks)") }
        if g.sessionsSoFar>0 { parts.append("sessions done/matched \(g.sessionsDone)/\(g.sessionsSoFar) so far") }
        return parts.joined(separator:" · ")
    }
}
struct PathwayDetail:View {
    @EnvironmentObject var m:Model; let kind:RaceKind; @State private var adding=false
    var planned:Race? { m.state.races.filter{$0.kind==kind}.sorted{$0.start<$1.start}.first }
    var body:some View { List {
        Section { Text(explanation).font(.body) }
        Section("What it needs") {
            LabeledContent("Minimum build",value:"\(kind.minimumBuild) weeks")
            LabeledContent("Taper / recovery",value:"\(kind.taper) / \(kind.recovery) days")
            if let pre=kind.prerequisite { LabeledContent("Before this",value:"Finish & recover from a \(pre.rawValue)") }
            if let idx=kind.requiredIndex { LabeledContent("UTMB Index needed",value:"\(idx.rawValue) or higher, <24 months old") }
            LabeledContent("Running Stones",value:"At least 1 earned <24 months before entry")
            LabeledContent("Peak week (planned)",value:"\(kind.peak/60)h\(kind.peak%60==0 ? "" : " \(kind.peak%60)m") on feet · ↑\(kind.verticalPeak) m")
        }
        Section("Your status") {
            if let r=planned {
                Text(r.completed ? "\(r.name) — completed \(r.end.formatted(date:.abbreviated,time:.omitted))" : "\(r.name) — \(r.start.formatted(date:.abbreviated,time:.omitted))")
                if !r.completed { GoalProgressLine(race:r) }
            } else {
                Text("No \(kind.rawValue) event registered yet. The pathway is a ladder, not a booking: add an event only when you have entered (or firmly plan to enter) one, and the planner will build toward it.")
                Button("Add a \(kind.rawValue) event") { adding=true }
            }
        }
    }.navigationTitle(kind.rawValue).sheet(isPresented:$adding){RaceEditor(race:nil,presetKind:kind)} }
    var explanation:String {
        switch kind {
        case .ultra50: return "The first ultra stage — for example UTMB OCC (about 60 km, 3,500 m+). It proves back-to-back long days, downhill durability and fuelling at 70-90 g/hour before longer races are prescribed."
        case .ultra100: return "The second stage — for example UTMB CCC (about 100 km). The planner only prescribes a full 100K build after a completed, recovered 50K; until then training is held at the 50K stage."
        case .ultra100M: return "The final stage — for example UTMB (about 170 km). It needs a completed 100K first, a 100K UTMB Index, and a rebuilt stone bank, because a successful lottery draw resets the bank."
        default: return "A long-term stage. Finish and recover from the previous stage before building for this one."
        }
    }
}
struct RaceEditor:View { @EnvironmentObject var m:Model; @Environment(\.dismiss) var dismiss; let race:Race?; @State var name:String; @State var kind:RaceKind; @State var start:Date; @State var end:Date; @State var completed:Bool
    @State var distanceKm:String; @State var elevationGain:String; @State var elevationLoss:String
    @State var category:String; @State var stones:String; @State var isMajor:Bool
    init(race:Race?,presetKind:RaceKind?=nil) { self.race=race;_name=State(initialValue:race?.name ?? "");_kind=State(initialValue:race?.kind ?? presetKind ?? .ultra50);_start=State(initialValue:race?.start ?? Days.add(Date(),120));_end=State(initialValue:race?.end ?? Days.add(Date(),120));_completed=State(initialValue:race?.completed ?? false)
        _distanceKm=State(initialValue:race?.distanceKm.map{String($0)} ?? "");_elevationGain=State(initialValue:race?.elevationGain.map{String($0)} ?? "");_elevationLoss=State(initialValue:race?.elevationLoss.map{String($0)} ?? "")
        _category=State(initialValue:race?.utmbCategory?.rawValue ?? "None");_stones=State(initialValue:race?.stonesAwarded.map{String($0)} ?? "");_isMajor=State(initialValue:race?.isMajor ?? false) }
    var body:some View { NavigationStack { Form { TextField("Event name",text:$name);Picker("Distance / type",selection:$kind){ForEach(RaceKind.allCases){Text($0.rawValue).tag($0)}};DatePicker("Date",selection:$start,displayedComponents:.date);if kind == .hike {DatePicker("End",selection:$end,in:Days.day(start)...,displayedComponents:.date)};Toggle("Completed and recovered",isOn:$completed).disabled(start>m.today);
        DisclosureGroup("Race demand (optional)") { TextField("Distance km",text:$distanceKm).keyboardType(.decimalPad); TextField("Elevation gain m",text:$elevationGain).keyboardType(.numberPad); TextField("Elevation loss m",text:$elevationLoss).keyboardType(.numberPad); Text("Known climb sets the peak weekly vertical budget at about 75% of race gain. OCC is about 60 km with 3,500 m+.").font(.caption).foregroundStyle(.secondary) }
        DisclosureGroup("UTMB entry (optional)") { Picker("UTMB category",selection:$category){Text("None").tag("None");ForEach(UTMBCategory.allCases){Text($0.rawValue).tag($0.rawValue)}}; TextField("Stones if finished",text:$stones).keyboardType(.numberPad); Toggle("Major (double stones)",isOn:$isMajor); Text("Planned stones project the lottery bank; add a stone record in Goals after finishing. Non-Series races earn no stones.").font(.caption).foregroundStyle(.secondary) }; if let race {Button("Remove event",role:.destructive){m.state.races.removeAll{$0.id==race.id};dismiss()}};Text("Changing an event regenerates the surrounding build, taper and recovery. Existing manual session edits are retained unless protected by recovery.").font(.footnote) }.navigationTitle(race==nil ? "Add goal" : "Edit goal").toolbar{ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Save"){var r=Race(id:race?.id ?? UUID(),name:name,kind:kind,start:Days.day(start),end:kind == .hike ? Days.day(end) : Days.day(start),completed:completed && start<=m.today); r.distanceKm=Double(distanceKm); r.elevationGain=Int(elevationGain); r.elevationLoss=Int(elevationLoss); r.utmbCategory=UTMBCategory(rawValue:category); r.stonesAwarded=Int(stones); r.isMajor=isMajor;m.state.races.removeAll{$0.id==r.id};m.state.races.append(r);dismiss()}.disabled(name.isEmpty || (kind == .hike && end<start))}} } }
}
struct LogView: View {
    @EnvironmentObject var m: Model
    @State private var showsImportedActivities = false
    var body: some View { NavigationStack { List {
        Section("Last 7 days · imported only") {
            let acts=m.state.activities.filter{ (0...6).contains(Days.between($0.start,m.today)) }
            let foot=acts.filter{$0.sport.foot}
            let distances=foot.compactMap(\.km)
            let elevations=foot.compactMap(\.elevation)
            HStack { Text("Time on feet"); Spacer(); Text(foot.isEmpty ? "—" : "\(foot.reduce(0){$0+$1.minutes}) min") }
            HStack { Text("Known distance"); Spacer(); Text(distances.isEmpty ? "—" : String(format:"%.1f km",distances.reduce(0,+))) }
            HStack { Text("Known elevation gain"); Spacer(); Text(elevations.isEmpty ? "—" : "\(Int(elevations.reduce(0,+))) m") }
            if !foot.isEmpty { Text("Distance available: \(distances.count)/\(foot.count) · Elevation: \(elevations.count)/\(foot.count) workouts").font(.caption).foregroundStyle(.secondary) }
            let rows=m.rows(Days.add(m.today,-6),7).filter{$0.minutes>0 && $0.sport != .rest}
            HStack { Text("Matched or marked sessions"); Spacer(); Text("\(rows.filter{m.state.done.contains($0.id) || !Planner.matches($0,m.state.activities).isEmpty}.count) / \(rows.count)") }
            Text("Missing workouts or fields are not proof of inactivity. Matching means a compatible activity on the same day, not full completion.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Apple Health import") {
            DisclosureGroup("Import details") {
            Text(m.status).font(.caption).foregroundStyle(.secondary)
            if m.state.activities.isEmpty { Text("No workouts returned. Check Suunto → Save to Apple Health and Health permissions.") }
            else {
                let all=m.state.activities
                Text("\(all.count) workouts in the last 180 days · \(all.filter{$0.hr != nil}.count) with average HR").font(.caption)
                Text("Latest: \(all[0].start.formatted(date:.abbreviated,time:.shortened))").font(.caption)
                Text("HR may be sparse or wrong at source. It is not used to increase training load. Elevation and distance are reported only when supplied.").font(.caption).foregroundStyle(.secondary)
            }
            }
            Button("Refresh Apple Health") { Task { await m.refresh() } }.disabled(m.busy || !m.healthEnabled)
        }
        Section {
            DisclosureGroup("Imported activities (\(m.state.activities.count))", isExpanded: $showsImportedActivities) {
                ForEach(Array(m.state.activities.prefix(100))) { a in
                    VStack(alignment:.leading,spacing:4) {
                        Text(a.title).font(.headline)
                        Text("\(a.start.formatted(date:.abbreviated,time:.shortened)) · Apple Health / \(a.source)").font(.caption).foregroundStyle(.secondary)
                        Text("\(a.minutes) min · " + (a.km.map{String(format:"%.2f km",$0)} ?? "Distance unavailable")).font(.subheadline)
                        if let km=a.km, km>0, [.run,.trail,.hike].contains(a.sport) { Text(String(format:"%.1f min/km (workout average)",Double(a.minutes)/km)).font(.caption) }
                        Text(a.elevation.map{"\(Int($0)) m ascent"} ?? "Elevation unavailable").font(.caption)
                        Text(a.hr.map{"Reported avg HR: \(Int($0)) bpm"} ?? "HR unavailable").font(.caption)
                        if let kcal=a.kcal { Text("\(Int(kcal)) kcal reported").font(.caption) }
                    }
                }
            }
        }
    }.navigationTitle("Progress").refreshable{await m.refresh()} } }
}

// MARK: - Adventure tab (removable, visual only)
// Custom painted Coast to Coast prototype. Read-only: never changes
// the plan, goals or calendar. Fog covers everything ahead; foot km
// moves the characters, strength clears fog ahead, elevation only
// widens the clear circle around the team's current position (never
// spots elsewhere), checkpoints give postcard/stamp/spirit.
extension AdventureCheckpoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}
extension AdventurePoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}
struct AdventureView: View {
    @EnvironmentObject var m: Model
    @AppStorage("adventureRouteID") private var routeID = "coast-to-coast"
    @AppStorage("adventureSince") private var sinceStamp = 0.0
    @AppStorage("adventureSinceByRoute") private var sinceByRouteJSON = ""
    @AppStorage("adventureCharacter") private var character = Adventure.defaultIcon
    @AppStorage("adventurePartnerCharacter") private var partnerCharacter = "penguin"
    @AppStorage("adventureCountersByRoute") private var countersJSON = ""
    @State private var camera: MapCameraPosition = .automatic
    @State private var scenery: AdventureCheckpoint?
    @State private var confirmRestart = false
    var route: AdventureRoute { AdventureRoute.named(routeID) }
    var sinceByRoute: [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: Data(sinceByRouteJSON.utf8))) ?? [:]
    }
    var since: Date {
        let stamp = sinceByRoute[route.id] ?? sinceStamp
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : m.today
    }
    // Restart resets only my progress on this route, from now.
    // Partner totals and character for the route are kept.
    func restartRoute() {
        var map = sinceByRoute
        map[route.id] = m.today.timeIntervalSince1970
        if let data = try? JSONEncoder().encode(map) { sinceByRouteJSON = String(decoding: data, as: UTF8.self) }
        var c = counter
        if !c.started {
            c.partnerCharacter = Adventure.validCharacter(partnerCharacter, fallback: "penguin")
        }
        c.baseKm = 0; c.baseStrength = 0; c.baseElevation = 0
        c.km = 0; c.strength = 0; c.elevation = 0
        c.windowStart = Date().timeIntervalSince1970
        c.doneFromDay = Days.key(Days.add(m.today, 1))
        c.versioned = true; c.started = true
        saveCounter(c)
    }
    // Per-route counters: each map owns km/strength/elevation and
    // partner totals, persisted by route id. New activities are
    // counted once, into the currently selected route only.
    var counters: [String: AdventureRouteCounter] {
        (try? JSONDecoder().decode([String: AdventureRouteCounter].self, from: Data(countersJSON.utf8))) ?? [:]
    }
    var counter: AdventureRouteCounter { counters[route.id] ?? AdventureRouteCounter() }
    var partner: AdventurePartnerTotals {
        AdventurePartnerTotals(km: counter.partnerKm, strength: counter.partnerStrength,
                               elevation: counter.partnerElevation, character: counter.partnerCharacter)
    }
    var progress: AdventureProgress { Adventure.progress(route: route, counter: counter) }
    func saveCounter(_ c: AdventureRouteCounter) {
        var map = counters; map[route.id] = c
        if let data = try? JSONEncoder().encode(map) { countersJSON = String(decoding: data, as: UTF8.self) }
    }
    func savePartner(_ totals: AdventurePartnerTotals) {
        let t = Adventure.clampedPartner(totals, route: route)
        var c = counter
        c.partnerKm = t.km; c.partnerStrength = t.strength; c.partnerElevation = t.elevation
        c.partnerCharacter = t.character
        saveCounter(c)
    }
    // Recompute own totals from source data every sync: same-count
    // Health replacements, edits and deletions are reflected,
    // duplicates count once, and only activities inside this
    // route's window (not historical imports, not future ones)
    // count. Storage stays bounded: no seen-ID lists.
    func syncCounter() {
        let now = Date()
        var c = counter
        if !c.started {
            // First visit to this map. The very first route seeds
            // from its start date; later routes count only activity
            // from now, so switching maps never carries km across.
            c.started = true; c.versioned = true
            c.partnerCharacter = Adventure.validCharacter(partnerCharacter, fallback: "penguin")
            if counters.isEmpty {
                c.windowStart = Days.day(since).timeIntervalSince1970
                c.doneFromDay = Days.key(since)
            } else {
                c.windowStart = now.timeIntervalSince1970
                c.doneFromDay = Days.key(Days.add(m.today, 1))
            }
        } else if !c.versioned || c.windowStart <= 0 {
            // Legacy incremental counter: freeze what it accumulated
            // as the base, recompute everything from now on. The old
            // global partner character becomes this route's.
            c.baseKm = c.km; c.baseStrength = c.strength; c.baseElevation = c.elevation
            c.windowStart = now.timeIntervalSince1970
            c.doneFromDay = Days.key(Days.add(m.today, 1))
            c.versioned = true
            c.partnerCharacter = Adventure.validCharacter(partnerCharacter, fallback: "penguin")
        }
        let totals = Adventure.totals(
            activities: m.state.activities, done: m.state.done, state: m.state,
            windowStart: Date(timeIntervalSince1970: c.windowStart),
            doneFromDay: Days.date(c.doneFromDay.isEmpty ? Days.key(m.today) : c.doneFromDay),
            until: now.addingTimeInterval(1), today: m.today)
        c.km = c.baseKm + totals.km
        c.strength = c.baseStrength + totals.strength
        c.elevation = c.baseElevation + totals.elevation
        c.partnerKm = min(route.distanceKm, max(0, c.partnerKm))
        if c != counter { saveCounter(c) }
    }
    // A checkpoint is visible only when the strength-cleared fog
    // corridor reaches it; visible means tappable peek. Elevation
    // never reveals checkpoints elsewhere — it only widens the
    // clear circle around the team. Fully fogged checkpoints show
    // no icon at all.
    func isVisible(_ cp: AdventureCheckpoint) -> Bool {
        cp.km <= progress.revealedKm
    }
    func symbol(_ cp: AdventureCheckpoint) -> String {
        if cp.km > 0 && cp.km <= progress.kmDone { return "photo" }
        if isVisible(cp) { return "eye" }
        return "cloud.fog"
    }
    var body: some View { NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 14) {
        HStack {
            Text(route.name).font(.title2.bold())
            Spacer()
            Text("\(Int(progress.kmDone)) / ~\(Int(route.distanceKm)) km").font(.headline)
            if progress.finished { Image(systemName: "flag.checkered").font(.headline) }
        }
        AdventurePaintedMapView(route: route, progress: progress, partnerCharacter: partner.character)
            .frame(height: route.id == "john-muir" || route.id == "kungsleden" ? 430 : 330)
            .clipShape(RoundedRectangle(cornerRadius: 20))
        ProgressView(value: progress.fraction).tint(.orange)
        HStack(spacing: 16) {
            Label("\(Int(progress.kmDone)) km", systemImage: "figure.walk")
            Label("\(progress.strengthSessions)", systemImage: "dumbbell")
            Label("\(Int(progress.revealedKm)) km", systemImage: "cloud.fog")
            Spacer()
            Button { confirmRestart = true } label: { Image(systemName: "arrow.counterclockwise") }
                .accessibilityLabel("Restart route from today")
        }.font(.headline)
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 12) {
            ForEach(Adventure.teamIcons, id: \.self) { name in
                Button { character = name } label: {
                    VStack(spacing: 3) {
                        AdventureCharacterView(name: name, walking: false).frame(width: 74, height: 54)
                        Text(name == "noface" ? "No-Face" : name.capitalized)
                            .font(.system(.caption, design: .serif).bold()).foregroundStyle(Color(red: 0.25, green: 0.32, blue: 0.24))
                    }
                    .padding(8)
                    .background(LinearGradient(colors: [Color(red: 0.99, green: 0.96, blue: 0.88), Color(red: 0.94, green: 0.88, blue: 0.74)], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(character == name ? Color.orange : Color(red: 0.72, green: 0.62, blue: 0.45), lineWidth: character == name ? 3 : 1))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                }.buttonStyle(.plain).accessibilityLabel("Choose \(name)")
            }
            Text("You travel together as one team.").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
        } }
        HStack(spacing: 10) {
            Text("Partner").font(.subheadline.bold())
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
                ForEach(Adventure.teamIcons, id: \.self) { name in
                    Button { var t = partner; t.character = name; savePartner(t) } label: {
                        VStack(spacing: 2) {
                            AdventureCharacterView(name: name, walking: false).frame(width: 56, height: 42)
                            Text(name == "noface" ? "No-Face" : name.capitalized)
                                .font(.system(.caption2, design: .serif).bold()).foregroundStyle(Color(red: 0.25, green: 0.32, blue: 0.24))
                        }.padding(6)
                        .background(LinearGradient(colors: [Color(red: 0.99, green: 0.96, blue: 0.88), Color(red: 0.94, green: 0.88, blue: 0.74)], startPoint: .top, endPoint: .bottom))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(partner.character == name ? Color.teal : Color(red: 0.72, green: 0.62, blue: 0.45), lineWidth: partnerCharacter == name ? 3 : 1))
                    }.buttonStyle(.plain).accessibilityLabel("Partner character \(name)")
                }
            } }
        }
        DisclosureGroup("Test partner (this phone only)") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Local mimic until partner sync exists. Aggregate totals only — no health, GPS or dates. The map and rewards only ever show team sums, never a split.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Partner km: \(Int(partner.km))", value: Binding(
                    get: { partner.km },
                    set: { var t = partner; t.km = max(0, $0); savePartner(t) }),
                    in: 0...route.distanceKm, step: 5)
                Stepper("Partner strength sessions: \(partner.strength)", value: Binding(
                    get: { partner.strength },
                    set: { var t = partner; t.strength = max(0, $0); savePartner(t) }),
                    in: 0...200)
                Stepper("Partner elevation: \(Int(partner.elevation)) m", value: Binding(
                    get: { partner.elevation },
                    set: { var t = partner; t.elevation = max(0, $0); savePartner(t) }),
                    in: 0...50000, step: 100)
                Button("Clear test partner") { savePartner(AdventurePartnerTotals()) }
                    .buttonStyle(.bordered)
            }.padding(.top, 6)
        }.font(.subheadline)
        AdventureRewardsView(route: route, progress: progress)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(route.checkpoints) { cp in
                    Button {
                        if isVisible(cp) { scenery = cp }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: symbol(cp)).font(.title3)
                            Text(isVisible(cp) ? cp.name : "Hidden").font(.caption2).lineLimit(1)
                            Text("\(Int(cp.km)) km").font(.caption2).foregroundStyle(.secondary)
                        }.frame(width: 86).padding(.vertical, 8)
                         .background(Color.secondary.opacity(0.08))
                         .clipShape(RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }
        }
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            ForEach(AdventureRoute.all) { r in
                Button { routeID = r.id } label: {
                    HStack {
                        Text(r.name).font(.subheadline.bold()).lineLimit(1)
                        Spacer()
                        Text("~\(Int(r.distanceKm)) km").font(.caption).foregroundStyle(.secondary)
                        if r.id == route.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange) }
                    }.padding(12)
                     .background(Color.secondary.opacity(r.id == route.id ? 0.16 : 0.07))
                     .clipShape(RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain)
            }
        }
    }.padding() }
    .navigationTitle("Adventure")
    .refreshable { await m.refresh() }
    .onAppear {
        camera = .region(AdventureMapView.region(for: route))
        character = Adventure.validCharacter(character)
        partnerCharacter = Adventure.validCharacter(partnerCharacter, fallback: "penguin")
        syncCounter()
    }
    .onChange(of: routeID) { _, _ in camera = .region(AdventureMapView.region(for: route)); syncCounter() }
    .onChange(of: m.state.activities) { _, _ in syncCounter() }
    .onChange(of: m.state.done) { _, _ in syncCounter() }
    .confirmationDialog("Restart \(route.name)?", isPresented: $confirmRestart,
                        titleVisibility: .visible) {
        Button("Restart my progress", role: .destructive) { restartRoute() }
        Button("Cancel", role: .cancel) { }
    } message: {
        Text("Your km, strength and elevation on this route start again from today. Partner totals on this route are kept.")
    }
    .sheet(item: $scenery) { cp in AdventureSceneryView(route: route, checkpoint: cp, progress: progress) }
    } }
}
struct AdventureRewardsView: View {
    let route: AdventureRoute
    let progress: AdventureProgress
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                rewardCard(symbol: "binoculars", title: "Visibility",
                           value: "+\(Int(progress.visibilityRadius - Adventure.baseVisibilityRadius)) around you",
                           detail: "\(Int(progress.elevationGain)) m climbed")
                rewardCard(symbol: "envelope.open", title: "Postcards",
                           value: "\(progress.unlockedCount) / \(max(0, route.checkpoints.count - 1))",
                           detail: "Stamp and spirit at each checkpoint")
            }
            ProgressView(value: progress.viewpointProgress).tint(.teal)
            Text("Next widening at \(Int(Double(progress.viewpoints + 1) * Adventure.elevationPerViewpoint)) m elevation. Elevation only widens the clear circle around you.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    func rewardCard(symbol: String, title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.orange)
            Text(title).font(.caption.bold())
            Text(value).font(.subheadline.bold()).lineLimit(1)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
         .background(Color.secondary.opacity(0.08))
         .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
struct AdventureCharacterView: View {
    let name: String
    var walking = true
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.16)) { context in
            let tick = walking ? Int(context.date.timeIntervalSinceReferenceDate / 0.16) : 0
            let phase = Double(tick % 8) / 8.0 * Double.pi * 2
            ZStack(alignment: .bottom) {
                if walking {
                    HStack(spacing: 10) {
                        Capsule().fill(Color.brown.opacity(tick % 2 == 0 ? 0.55 : 0.15)).frame(width: 12, height: 4)
                        Capsule().fill(Color.brown.opacity(tick % 2 == 0 ? 0.15 : 0.55)).frame(width: 12, height: 4)
                    }.offset(y: 5)
                }
                Image(uiImage: Self.croppedFrame(assetName(frame: tick))).resizable().scaledToFit().clipped()
                    .rotationEffect(.degrees(walking ? sin(phase) * (name == "penguin" ? 7 : 2) : 0), anchor: .bottom)
                    .offset(x: walking ? sin(phase) * (name == "penguin" ? 3 : 1) : 0,
                            y: walking ? -abs(sin(phase)) * (name == "penguin" ? 7 : 4) : 0)
            }
        }
    }
    // Frames are pre-sliced isolated on an extended transparent
    // canvas; no inset crop (that cut characters and kept bleed).
    // Moro frames come from AdventureMoroOpaqueAssets: the old
    // white-background removal made her white fur transparent, so
    // she is re-embedded with an opaque body (edge flood-fill only).
    static func croppedFrame(_ name: String) -> UIImage {
        AdventureMoroOpaqueAssets.image(name)
            ?? AdventureAssets.image(name) ?? UIImage()
    }
    func assetName(frame: Int) -> String {
        switch name {
        case "penguin": return "AdventurePenguin\(abs(frame) % 4)"
        case "moro": return "AdventureMoroOpaque\(abs(frame) % 4)"
        case "san": return "AdventureSan\(abs(frame) % 8)"
        case "ashitaka": return "AdventureAshitaka\(abs(frame) % 8)"
        case "yakul": return "AdventureYakul\(abs(frame) % 4)"
        case "catbus": return "AdventureCatbus\(abs(frame) % 4)"
        case "noface": return "AdventureNoFace\(abs(frame) % 4)"
        case "jiji": return "AdventureJiji\(abs(frame) % 4)"
        default: return "AdventureMoroOpaque\(abs(frame) % 4)"
        }
    }
}
struct AdventurePaintedMapView: View {
    @AppStorage("adventureCharacter") private var character = Adventure.defaultIcon
    let route: AdventureRoute
    let progress: AdventureProgress
    var partnerCharacter: String = "penguin"
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var rotation: Angle = .zero
    @State private var lastRotation: Angle = .zero
    var mapAsset: String {
        switch route.id {
        case "larapinta": return "AdventureLarapintaMap"
        case "john-muir": return "AdventureJohnMuirMap"
        case "kungsleden": return "AdventureKungsledenMap"
        case "lycian-way": return "AdventureLycianMap"
        case "camino": return "AdventureCaminoMap"
        case "gr10": return "AdventureGR10Map"
        case "shikoku-88": return "AdventureShikokuMap"
        default: return "AdventureCoastMap"
        }
    }
    // Checkpoint points: hand-placed for Coast to Coast; other routes
    // projected from real checkpoint lat/lon so shape/direction match
    // the real world route on the top-down painted map.
    var checkpointPoints: [CGPoint] {
        if route.id == "coast-to-coast" { return Self.coastPoints }
        let lats = route.checkpoints.map(\.lat), lons = route.checkpoints.map(\.lon)
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 1
        let minLon = lons.min() ?? 0, maxLon = lons.max() ?? 1
        return route.checkpoints.map { cp in
            let x = maxLon > minLon ? (cp.lon - minLon) / (maxLon - minLon) : 0.5
            let y = maxLat > minLat ? 1 - (cp.lat - minLat) / (maxLat - minLat) : 0.5
            return CGPoint(x: 0.08 + x * 0.84, y: 0.10 + y * 0.80)
        }
    }
    // Top-down approved map. Points are checkpoint positions in real
    // west-to-east order: St Bees, Ennerdale, Grasmere, Patterdale,
    // Shap, Kirkby Stephen, Reeth, Richmond, Ingleby Cross,
    // Blakey Ridge, Grosmont, Robin Hood's Bay.
    static let coastPoints: [CGPoint] = [
        .init(x: 0.09, y: 0.37), .init(x: 0.14, y: 0.30),
        .init(x: 0.25, y: 0.42), .init(x: 0.28, y: 0.31),
        .init(x: 0.34, y: 0.31), .init(x: 0.43, y: 0.41),
        .init(x: 0.54, y: 0.55), .init(x: 0.60, y: 0.53),
        .init(x: 0.71, y: 0.50), .init(x: 0.80, y: 0.55),
        .init(x: 0.87, y: 0.46), .init(x: 0.92, y: 0.50)
    ]
    // Points live in the fitted image rect (see body), never the
    // outer frame, so portrait maps cannot crop away from them.
    func point(fraction: Double, rect: CGRect) -> CGPoint {
        let km = min(max(fraction, 0), 1) * route.distanceKm
        let cps = route.checkpoints
        guard cps.count == checkpointPoints.count, cps.count > 1 else {
            return CGPoint(x: rect.minX + rect.width * 0.09,
                           y: rect.minY + rect.height * 0.37)
        }
        var i = 0
        while i < cps.count - 2 && km > cps[i + 1].km { i += 1 }
        let span = max(cps[i + 1].km - cps[i].km, 1)
        let t = min(max((km - cps[i].km) / span, 0), 1)
        let a = checkpointPoints[i], b = checkpointPoints[i + 1]
        return CGPoint(x: rect.minX + (a.x + (b.x - a.x) * t) * rect.width,
                       y: rect.minY + (a.y + (b.y - a.y) * t) * rect.height)
    }
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // Fit the whole painted map inside the frame (letterbox),
            // and place every point in that fitted rect. scaledToFill
            // cropped portrait maps (John Muir, Kungsleden) while
            // points used frame coordinates, misaligning checkpoints.
            let imgSize = AdventureAssets.image(mapAsset)?.size ?? size
            let pad: CGFloat = 28
            let scale = min((size.width - pad * 2) / max(imgSize.width, 1),
                            (size.height - pad * 2) / max(imgSize.height, 1))
            let fitted = CGSize(width: imgSize.width * scale,
                                height: imgSize.height * scale)
            let rect = CGRect(x: (size.width - fitted.width) / 2,
                              y: (size.height - fitted.height) / 2,
                              width: fitted.width, height: fitted.height)
            let doneFraction = route.distanceKm > 0 ? min(progress.kmDone / route.distanceKm, 1) : 0
            let revealedFraction = route.distanceKm > 0 ? min(max(progress.revealedKm, progress.kmDone) / route.distanceKm, 1) : 0
            let team = point(fraction: doneFraction, rect: rect)
            ZStack {
                AdventureAssetImage(name: mapAsset).scaledToFill()
                    .frame(width: size.width * 1.6, height: size.height * 1.6)
                    .blur(radius: 18).opacity(0.85).clipped()
                AdventureAssetImage(name: mapAsset).scaledToFit()
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                Canvas { context, _ in
                    var line = Path()
                    for step in 0...120 {
                        let p = point(fraction: revealedFraction * Double(step) / 120, rect: rect)
                        if step == 0 { line.move(to: p) } else { line.addLine(to: p) }
                    }
                    context.stroke(line, with: .color(.white.opacity(0.9)),
                                   style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 7]))
                }.allowsHitTesting(false)
                fogLayer(rect: rect, revealedFraction: revealedFraction, team: team)
                // Only corridor-revealed checkpoints get an icon;
                // fully fogged ones show nothing through fog, and
                // elevation opens no checkpoint spots elsewhere.
                ForEach(route.checkpoints.filter {
                    $0.km <= progress.revealedKm
                }) { cp in
                    let f = route.distanceKm > 0 ? cp.km / route.distanceKm : 0
                    let p = point(fraction: f, rect: rect)
                    Image(systemName: cp.km > 0 && cp.km <= progress.kmDone
                          ? "photo.circle.fill" : "eye.circle.fill")
                        .font(.caption).foregroundStyle(.white, .black.opacity(0.55))
                        .position(p)
                }
                HStack(alignment: .bottom, spacing: -8) {
                    AdventureCharacterView(name: Adventure.validCharacter(character)).frame(width: 92, height: 64)
                    AdventureCharacterView(name: Adventure.validCharacter(partnerCharacter, fallback: "penguin")).frame(width: 52, height: 70)
                }
                .shadow(color: .black.opacity(0.25), radius: 4, y: 3)
                .scaleEffect(1 / zoom)
                .rotationEffect(.degrees(-rotation.degrees))
                .position(x: team.x, y: team.y - 28 / zoom)
            }
            .scaleEffect(zoom)
            .rotationEffect(rotation)
            .offset(pan)
            // Apple-Maps-like: one/two-finger pan always, pinch zoom,
            // two-finger rotate, all simultaneous. Map owns touches
            // inside its frame; page scrolls from outside the map.
            .gesture(SimultaneousGesture(
                SimultaneousGesture(
                    MagnificationGesture()
                        .onChanged { v in zoom = min(4, max(0.8, lastZoom * v)) }
                        .onEnded { _ in lastZoom = zoom },
                    RotationGesture()
                        .onChanged { v in rotation = lastRotation + v }
                        .onEnded { _ in lastRotation = rotation }),
                DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        let maxX = size.width * 0.75, maxY = size.height * 0.75
                        pan = CGSize(width: min(maxX, max(-maxX, lastPan.width + v.translation.width)),
                                     height: min(maxY, max(-maxY, lastPan.height + v.translation.height)))
                    }
                    .onEnded { _ in lastPan = pan }))
            .onTapGesture(count: 2) {
                withAnimation { zoom = 1; lastZoom = 1; pan = .zero; lastPan = .zero; rotation = .zero; lastRotation = .zero }
            }
            .onChange(of: route.id) { _, _ in zoom = 1; lastZoom = 1; pan = .zero; lastPan = .zero; rotation = .zero; lastRotation = .zero }
        }
         .accessibilityLabel("Painted \(route.name) map, \(Int(progress.fraction * 100)) percent, fog ahead")
    }
    func fogLayer(rect: CGRect, revealedFraction: Double, team: CGPoint) -> some View {
        Canvas { context, _ in
            // Fill fog over the fitted map only, then punch holes
            // with destinationOut so overlapping holes never cancel.
            context.fill(Path(rect),
                         with: .color(Color(red: 0.93, green: 0.95, blue: 0.94).opacity(0.96)))
            context.blendMode = .destinationOut
            let steps = 90
            for step in 0...steps {
                let f = revealedFraction * Double(step) / Double(steps)
                let p = point(fraction: f, rect: rect)
                let radius = 48.0
                context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
                             with: .color(.black))
            }
            // Elevation: ONLY a wider clear circle at the team's
            // current position. No viewpoint spots elsewhere on the
            // map, and no extra start circle once the team has moved.
            let r = progress.visibilityRadius
            context.fill(Path(ellipseIn: CGRect(x: team.x - r, y: team.y - r, width: r * 2, height: r * 2)),
                         with: .color(.black))
        }
        .compositingGroup()
        .blur(radius: 3)
        .allowsHitTesting(false)
    }
}
struct AdventureMapView: View {
    @AppStorage("adventureCharacter") private var character = Adventure.defaultIcon
    let route: AdventureRoute
    let progress: AdventureProgress
    var partnerCharacter: String = "penguin"
    @Binding var camera: MapCameraPosition
    var onTapCheckpoint: (AdventureCheckpoint) -> Void
    static func region(for route: AdventureRoute) -> MKCoordinateRegion {
        let lats = route.checkpoints.map(\.lat), lons = route.checkpoints.map(\.lon)
        let center = CLLocationCoordinate2D(latitude: ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2,
                                            longitude: ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max(0.4, ((lats.max() ?? 0) - (lats.min() ?? 0)) * 1.25),
                                    longitudeDelta: max(0.4, ((lons.max() ?? 0) - (lons.min() ?? 0)) * 1.25))
        return MKCoordinateRegion(center: center, span: span)
    }
    func line(from: Double, to: Double) -> [CLLocationCoordinate2D] {
        guard to > from else { return [] }
        var pts = [Adventure.position(route: route, km: from).coordinate]
        pts += route.checkpoints.filter { $0.km > from && $0.km < to }.map(\.coordinate)
        pts.append(Adventure.position(route: route, km: to).coordinate)
        return pts
    }
    var body: some View {
        let done = min(progress.kmDone, route.distanceKm)
        let revealed = max(done, progress.revealedKm)
        Map(position: $camera) {
            if line(from: 0, to: done).count > 1 {
                MapPolyline(coordinates: line(from: 0, to: done)).stroke(Color.orange, lineWidth: 5)
            }
            if line(from: done, to: revealed).count > 1 {
                MapPolyline(coordinates: line(from: done, to: revealed)).stroke(Color.teal, lineWidth: 4)
            }
            ForEach(route.checkpoints.filter {
                $0.km <= progress.revealedKm
            }) { cp in
                Annotation(cp.name, coordinate: cp.coordinate) {
                    Button { onTapCheckpoint(cp) } label: {
                        Image(systemName: cp.km > 0 && cp.km <= progress.kmDone ? "photo" : "eye")
                            .font(.caption).padding(6)
                            .background(Color.white.opacity(0.9)).clipShape(Circle())
                    }.buttonStyle(.plain)
                }
            }
            Annotation("Team", coordinate: Adventure.position(route: route, km: done).coordinate) {
                HStack(alignment: .bottom, spacing: -8) {
                    AdventureCharacterView(name: Adventure.validCharacter(character)).frame(width: 76, height: 54)
                    AdventureCharacterView(name: Adventure.validCharacter(partnerCharacter, fallback: "penguin")).frame(width: 44, height: 60)
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic))
        .accessibilityLabel("\(route.name) map, \(Int(progress.fraction * 100)) percent")
    }
}
struct AdventureSceneryView: View {
    var route: AdventureRoute = AdventureRoute.fallback
    let checkpoint: AdventureCheckpoint
    var progress: AdventureProgress? = nil
    var mapAsset: String {
        switch route.id {
        case "larapinta": return "AdventureLarapintaMap"
        case "john-muir": return "AdventureJohnMuirMap"
        case "kungsleden": return "AdventureKungsledenMap"
        case "lycian-way": return "AdventureLycianMap"
        case "camino": return "AdventureCaminoMap"
        case "gr10": return "AdventureGR10Map"
        case "shikoku-88": return "AdventureShikokuMap"
        default: return "AdventureCoastMap"
        }
    }
    var spirit: String {
        let spirits = ["jiji", "noface", "catbus", "yakul", "moro", "san", "ashitaka"]
        let idx = route.checkpoints.firstIndex { $0.name == checkpoint.name } ?? 0
        return spirits[idx % spirits.count]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(checkpoint.name).font(.title3.bold())
                Spacer()
                Text("\(Int(checkpoint.km)) km").font(.headline).foregroundStyle(.secondary)
            }
            // Postcard: zoomed crop of the painted map at this
            // checkpoint, with route stamp and collectible spirit.
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    let f = route.distanceKm > 0 ? checkpoint.km / route.distanceKm : 0
                    AdventureAssetImage(name: mapAsset).scaledToFill()
                        .frame(width: geo.size.width * 2.2, height: geo.size.height * 2.2)
                        .offset(x: -geo.size.width * 1.2 * f, y: -geo.size.height * 0.6)
                }
                .frame(height: 300).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 4) {
                    if checkpoint.km > 0 && checkpoint.km <= (progress?.kmDone ?? 0) {
                        Label("Postcard collected", systemImage: "envelope.open")
                        Label("Route stamp added", systemImage: "seal")
                        Label("Spirit collected", systemImage: "sparkles")
                    } else {
                        Label("Peek ahead through the fog", systemImage: "eye")
                        Label("Postcard, stamp and spirit on arrival", systemImage: "envelope")
                    }
                }.font(.subheadline.bold()).padding(12)
                 .background(Color.white.opacity(0.88))
                 .clipShape(RoundedRectangle(cornerRadius: 14)).padding(12)
                VStack {
                    ZStack {
                        Circle().stroke(Color.orange, lineWidth: 3).frame(width: 74, height: 74)
                        VStack(spacing: 1) {
                            Text(route.name).font(.caption2.bold()).lineLimit(1)
                            Text("\(Int(checkpoint.km)) km").font(.caption2)
                        }.foregroundStyle(.orange).frame(width: 66)
                    }.rotationEffect(.degrees(-12))
                    AdventureCharacterView(name: spirit, walking: false).frame(width: 84, height: 62)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(12)
            }
            Text("Elevation widens the clear circle around you: 500 m per step. It never reveals spots elsewhere.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding()
    }
}
struct SettingsView:View {
    @EnvironmentObject var m:Model; @State private var manualStart=Days.day(Date())
    var body:some View { NavigationStack { Form {
        Section("Connections") { Button(m.healthEnabled ? "Refresh Apple Health data" : "Connect Apple Health") {Task{await m.connectHealth()}};if m.healthEnabled{Button("Stop importing and clear local Health data",role:.destructive){m.removeHealth()}.disabled(m.busy)};Button("Allow calendar access") {Task{await m.connectCalendar()}};if !m.calendarChoices.isEmpty {Picker("Training calendar",selection:Binding(get:{m.state.calendarID},set:{m.setCalendar($0)})){Text("None").tag("");ForEach(m.calendarChoices,id:\.calendarIdentifier){c in Text("\(c.title) · \(c.source.title)").tag(c.calendarIdentifier)}}};Button("Refresh all sources"){Task{await m.refresh()}}.disabled(m.busy);Button("Sync calendar (publish / pull)"){m.syncCalendar()}.disabled(m.busy || m.state.calendarID.isEmpty);Toggle("Automatically publish changes",isOn:$m.autoPublish).disabled(m.state.calendarID.isEmpty);Text(m.status).font(.footnote).foregroundStyle(.secondary) }
        Section("Usual session time") { DatePicker("Sessions start at",selection:Binding(get:{Days.time(m.today,hour:m.state.sessionHour,minute:m.state.sessionMinute)},set:{m.state.sessionHour=Calendar.current.component(.hour,from:$0);m.state.sessionMinute=Calendar.current.component(.minute,from:$0)}),displayedComponents:.hourAndMinute);Text("Calendar events for unedited sessions publish at this time every day. Sessions you move individually keep their own time.").font(.caption).foregroundStyle(.secondary) }
        Section("Starting training load") { Stepper("Initial time on feet: \(m.state.baseline) min/week",value:$m.state.baseline,in:40...600,step:10);Toggle("Use imported history for planning",isOn:$m.state.activityHistoryConfirmed).disabled(m.state.activities.isEmpty);Text("Compare the last four weeks with Suunto before enabling. Missing workouts can distort the training baseline. Future targets are estimates, not fitness clearance.").font(.caption) }
        Section("Recovery preferences — private") { Stepper("Rest days from period start: \(m.state.restDays)",value:$m.state.restDays,in:0...10);DatePicker("Add logged or expected start",selection:$manualStart,displayedComponents:.date);Button("Add rest block") {if !m.state.manualPeriods.contains(Days.day(manualStart)){m.state.manualPeriods.append(Days.day(manualStart))}};ForEach(m.state.manualPeriods,id:\.self){ d in Text(d.formatted(date:.abbreviated,time:.omitted)) }.onDelete{m.state.manualPeriods.remove(atOffsets:$0)};Text("HealthKit provides logged flow, not Apple's cycle forecasts. Expected dates are manual, optional, and never written to your calendar. The calendar shows only Rest.").font(.caption);Toggle("Pain / recovery hold",isOn:$m.state.painHold) }
        Section { DisclosureGroup("UTMB readiness") {
            Stepper("Target stone bank: \(m.state.targetStones)",value:$m.state.targetStones,in:1...30)
            Toggle("Low-carbon travel mobility boost",isOn:$m.state.mobilityBoost)
            Toggle("Ferritin checked",isOn:Binding(get:{m.state.ferritinChecked != nil},set:{m.state.ferritinChecked=$0 ? m.today : nil}))
            if m.state.ferritinChecked != nil { DatePicker("Ferritin check date",selection:Binding(get:{m.state.ferritinChecked ?? m.today},set:{m.state.ferritinChecked=Days.day($0)}),displayedComponents:.date) }
            Text("The planner prompts a ferritin check every six months during an ultra build and never prescribes iron, weight loss, or an energy deficit.").font(.caption).foregroundStyle(.secondary)
        } }
        Section("Cloud plan sync") { SyncSettings() }
        Section { DisclosureGroup("Privacy") { Text("Health activities and period starts stay on this device. If you set up cloud sync, plan fields (races, pauses, edits, baseline, recovery preferences) are stored in your own Cloudflare account, protected by your sync token. Calendar sync writes generic workout titles only, not menstrual data. This is a training aid, not medical advice.").font(.footnote) } }
    }.scrollDismissesKeyboard(.interactively).navigationTitle("Settings") } }
}

struct SyncSettings:View {
    @EnvironmentObject var m:Model; @State private var token=""; @FocusState private var tokenFocused:Bool
    var body:some View { VStack(alignment:.leading,spacing:10) {
        Text("Your plan can sync through a private server in your own Cloudflare account, so it can be viewed and adjusted outside this phone. Health activities stay on-device.").font(.footnote)
        SecureField(m.syncToken == nil ? "Sync token" : "Sync token (saved — enter to replace)",text:$token)
            .focused($tokenFocused).submitLabel(.done).onSubmit{tokenFocused=false}
            .toolbar{ToolbarItemGroup(placement:.keyboard){Spacer();Button("Done"){tokenFocused=false}}}
        HStack { Button("Save token") { tokenFocused=false; m.setSyncToken(token); token="" }.disabled(token.isEmpty)
               Button("Sync now") { tokenFocused=false; Task { await m.syncCloud() } }.disabled(m.syncToken == nil) }
        Text(m.syncStatus).font(.footnote).foregroundStyle(.secondary)
        if m.syncConflict { Button("Use cloud copy (discard this phone's unsynced edits)") { Task { await m.resolveConflict(useCloud:true) } }
                            Button("Overwrite cloud with this phone's plan",role:.destructive) { Task { await m.resolveConflict(useCloud:false) } } }
    } }
}

struct StoneEditor:View {
    @EnvironmentObject var m:Model; @Environment(\.dismiss) var dismiss
    @State private var name=""; @State private var date=Days.day(Date())
    @State private var category=UTMBCategory.k20; @State private var stones=1; @State private var isMajor=false
    var body:some View { NavigationStack { Form {
        TextField("Event name",text:$name)
        DatePicker("Finish date",selection:$date,displayedComponents:.date)
        Picker("UTMB category",selection:$category){ForEach(UTMBCategory.allCases){Text($0.rawValue).tag($0)}}
        Stepper("Stones earned: \(stones)",value:$stones,in:1...8)
        Toggle("Major event (double stones)",isOn:$isMajor)
        Text("Record stones actually earned by finishing a UTMB World Series race. The finish also gives a UTMB Index in its category, valid for 24 months.").font(.caption).foregroundStyle(.secondary)
    }.navigationTitle("Add stone record").toolbar {
        ToolbarItem(placement:.cancellationAction){Button("Cancel"){dismiss()}}
        ToolbarItem(placement:.confirmationAction){Button("Save"){m.state.stoneRecords.append(StoneRecord(eventName:name,date:Days.day(date),category:category,stones:stones,isMajor:isMajor));dismiss()}.disabled(name.isEmpty)}
    } } }
}

// DIAGNOSTIC STUB (temporary, PR42 bisect): replaces AdventureAssets/
// AdventureMoroOpaque to isolate the simulator compile failure.
enum AdventureAssets { static func image(_ name: String) -> UIImage? { nil } }
enum AdventureMoroOpaqueAssets { static func image(_ name: String) -> UIImage? { nil } }
struct AdventureAssetImage: View {
    let name: String
    var body: some View { Color.clear }
    func scaledToFit() -> some View { Color.clear }
    func scaledToFill() -> some View { Color.clear }
}
