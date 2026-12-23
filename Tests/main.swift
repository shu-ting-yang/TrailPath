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
print("\n\(n) checks passed.")
