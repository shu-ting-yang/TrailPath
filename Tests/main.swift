import Foundation
var n=0
func check(_ condition: @autoclosure () -> Bool, _ label:String) { if !condition(){ fatalError("FAIL: \(label)") }; n+=1; print("PASS: \(label)") }
let today=Days.date("2026-12-22")
var s=PlanState()
func session(_ key:String)->Session { Planner.session(Days.date(key),s,today:today) }
check(session("2027-04-04").title=="Paris Marathon","Paris fixed race date")
check(session("2027-03-27").phase=="Taper","Paris taper")
check(session("2027-04-05").sport == .rest,"Paris immediate rest")
check(session("2027-04-14").phase=="Post-event recovery","Paris recovery block")
check(session("2027-05-16").title=="Eryri 25K","Eryri fixed race date")
check(session("2027-05-09").phase=="Taper","Eryri taper")
check(session("2027-05-17").sport == .rest,"Eryri recovery")
check(session("2027-08-26").fixed && session("2027-09-06").fixed,"TMB first and last days")
check(session("2027-09-07").sport == .rest,"TMB recovery")
s.manualPeriods=[Days.date("2027-01-04")]
check((0..<4).allSatisfy{session(Days.key(Days.add(Days.date("2027-01-04"),$0))).sport == .rest},"four logged period rest days")
check(!Planner.period(s,Days.date("2027-01-08")),"no invented cycle forecast")
s.pauses=[Pause(start:Days.date("2027-01-11"),end:Days.date("2027-01-17"))]
check((0..<7).allSatisfy{session(Days.key(Days.add(Days.date("2027-01-11"),$0))).sport == .rest},"seven-day travel pause")
check(session("2027-01-19").phase=="Return after break","post-travel load reduction")
check(session("2027-04-04").fixed,"travel leaves race date intact")
s.manualPeriods=[];s.pauses=[]
let original=session("2027-01-05")
s.edits[original.id]=Edit(date:Days.time(Days.date("2027-01-06"),hour:18),title:"Moved run",minutes:25)
let rows=Planner.schedule(s,from:Days.date("2027-01-04"),days:7,today:today)
check(rows.contains{$0.title=="Moved run" && Days.key($0.date)=="2027-01-06" && $0.minutes==25},"manual date and duration override")
check(!rows.contains{$0.id==original.id && Days.key($0.date)=="2027-01-05"},"no duplicate at original date")
s.pauses=[Pause(start:Days.date("2027-01-06"),end:Days.date("2027-01-06"))]
check(!Planner.schedule(s,from:Days.date("2027-01-04"),days:7,today:today).contains{$0.title=="Moved run"},"protected recovery overrides moved session")
s.painHold=true; check(session("2027-02-02").sport == .rest,"pain hold")
s.painHold=false
let a=Activity(id:"health-1",start:today,minutes:45,km:6,elevation:nil,hr:nil,sport:.run,title:"Run",source:"Apple Health")
let b=Activity(id:"health-2",start:today.addingTimeInterval(30),minutes:46,km:6.1,elevation:120,hr:nil,sport:.trail,title:"Trail run",source:"Suunto")
let merged=Planner.merge([a,b]);check(merged.count==1 && merged.first?.source=="Suunto","deduplicate overlapping Health workouts, prefer more complete record")
let missing=Activity(id:"health-3",start:Days.add(today,-1),minutes:30,km:nil,elevation:nil,hr:nil,sport:.strength,title:"Strength",source:"Suunto")
check(missing.km==nil && missing.elevation==nil && missing.hr==nil,"missing fields stay unknown")
check(Planner.merge([a,a,missing]).count==2,"duplicate UUID removed; distinct workout retained")
let separate=Activity(id:"health-4",start:today.addingTimeInterval(3600),minutes:45,km:6,elevation:nil,hr:nil,sport:.run,title:"Run",source:"Suunto")
check(Planner.merge([a,separate]).count==2,"separate workouts are not collapsed")
let encodedMissing=try JSONEncoder().encode(missing)
check((try! JSONDecoder().decode(Activity.self,from:encodedMissing))==missing,"optional Health fields persist")
s.activities=[a];s.activityHistoryConfirmed=true;check(Planner.base(s,today:today)<=90,"insufficient history is conservative")
s.races.append(Race(name:"100 miles",kind:.ultra100M,start:Days.date("2027-12-01"),end:Days.date("2027-12-01")))
check(Planner.warnings(s,today:today).contains{$0.contains("complete and recover")},"prerequisite gate for 100 miles")
check(Planner.schedule(s,from:today,days:365,today:today).allSatisfy{$0.minutes>=0},"valid year-long plan")
let data=try JSONEncoder().encode(s);let decoded=try JSONDecoder().decode(PlanState.self,from:data);check(decoded.races==s.races && decoded.edits==s.edits,"local state round trip")
let restDay=Days.date("2026-12-28")
check(Days.key(Days.allDayEnd(restDay))=="2026-12-28" && Calendar.current.component(.hour,from:Days.allDayEnd(restDay))==23,"all-day event ends on its own day")
check(Days.allDaySpan(start:restDay,end:Days.allDayEnd(restDay))==1,"EventKit all-day end reads back as one day")
check(Days.allDaySpan(start:restDay,end:Days.add(restDay,1))==1,"Google exclusive all-day end reads back as one day")
check(Days.allDaySpan(start:restDay,end:Days.allDayEnd(Days.add(restDay,1)))==2 && Days.allDaySpan(start:restDay,end:Days.add(restDay,2))==2,"pre-fix two-day Rest event is detected under either convention")
let legacy=try JSONDecoder().decode(PublishedEvent.self,from:Data(#"{"date":0,"title":"Rest","minutes":0,"allDay":true}"#.utf8));check(legacy.days==nil,"published state saved before span tracking still decodes")

// Cloud sync payload
var cs=PlanState(); cs.baseline=200; cs.painHold=true; cs.calendarID="device-cal"; cs.activities=[a]; cs.periodStarts=[today]
let cloud=CloudPlan(cs)
var other=PlanState(); other.calendarID="other-cal"; other.activities=[missing]
let applied=cloud.applied(to:other)
check(applied.baseline==200 && applied.painHold,"cloud plan applies plan fields")
check(applied.calendarID=="other-cal" && applied.activities==[missing],"cloud plan preserves device-local fields")
let docData=try JSONEncoder().encode(SyncDocument(version:3,updatedAt:"2026-12-29T10:00:00Z",state:cloud))
check((try! JSONDecoder().decode(SyncDocument.self,from:docData)).state==cloud,"sync document round trip")
check(syncDecision(localVersion:0,dirty:false,remote:SyncDocument(version:0,updatedAt:nil,state:nil)) == .uploadFirst,"empty cloud uploads this phone first")
check(syncDecision(localVersion:2,dirty:false,remote:SyncDocument(version:3,updatedAt:nil,state:cloud)) == .download,"newer cloud downloads when local clean")
check(syncDecision(localVersion:2,dirty:true,remote:SyncDocument(version:3,updatedAt:nil,state:cloud)) == .conflict,"newer cloud plus local edits conflicts, never overwrites")
check(syncDecision(localVersion:2,dirty:true,remote:SyncDocument(version:2,updatedAt:nil,state:cloud)) == .push,"local edits push when cloud unchanged")
check(syncDecision(localVersion:2,dirty:false,remote:SyncDocument(version:2,updatedAt:nil,state:cloud)) == .inSync,"same version and clean is in sync")
// Half marathon tune-up (Cambridge 3 weeks before Paris)
check(RaceKind.half.taper==5 && RaceKind.half.recovery==5,"half marathon short taper and recovery")
var hs=PlanState(); hs.races=[Race(name:"Cambridge Half",kind:.half,start:Days.date("2027-03-14"),end:Days.date("2027-03-14")),Race(name:"Paris Marathon",kind:.marathon,start:Days.date("2027-04-04"),end:Days.date("2027-04-04"))]
func hsession(_ key:String)->Session { Planner.session(Days.date(key),hs,today:today) }
check(hsession("2027-03-14").title=="Cambridge Half","Cambridge Half fixed race date")
check(hsession("2027-03-10").phase=="Taper","Cambridge Half mini taper")
check(hsession("2027-03-15").sport == .rest && hsession("2027-03-16").sport == .rest,"two easy/rest days after half")
check(hsession("2027-03-20").phase != "Post-event recovery","no marathon-length recovery block after half")
check(hsession("2027-03-27").phase=="Taper","Paris taper follows half")
check(!Planner.warnings(hs,today:today).contains{$0.contains("Paris Marathon: only")},"tune-up half does not restart Paris build clock")
check((try! JSONDecoder().decode(RaceKind.self,from:Data("\"Half marathon\"".utf8))) == .half,"half marathon kind decodes")
check((try! JSONDecoder().decode(RaceKind.self,from:Data("\"Future kind\"".utf8))) == .marathon,"unknown future race kind decodes tolerantly")
// OCC training improvements
var occ=PlanState()
occ.races=[Race(name:"Eryri 25K",kind:.trail25,start:Days.date("2027-05-16"),end:Days.date("2027-05-16")),
           Race(name:"UTMB OCC",kind:.ultra50,start:Days.date("2028-08-26"),end:Days.date("2028-08-26"))]
occ.races[1].distanceKm=60; occ.races[1].elevationGain=3500; occ.races[1].elevationLoss=3500
occ.races[1].utmbCategory = .k50; occ.races[1].stonesAwarded=0
check((occ.races[1].kmEffort ?? 0)==95,"OCC km-effort is 95")
check(Planner.weeklyVertical(kind:.ultra50,race:occ.races[1],week:20,deload:false,taper:false,daysLeft:60)==2650,"OCC peak weekly vertical about 75% of race gain")
check(Planner.weeklyVertical(kind:.ultra50,race:nil,week:20,deload:false,taper:false,daysLeft:60)==3200,"generic 50K peak weekly vertical")
check(Planner.weeklyVertical(kind:.ultra50,race:nil,week:20,deload:true,taper:false,daysLeft:60)<3200,"deload reduces vertical budget")
check(Planner.fuelTarget(kind:.ultra50,week:0,minutes:120)==50,"fuelling starts at 50 g/h")
check(Planner.fuelTarget(kind:.ultra50,week:16,minutes:240)==90,"fuelling gut-trains to 90 g/h for OCC")
check(Planner.fuelTarget(kind:.marathon,week:20,minutes:180)==75,"marathon fuelling ceiling 75 g/h")
check(Planner.fuelTarget(kind:.ultra50,week:16,minutes:60)==nil,"short sessions carry no fuelling target")
func osession(_ key:String)->Session { Planner.session(Days.date(key),occ,today:today) }
// 2028-07-08 is a Saturday in the specific block; the following Sunday
// pattern depends on build week, so scan the final 12 weeks for the
// prescribed session types instead of pinning one date.
let specific=(0..<84).map{osession(Days.key(Days.add(Days.date("2028-06-03"),$0)))}
check(specific.contains{$0.title=="Back-to-back endurance"},"back-to-back long days prescribed in specific block")
check(specific.contains{$0.title=="Downhill technique"},"downhill/eccentric session prescribed")
check(specific.contains{$0.title=="Hill threshold"},"hill threshold quality session prescribed")
check(specific.contains{$0.title.hasPrefix("Strength A")},"heavy single-leg strength session A")
check(specific.contains{$0.title.hasPrefix("Strength B")},"second weekly strength session B")
check(specific.contains{($0.verticalGain ?? 0)>0 && ($0.verticalLoss ?? 0)>0},"sessions carry vertical gain and loss budgets")
check(specific.contains{($0.fuelGramsPerHour ?? 0)>=70},"long sessions carry fuelling targets")
// Friday cross-training only while swim/boxing access lasts
var paris=PlanState(); paris.races=[Race(name:"Paris Marathon",kind:.marathon,start:Days.date("2027-04-04"),end:Days.date("2027-04-04"))]
check(Planner.session(Days.date("2027-02-19"),paris,today:today).title=="Easy cross-training","Friday cross-training while access lasts")
check(Planner.session(Days.date("2027-03-05"),paris,today:today).title.hasPrefix("Strength B"),"Friday becomes second strength after access ends")
// Long-run guardrail with confirmed history
var guarded=PlanState(); guarded.activityHistoryConfirmed=true
guarded.activities=[Activity(id:"health-long",start:Days.date("2027-01-02"),minutes:100,km:15,elevation:100,hr:nil,sport:.run,title:"Run",source:"Apple Health")]
check(Planner.longRunCap(guarded,before:Days.date("2027-01-09"))==110,"long-run cap is 1.10x longest of last 30 days")
guarded.activityHistoryConfirmed=false
check(Planner.longRunCap(guarded,before:Days.date("2027-01-09"))==nil,"guardrail needs confirmed history")
// Stones / Index / lottery
var stones=PlanState()
stones.races=[Race(name:"UTMB OCC",kind:.ultra50,start:Days.date("2028-08-26"),end:Days.date("2028-08-26"))]
stones.races[0].stonesAwarded=0
stones.stoneRecords=[StoneRecord(eventName:"Eryri 25K",date:Days.date("2027-05-16"),category:.k20,stones:1),
                     StoneRecord(eventName:"Val d'Aran 50K",date:Days.date("2027-07-10"),category:.k50,stones:4,isMajor:true)]
check(Planner.bankedStones(stones)==5,"banked stones sum records")
check(Planner.freshStones(stones,at:Days.date("2028-08-26"))==5,"stones fresh within 24 months")
check(Planner.freshStones(stones,at:Days.date("2030-01-01"))==0,"freshness expires after 24 months, bank does not")
check(Planner.bankedStones(stones)==5,"bank persists after freshness expiry")
check(Planner.indexValid(stones,category:.k20,at:Days.date("2028-08-26")),"20K Index valid for OCC")
check(!Planner.indexValid(stones,category:.k100,at:Days.date("2028-08-26")),"no 100K Index without 100K finish")
check(Planner.warnings(stones,today:today).contains{$0.contains("Lottery bank")},"lottery bank warning below target")
check(Planner.warnings(stones,today:today).contains{$0.contains("ferritin")},"ferritin readiness prompt")
check(Planner.warnings(stones,today:today).contains{$0.contains("Fuelling gate")},"fuelling readiness gate, no deficit")
var noStones=PlanState(); noStones.races=stones.races
check(Planner.warnings(noStones,today:today).contains{$0.contains("no Running Stone")},"missing fresh stone warning")
check(Planner.warnings(noStones,today:today).contains{$0.contains("no valid 20K UTMB Index")},"missing Index warning")
// Tolerant decoding: old local state and old cloud document still load
let oldState=Data(#"{"races":[],"pauses":[],"periodStarts":[],"manualPeriods":[],"restDays":4,"baseline":140,"activityHistoryConfirmed":false,"anchor":0,"activities":[],"edits":{},"done":[],"calendarID":"","published":{},"painHold":false}"#.utf8)
let decodedOld=try JSONDecoder().decode(PlanState.self,from:oldState)
check(decodedOld.stoneRecords.isEmpty && decodedOld.targetStones==10,"old local state decodes with new-field defaults")
let oldCloud=Data(#"{"races":[],"pauses":[],"manualPeriods":[],"restDays":4,"baseline":140,"anchor":0,"edits":{},"done":[],"painHold":false}"#.utf8)
let decodedCloud=try JSONDecoder().decode(CloudPlan.self,from:oldCloud)
check(decodedCloud.stoneRecords==nil && decodedCloud.applied(to:stones).stoneRecords.count==2,"old cloud document preserves local stone records")
let newCloud=CloudPlan(stones)
let roundTrip=try JSONDecoder().decode(CloudPlan.self,from:JSONEncoder().encode(newCloud))
check(roundTrip.stoneRecords?.count==2 && roundTrip.targetStones==10,"new cloud fields round trip")

// Goal progress + pathway status
var gp=PlanState(); gp.anchor=Days.date("2027-01-04")
gp.races=[Race(name:"Paris Marathon",kind:.marathon,start:Days.date("2027-04-04"),end:Days.date("2027-04-04"))]
let mid=Planner.goalProgress(gp.races[0],gp,today:Days.date("2027-02-15"))
check(mid.fraction>0.3 && mid.fraction<0.6,"goal progress fraction is elapsed build share")
check(mid.phaseLabel=="Build" && mid.weeksRemaining==7,"goal progress phase and weeks remaining")
check(mid.sessionsSoFar>0 && mid.sessionsDone==0,"sessions so far counted, none done without logs")
gp.done=[Days.key(Days.date("2027-02-01"))]
check(Planner.goalProgress(gp.races[0],gp,today:Days.date("2027-02-15")).sessionsDone>=0,"done set does not break progress")
let taperP=Planner.goalProgress(gp.races[0],gp,today:Days.date("2027-03-30"))
check(taperP.phaseLabel=="Taper","taper phase near race")
var doneRace=gp; doneRace.races[0].completed=true
check(Planner.goalProgress(doneRace.races[0],doneRace,today:Days.date("2027-04-10")).fraction==1,"completed goal is full")
check(Planner.pathwayStatus(.ultra50,gp)=="Unscheduled","pathway unscheduled without ultra")
var planned=gp; planned.races.append(Race(name:"OCC",kind:.ultra50,start:Days.date("2028-08-26"),end:Days.date("2028-08-26")))
check(Planner.pathwayStatus(.ultra50,planned)=="Planned","pathway planned with OCC entered")
planned.races[1].completed=true
check(Planner.pathwayStatus(.ultra50,planned)=="Done","pathway done after completion")

// Usual session time: evening default, cloud-synced, edits keep their time
var evening=PlanState()
check(evening.sessionHour==18 && evening.sessionMinute==30,"usual session time defaults to 18:30")
let unedited=Planner.session(Days.date("2027-01-05"),evening,today:today)
let uneditedStart=Planner.sessionStart(unedited,evening)
check(Calendar.current.component(.hour,from:uneditedStart)==18 && Calendar.current.component(.minute,from:uneditedStart)==30,"unedited session publishes at 18:30")
evening.edits[unedited.id]=Edit(date:Days.time(Days.date("2027-01-05"),hour:7,minute:15),title:"Early once",minutes:30)
let editedRow=Planner.schedule(evening,from:Days.date("2027-01-04"),days:7,today:today).first{$0.id==unedited.id}!
let editedStart=Planner.sessionStart(editedRow,evening)
check(Calendar.current.component(.hour,from:editedStart)==7 && Calendar.current.component(.minute,from:editedStart)==15,"edited session keeps its own time")
var eveningCloudState=PlanState(); eveningCloudState.sessionHour=19; eveningCloudState.sessionMinute=45
let eveningCloud=CloudPlan(eveningCloudState)
check(eveningCloud.sessionHour==19 && eveningCloud.sessionMinute==45,"session time is in cloud payload")
var eveningOther=PlanState()
check(eveningCloud.applied(to:eveningOther).sessionHour==19 && eveningCloud.applied(to:eveningOther).sessionMinute==45,"cloud session time applies")
check(decodedCloud.sessionHour==nil && decodedCloud.applied(to:eveningCloudState).sessionHour==19,"old cloud document preserves local session time")
check(decodedOld.sessionHour==18 && decodedOld.sessionMinute==30,"old local state defaults to 18:30")
let restRow=Planner.session(Days.date("2026-12-28"),PlanState(),today:today)
check(Planner.sessionStart(restRow,PlanState())==Days.day(restRow.date),"all-day rest stays all-day")


// Adventure: 2 rules only — foot km moves the wolf, strength clears fog.
check(AdventureRoute.all.count==8 && AdventureRoute.all.allSatisfy{$0.distanceKm>200},"adventure routes are 8 real routes over 200 km")
check(AdventureRoute.all.allSatisfy{$0.checkpoints.count>=6 && $0.checkpoints.first?.km==0 && $0.checkpoints.last?.km==$0.distanceKm},"checkpoints span each route")
check(AdventureRoute.all.allSatisfy{zip($0.checkpoints,$0.checkpoints.dropFirst()).allSatisfy{$0.km<$1.km}},"checkpoint km increases along each route")
check(AdventureRoute.named("inca-trail").id=="coast-to-coast","removed route migrates to Coast to Coast")
check(AdventureRoute.named("camino").distanceKm==770,"camino kept at about 770 km")
let advRoute=AdventureRoute.named("coast-to-coast")
var advState=PlanState()
let advActs=[
 Activity(id:"health-1",start:Days.date("2027-01-05"),minutes:60,km:10,elevation:nil,hr:nil,sport:.run,title:"Run",source:"test"),
 Activity(id:"health-2",start:Days.date("2027-01-06"),minutes:45,km:nil,elevation:nil,hr:nil,sport:.strength,title:"Strength",source:"test"),
 Activity(id:"health-3",start:Days.date("2026-12-01"),minutes:60,km:99,elevation:nil,hr:nil,sport:.run,title:"Old",source:"test"),
 Activity(id:"health-4",start:Days.date("2027-01-07"),minutes:30,km:5,elevation:nil,hr:nil,sport:.hike,title:"Hike",source:"test"),
 Activity(id:"health-5",start:Days.date("2027-01-08"),minutes:30,km:nil,elevation:nil,hr:nil,sport:.cross,title:"Swim",source:"test")]
let adv=Adventure.progress(route:advRoute,activities:advActs,done:[],state:advState,since:Days.date("2027-01-01"),today:Days.date("2027-01-10"))
check(adv.kmDone==15,"adventure counts foot km since start only")
check(adv.strengthSessions==1,"only strength clears fog, cross-training does not")
check(adv.revealedKm==24,"fog clears up to but never beyond the next checkpoint")
check(adv.unlockedCount==0,"start checkpoint is not a collected postcard at 15 km")
let advNoStrength=Adventure.progress(route:advRoute,activities:[advActs[0]],done:[],state:advState,since:Days.date("2027-01-01"),today:Days.date("2027-01-10"))
check(advNoStrength.revealedKm==10,"no strength means fog right ahead of the wolf")
let advMany=Adventure.progress(route:AdventureRoute.named("larapinta"),activities:(0..<20).map{Activity(id:"s\($0)",start:Days.add(Days.date("2026-12-01"),$0),minutes:30,km:nil,elevation:nil,hr:nil,sport:.strength,title:"S",source:"test")},done:[],state:advState,since:Days.date("2026-11-01"),today:Days.date("2027-01-10"))
check(advMany.revealedKm==25,"extra strength banks: reveal caps at next checkpoint")
let advBanked=Adventure.progress(route:AdventureRoute.named("larapinta"),activities:[Activity(id:"r1",start:Days.date("2027-01-05"),minutes:300,km:30,elevation:nil,hr:nil,sport:.run,title:"Run",source:"test")]+(0..<20).map{Activity(id:"s\($0)",start:Days.add(Days.date("2026-12-01"),$0),minutes:30,km:nil,elevation:nil,hr:nil,sport:.strength,title:"S",source:"test")},done:[],state:advState,since:Days.date("2026-11-01"),today:Days.date("2027-01-10"))
check(advBanked.revealedKm==65,"banked strength reveals the following checkpoint after passing one")
let advRest=Adventure.progress(route:advRoute,activities:advActs,done:[],state:advState,since:Days.date("2027-01-01"),today:Days.date("2027-03-01"))
check(advRest.kmDone==adv.kmDone && advRest.revealedKm==adv.revealedKm,"resting loses no adventure progress")
let advFinish=Adventure.progress(route:advRoute,activities:[Activity(id:"health-9",start:Days.date("2027-01-05"),minutes:900,km:299,elevation:nil,hr:nil,sport:.trail,title:"Long",source:"test"),Activity(id:"health-10",start:Days.date("2027-01-06"),minutes:60,km:20,elevation:nil,hr:nil,sport:.run,title:"Run",source:"test")],done:[],state:advState,since:Days.date("2027-01-01"),today:Days.date("2027-01-10"))
check(advFinish.finished && advFinish.fraction==1 && advFinish.unlockedCount==advRoute.checkpoints.count-1,"route finishes and unlocks every checkpoint after the start")
let advStart=Adventure.position(route:advRoute,km:-5)
let advEnd=Adventure.position(route:advRoute,km:9999)
check(advStart.lat==54.49 && advEnd.lon == -0.53,"wolf position clamps to route ends")
let advMid=Adventure.position(route:advRoute,km:12)
check(advMid.lat>54.49 && advMid.lat<54.53 && advMid.lon > -3.59 && advMid.lon < -3.43,"wolf position interpolates between checkpoints")

// Adventure team: partner aggregate totals sum into one team progress.
check(Adventure.teamIcons==["moro","san","ashitaka","yakul","catbus","noface","jiji","penguin"],"approved characters only, penguin included, no Shishigami")
check(Adventure.validCharacter("wolf")=="moro" && Adventure.validCharacter("shishigami")=="moro" && Adventure.validCharacter("penguin")=="penguin","character validation migrates wolf, rejects unapproved")
let mimic=AdventurePartnerTotals(km:20,strength:2,elevation:1200,character:"penguin")
let team=Adventure.teamProgress(route:advRoute,mine:adv,partner:mimic)
check(team.kmDone==35,"team km is my km plus partner aggregate km")
check(team.strengthSessions==3,"team strength sums")
check(team.revealedKm==62,"team fog still caps at next checkpoint (Grasmere 62)")
check(team.viewpoints==2 && team.elevationGain==1200 && team.visibilityRadius==Adventure.baseVisibilityRadius+2*Adventure.visibilityPerViewpoint,"partner elevation widens current-position visibility at 500 m each")
check(team.unlockedCount==1,"team km unlocks Ennerdale Bridge checkpoint")
let teamCap=Adventure.teamProgress(route:advRoute,mine:adv,partner:AdventurePartnerTotals(km:9999,strength:99,elevation:99999))
check(teamCap.kmDone==advRoute.distanceKm && teamCap.finished && teamCap.fraction==1,"team km caps at route distance")
check(teamCap.unlockedCount==advRoute.checkpoints.count-1,"all checkpoints after the start unlocked")
let clampedPartner=AdventurePartnerTotals(km:-10,strength:-2,elevation:-5,character:"shishigami")
check(clampedPartner.km==0 && clampedPartner.strength==0 && clampedPartner.elevation==0 && clampedPartner.character=="penguin","partner totals clamp negatives and unapproved character")
let partnerJSON=String(decoding:try JSONEncoder().encode(mimic),as:UTF8.self)
check(partnerJSON.contains("\"km\"") && partnerJSON.contains("\"strength\"") && partnerJSON.contains("\"elevation\"") && partnerJSON.contains("\"character\""),"partner payload carries aggregate totals and character")
check(!partnerJSON.lowercased().contains("lat") && !partnerJSON.lowercased().contains("lon") && !partnerJSON.lowercased().contains("date") && !partnerJSON.lowercased().contains("hr") && !partnerJSON.lowercased().contains("health"),"partner payload has no GPS, dates or health fields")
let decodedPartner=try JSONDecoder().decode(AdventurePartnerTotals.self,from:Data(#"{"km":12.5}"#.utf8))
check(decodedPartner.km==12.5 && decodedPartner.strength==0 && decodedPartner.character=="penguin","partial partner payload decodes with defaults")
let soloTeam=Adventure.teamProgress(route:advRoute,mine:adv,partner:AdventurePartnerTotals())
check(soloTeam.kmDone==adv.kmDone && soloTeam.revealedKm==adv.revealedKm && soloTeam.strengthSessions==adv.strengthSessions,"zero partner leaves solo progress unchanged")

// Adventure simulation audit 2026-12-31 fixes.
let auditWindowStart=Days.time(Days.date("2027-01-01"),hour:12)
let auditUntil=Days.date("2027-01-10")
func auditTotals(_ acts:[Activity])->AdventureTotals{Adventure.totals(activities:acts,done:[],state:advState,windowStart:auditWindowStart,doneFromDay:Days.date("2027-01-01"),until:auditUntil,today:Days.date("2027-01-10"))}
let dupRun=Activity(id:"dup-a",start:Days.time(Days.date("2027-01-05"),hour:18),minutes:60,km:10,elevation:600,hr:nil,sport:.run,title:"Run",source:"watch")
let dupRun2=Activity(id:"dup-b",start:Days.time(Days.date("2027-01-05"),hour:18),minutes:60,km:10,elevation:590,hr:nil,sport:.run,title:"Run",source:"phone")
check(auditTotals([dupRun,dupRun2]).km==10 && auditTotals([dupRun,dupRun2]).elevation==600,"duplicate Health workouts with different IDs count once")
var editedRun=dupRun; editedRun.km=4; editedRun.elevation=100
check(auditTotals([editedRun]).km==4 && auditTotals([]).km==0,"edited/deleted activities subtract on recompute")
let historical=Activity(id:"hist",start:Days.date("2026-12-20"),minutes:60,km:50,elevation:nil,hr:nil,sport:.run,title:"Old import",source:"test")
let future=Activity(id:"fut",start:Days.date("2027-02-01"),minutes:60,km:50,elevation:nil,hr:nil,sport:.run,title:"Future",source:"test")
check(auditTotals([historical,future,dupRun]).km==10,"historical and future activities outside the route window never count")
let footGym=Activity(id:"fg",start:Days.time(Days.date("2027-01-06"),hour:18),minutes:30,km:5,elevation:nil,hr:nil,sport:.run,title:"Gym run",source:"test")
let crossGym=Activity(id:"cg",start:Days.time(Days.date("2027-01-07"),hour:18),minutes:30,km:nil,elevation:nil,hr:nil,sport:.cross,title:"Gym weights",source:"test")
let crossSwim=Activity(id:"cs",start:Days.time(Days.date("2027-01-08"),hour:18),minutes:30,km:nil,elevation:nil,hr:nil,sport:.cross,title:"Swim",source:"test")
let gymTotals=auditTotals([footGym,crossGym,crossSwim])
check(gymTotals.km==5 && gymTotals.strength==1,"foot titled gym is km only; cross-training gym counts strength, swim does not")
let edge=Activity(id:"edge",start:Days.time(Days.date("2027-01-05"),hour:6),minutes:2000,km:300,elevation:10000,hr:nil,sport:.trail,title:"Edge",source:"test")
let overEdge=Activity(id:"over",start:Days.time(Days.date("2027-01-06"),hour:6),minutes:2000,km:301,elevation:10001,hr:nil,sport:.trail,title:"Over",source:"test")
check(auditTotals([edge]).km==300 && auditTotals([edge]).elevation==10000 && auditTotals([overEdge]).km==0,"exact edge 300 km / 10000 m counts, beyond is rejected")
let zeroProgress=Adventure.progress(route:advRoute,counter:AdventureRouteCounter())
check(zeroProgress.unlockedCount==0 && zeroProgress.kmDone==0,"zero progress collects no postcard at the start checkpoint")
var viewpointCounter=AdventureRouteCounter(); viewpointCounter.elevation=1000
let viewpointProgress=Adventure.progress(route:advRoute,counter:viewpointCounter)
check(viewpointProgress.viewpoints==2 && viewpointProgress.visibilityRadius==76,"1000 m elevation widens the clear radius around the team to 76")
check(viewpointProgress.kmDone==0 && viewpointProgress.revealedKm==0 && viewpointProgress.unlockedCount==0,"elevation alone moves nothing, reveals no corridor and collects no postcard elsewhere")
check(Adventure.visibilityRadius(elevation:0)==Adventure.baseVisibilityRadius && Adventure.visibilityRadius(elevation:499)==Adventure.baseVisibilityRadius && Adventure.visibilityRadius(elevation:500)==Adventure.baseVisibilityRadius+Adventure.visibilityPerViewpoint,"visibility radius steps only at each full 500 m")
check(Adventure.visibilityRadius(elevation:100000)==Adventure.maxVisibilityRadius,"visibility radius caps so one spot never clears the whole map")
let legacyCounter=try JSONDecoder().decode(AdventureRouteCounter.self,from:Data(#"{"km":42,"strength":3,"elevation":900,"partnerKm":7,"seenActivities":["a","b"],"seenStrengthDays":["2027-01-01"],"started":true}"#.utf8))
check(legacyCounter.km==42 && legacyCounter.partnerKm==7 && legacyCounter.started && !legacyCounter.versioned,"legacy counter with seen-ID lists still decodes")
let counterJSON=String(decoding:try JSONEncoder().encode(legacyCounter),as:UTF8.self)
check(!counterJSON.contains("seenActivities") && !counterJSON.contains("seenStrengthDays"),"persisted counter storage is bounded, no seen-ID lists")
check(Adventure.clampedPartner(AdventurePartnerTotals(km:2000,strength:999,elevation:99999),route:advRoute).km==advRoute.distanceKm,"partner km clamps to the route distance")

print("\n\(n) checks passed.")
