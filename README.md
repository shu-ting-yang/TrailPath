# TrailPath — personal iPhone ultramarathon planner (v0.2 — Apple Health only)

Native SwiftUI prototype for iOS 17+, with a local, deterministic training engine. This is an Xcode source project, **not a signed or installed iOS app**. No accounts have been connected, no data has been imported, and no calendar has been changed. Swift planner logic was compiled and tested on Linux; Apple-framework code was syntax-parsed only. Build and test on a real iPhone before relying on synchronization.

## 1. Install on your iPhone

1. Extract this ZIP on a Mac with a recent Xcode installation; open `TrailPath.xcodeproj`.
2. Select the TrailPath target → Signing & Capabilities. Select your **personal** Apple Developer team (do not use an employer's signing account). Change the bundle identifier to a unique identifier if required. The target includes the HealthKit entitlement. Verify that the signing team and provisioning profile support HealthKit; Apple Developer Program membership may be needed. If you only want to test the planner without HealthKit, remove the entitlement/capability and don't connect Health.
3. Connect your iPhone, trust the computer, select the device as the Xcode run destination, and click Run. Enable Developer Mode if requested. Xcode manages signing; free-personal-team provisioning, where available, has short expiration and capability limits. No TestFlight/App Store deployment is included.
4. Open Settings in TrailPath and connect the services below. Test against a dedicated empty calendar, with a few non-sensitive test events, before enabling automatic publishing.

## 2. Connections

### Apple Health (only workout source; also logged periods)

1. Open Suunto on the iPhone, tap Profile → Settings → enable Save to Apple Health. Open Health → profile → Apps (under Privacy) → Suunto; allow workout, distance, energy and heart-rate categories that Suunto offers. Do a new test workout with the watch and open Suunto to let it sync.
2. In Apple Health, search for Workouts → Show All Data; verify the workout and its writer. Compare with Suunto and check the Fitness workout detail. Daily steps and calories do not prove workout sync. Historical workouts may not backfill; only records actually present in Health are accessible.
3. In TrailPath → Settings → Connect Apple Health, allow read access for workouts, menstrual flow, heart rate, walking/running distance, cycling distance, swimming distance and active energy. TrailPath queries the most recent 180 days on foreground or refresh. Health can return no data if access was denied. It reads no data directly from the watch or Suunto servers.
4. Progress shows actual writer, dates, duration, available distance, derived average pace for foot workouts, elevation gain if supplied in workout metadata, average HR if available in workout statistics, and energy if supplied. Distance, HR, elevation and calories can be missing; missing values are not filled with zero. No GPS track, HR zones, sleep, HRV, training stress or recovery scores are imported. HealthKit may label trail running simply as running and gym modes generically. No guaranteed automatic historical backfill.
5. Verify the last four weeks against Suunto before enabling history-based planning. The planner uses workout duration, not HR, elevation or calories, to estimate its starting load. Empty or failed workout queries disable history-based adaptation; a failed query retains cached workouts for reference. A nonempty result can still be incomplete. Duplicate detection prefers more complete overlapping records and is heuristic.
6. Record periods in Health; only logged menstrual flow/start information is imported, not predicted dates. Four rest days from each logged start are the default; manual expected starts remain optional. Disconnecting clears the local cache and disables Health reads; revoke access in Health itself if desired.

Suunto confirms the Health connection in its app listing, but no complete field-level export guarantee was found. User reports include missing workouts, sparse or incorrect HR and missing GPS. If a workout never reaches Health, TrailPath cannot retrieve it automatically. Optional external bridges can write to Health but are not required or integrated. See: https://apps.apple.com/gb/app/suunto/id1230327951 ; https://forum.suunto.com/topic/15510/training-don-t-show-up-in-apple-health-fitness-or-healthfit-third-party-app ; https://forum.suunto.com/topic/15382/ios-bug-with-race-2-apple-health-sync ; https://www.reddit.com/r/Suunto/comments/1tcsrs6/syncing_to_apple_health_incomplete_data/ ; https://www.reddit.com/r/Suunto/comments/1spqrpm/suunto_sync_with_apple_healthfitness/ .

### Google Calendar (two-way through iOS EventKit)

1. Create a **new, dedicated** Google calendar called `TrailPath Training` on Google Calendar's website (not the primary calendar). In iOS Settings → Apps → Calendar → Calendar Accounts, add Google and enable Calendars. Make sure the new calendar is visible in Apple's Calendar app. Google may require enabling the calendar's sync separately.
2. In TrailPath Settings tap Allow calendar access, grant full access, and select that dedicated writable calendar. The app won't touch other calendars or unmarked events. Full access is needed for reading back edits, not merely writing them.
3. Tap Sync calendar. It publishes a rolling 42-day window with stable per-date session markers. Edit a workout's date, title, or duration in Google Calendar. Once iOS has received the edit, open TrailPath or refresh. A moved regular workout retains its original session ID; an externally deleted published workout is treated as skipped. Edits to fixed race days are controlled by Goals, not Google Calendar. Moving or deleting markers, duplicating events, changing devices, and long moves outside the one-year lookup window may require manual cleanup. Calendar sync only manages events, not Google Tasks. Switching calendars leaves old events in the former calendar; remove them yourself if needed.
4. After verifying sync both directions, enable Automatically publish changes. The app refreshes on foreground and when you request it; EventKit changes trigger inbound refresh while running. iOS/Google may delay sync. There is no guaranteed 24/7 background polling, server, or push service. If a moved session conflicts with a protected event/rest day, the local plan suppresses the workout and shows a warning; move the calendar event yourself. Ordinary overlaps are shown as a conflict: do not stack sessions. A temporarily unavailable calendar can appear to have deleted an event, so verify any unexpected skips; Restore automatic plan to recover an override.

Only generic event title/date/time and an identifier are sent to the selected calendar. Menstrual start dates, symptoms, and reasons for rest are not published. Calendar event timing can reveal a pattern of rest. Sensitive local data is written to a protected file excluded from backup. Keep the iPhone locked and use a private calendar. No analytics or backend service.

## 3. Everyday workflow

- **Today:** one simple prescription, duration, effort and instructions; imported compatible workouts appear as logged. Optional manual completion and a pain/recovery hold. No need to retype distance or time.
- **Plan:** navigate weekly, adjust/skip a session, or add a travel/recovery block. A 7-day trip removes training during the trip, reduces load after return, and preserves race dates; it does not shift a fixed race or make you catch up. A moved session can produce an ordinary same-day overlap; choose one or move it again.
- **Goals:** add or modify dates for 50K, 100K, 100 miles, races and multi-day hikes; mark an event completed AND recovered only when appropriate. Higher-distance work is gated by previous-distance completion. A warning is not medical clearance. Race participation itself is never authorized by software.
- **Progress:** last seven days' time on feet, distance, known elevation gain, matching/marked workout count and imported history. Matches are broad, not proof of full adherence. Past prescriptions are recomputed from the current plan rather than historically frozen; completion rate is therefore indicative only. Missing elevation does not mean zero climbing.
- **Settings:** default 140 minutes/week on feet until real current baseline is established; edit this starting estimate or explicitly enable history-based planning. Four days of logged-cycle rest, manual anticipated starts, and an optional recovery hold. If there are too few active weeks, the planner uses a lower conservative estimate.

## 4. Training approach

Designed around a first marathon finish of 5:07, not a professional runner's mileage. Current fitness is unknown, so the default is a conservative placeholder. No fixed heart-rate zones inferred from incomplete data. RPE 2–4/10 and conversational effort on easy days; gentle strength, incline walking, stepper, downhill conditioning, pool/cycling, easy longer time on feet. Training every day is not required: rest is a valid daily prescription. The rule engine uses the recent four weeks of foot-based activity only after you confirm completeness, excludes scheduled major event dates from baseline estimation, applies a modest progression and every-fourth-week deload, and reduces load for travel, periods, tapers and recovery. It does not infer medical readiness from activity time.

Preloaded calendar:

| Dates | Training focus |
| --- | --- |
| Dec 2026 – 20 Mar 2027 | Gradual marathon-specific aerobic base, strength, long easy runs |
| 21 Mar – 3 Apr | Paris taper |
| 4 Apr | Paris Marathon |
| 5 – 18 Apr | Recovery; initially no running |
| 19 Apr – 8 May | Transition to trail and climbing, no crash build |
| 9 – 15 May | Eryri taper |
| 16 May | Eryri 25K |
| 17 – 23 May | Recovery |
| 24 May – 18 Aug | TMB preparation: hiking, hills, gradual descent exposure, durable legs |
| 19 – 25 Aug | Reduce training before TMB |
| 26 Aug – 6 Sep | TMB hike (12 days inclusive); no extra workouts |
| 7 – 16 Sep | Recovery, then gradual return |
| After 16 Sep | 50K foundation; add the actual 50K race date when ready |

Long-term suggestions, not confirmed bookings: first 50K after a stable build following TMB (spring 2028 is a conservative option); 100K after successful 50K and recovery, then 100 miles after successful 100K and recovery. Minimum build windows in the engine are 16, 20 and 24 weeks respectively, which may not be sufficient. Enter each date only when ready. The planner's volume is deliberately conservative and not a complete substitute for experienced coaching on technical mountain races or 100-mile preparation. At later stages add course-specific vertical, night practice, poles, gear, fueling, back-to-back endurance and real downhill exposure with guidance; the prototype does not automatically estimate race-specific vert from the race course.

If persistent knee pain, instability, worsening symptoms, severe fatigue, fainting, or repeated vomiting occur, stop the relevant training and obtain medical/physio advice before increasing load. A pain hold is a manual safety control, not a diagnosis. Do not train through a recovery hold or force missed workouts into a later week. Menstrual rest is a personal preference, not a universal prescription; don't rely on cycle predictions for medical decisions.

### Evidence used (not copied athlete plans)

- Cliff Pittman, **Coaching Molly Seidel: Translating Marathon Fitness to Ultramarathon** (Feb 2026), https://ultrarunning.com/featured/coaching-molly-seidel-translating-marathon-fitness-to-ultramarathon/ — optimize sustainable training load, durability and recovery. Seidel was 31 in her transition from marathon to ultra. Her elite training load is not suitable as a starting template here.
- Krissy Moehl, **Running Your First Ultra: Customizable Training Plans for Your First 50K to 100-Mile Race**, https://books.google.com/books/about/Running_Your_First_Ultra_Customizable_Tr.html?id=VJAoEAAAQBAJ — staged first-ultra framework. The proprietary schedules are not reproduced.
- CTS, **How Much Do You Need To Train For A 100-Mile Ultramarathon?**, https://trainright.com/how-much-do-you-need-to-train-for-a-100-mile-ultramarathon/ — sustainable hours, specific terrain, consistent long efforts, fueling.
- McNulty et al. (2020), systematic review and meta-analysis, https://pubmed.ncbi.nlm.nih.gov/32661839/ — individual symptom-based menstrual adaptations rather than universal phase rules.
- Paris date: https://agenda.parisjetaime.com/en/paris-marathon-avenue-champs-elysees-2027/ ; Eryri event schedule: https://snowdonia.utmb.world/races-runners/runner-info/event-schedule
- API documentation: https://developer.apple.com/documentation/healthkit/hkworkout ; https://developer.apple.com/documentation/healthkit/hkmetadatakeyelevationascended ; https://developer.apple.com/documentation/healthkit/hkcategorytypeidentifier/menstrualflow ; https://developer.apple.com/documentation/eventkit/accessing-the-event-store ; https://support.google.com/calendar/answer/99358

## 5. Validation and limitations

- `swiftc TrailPath/Plan.swift Tests/main.swift -o /tmp/trailpath-tests && /tmp/trailpath-tests` runs the 32 core checks. See Tests/test-results.txt. Run on Mac/Linux with Swift.
- Swift source syntax parsed and Info.plist checked. No iOS framework type-check, simulator run, or on-device HealthKit/EventKit permission test was possible in this environment. There may be build issues or integration edge cases. Verify with test events and workouts, particularly edits/deletions, DST/time zones, overlapping events, denied Health permissions and incomplete Health records.
- No real activity/period data is bundled. No invented 50K/100K/100M booking dates. Not a medical device or production release.

## Cloud plan sync

Optional private sync through a Cloudflare Worker + KV in the owner's account;
see `server/README.md`. The app works fully offline without it; first sync
uploads the phone's existing plan, later conflicts are never auto-overwritten.
