# TrailPath — personal iPhone ultramarathon planner

Native SwiftUI app for iOS 17+, Shuting's private planner on the road from
marathon to UTMB OCC and eventually UTMB. A local, deterministic training
engine generates the plan; Apple Health supplies workout and logged-period
history; EventKit two-way sync publishes a rolling 42-day window to a
dedicated calendar; and an optional private cloud sync (Cloudflare Pages +
Workers KV, in the owner's own account) keeps the plan fields shared between
the phone and other tools. Health activities and period starts never leave
the phone. Calendar events carry generic titles and a `TrailPath-ID` marker
only — never the reason for a rest day.

Current fixed events: Cambridge Half Marathon 14 March 2027 (controlled
tune-up), Paris Marathon 4 April 2027, Eryri 25K 16 May 2027, Tour du Mont
Blanc hike 26 August – 6 September 2027. Long-term direction: a ~50K trail
race such as UTMB OCC within 1–2 years, then UTMB 170K. Research behind the
training model (vertical/descent budgets, back-to-back long days, downhill
and eccentric work, fuelling and gut training, twice-weekly heavy
single-leg strength, Running Stones / UTMB Index lottery planning, readiness
gates and low-energy-availability guardrails) is summarised in the app's
Goals tab; parameters live in `TrailPath/Plan.swift`.

## Install on your iPhone

1. On a Mac with recent Xcode, open `TrailPath.xcodeproj`.
2. Select the TrailPath target → Signing & Capabilities and choose your
   personal Apple Developer team. The bundle identifier is
   `com.shuting.trailpath`; the target includes the HealthKit entitlement.
3. Connect the iPhone, select it as the run destination, and press Run.
   Free personal-team installs expire after 7 days; a paid Apple Developer
   Program membership enables longer-lived installs and TestFlight.
4. In TrailPath Settings, connect Apple Health and a dedicated writable
   training calendar, then test sync before enabling automatic publishing.

Code updates always need this Xcode step (or TestFlight). Plan/data updates
do not: they travel through cloud sync.

## Connections

### Apple Health

TrailPath reads workouts (last 180 days) and logged menstrual flow from
Apple Health. It never reads cycle forecasts, GPS tracks, sleep, or HRV.
Workouts written by Suunto or another app appear if that app saves them to
Health; missing distance/elevation/HR fields stay unknown rather than zero,
and duplicate records of the same workout are de-duplicated. HealthKit
returns an empty result both when nothing matches and when read access is
denied, so the app keeps a previous import rather than erasing it. Verify
the last four weeks against the source before enabling history-based
planning. Disconnecting clears the local Health cache; revoke access itself
in the Health app.

### Calendar (two-way through EventKit)

Select a dedicated writable calendar (it may be a Google calendar synced to
iOS). TrailPath publishes the next 42 days with stable per-date markers.
Editing a published workout's date, title, or duration in the calendar is
imported back as a manual edit; deleting one is treated as a skip. Fixed
event days are controlled from Goals, not the calendar. All-day Rest events
end at 23:59:59 on their own day (EventKit's convention), so they occupy
exactly one day in Google Calendar too. If a moved session collides with a
protected event or recovery day, the workout is suppressed and a warning
shown — sessions are never stacked, and missed training is never repaid.

### Cloud plan sync

Optional. The plan fields (races, pauses, manual rest blocks, baseline,
edits, completion, recovery hold, stone/lottery data) sync through
`https://trailpath-sync.pages.dev/state` — a small server in the owner's
Cloudflare account, protected by a `SYNC_TOKEN` secret the owner set there
and entered once in the app (stored in the iOS Keychain). The workers.dev
address remains as a fallback server; note the owner's home Wi-Fi blocks
workers.dev, which is why pages.dev is primary. Sync is version-checked:
first sync uploads the phone's plan, later conflicts ask instead of
overwriting, and the local copy always works offline. Server source and
setup notes are in `server/`.

## Everyday workflow

- **Today:** the day's prescription with duration, vertical and fuelling
  targets where relevant, matched logged activity, manual completion, and a
  pain/recovery hold.
- **Plan:** weekly view with planned time on feet and vertical totals;
  adjust or skip a session, or add a travel/recovery block (workouts inside
  are removed, the following week is reduced, nothing is caught up).
- **Goals:** events with race-demand data (distance, climb/descent, UTMB
  category and stones), the long-term pathway, Running Stones / Index /
  lottery readiness, and readiness checks.
- **Progress:** last seven days from imported workouts only; missing fields
  are reported as missing, not zero.
- **Settings:** connections, starting training load, private recovery
  preferences (default four rest days from a logged period start), cloud
  sync token, and readiness inputs such as the last ferritin check.

## Training approach

Easy aerobic volume by minutes, gradual progression with every fourth week
deloaded, taper and post-event recovery scaled by race kind (a tune-up half
marathon gets a 5-day mini taper and short recovery, not marathon
treatment). Trail builds add weekly vertical gain/descent budgets,
power-hiking and downhill/eccentric sessions, back-to-back long days in
specific blocks, fuelling targets that progress toward race intake, and two
heavy single-leg-focused strength sessions per week at the office gym —
always subordinate to physio advice, with pain and symptom gates. A long
run is capped near 1.10× the longest completed run of the previous 30 days
when confirmed history exists. The planner never prescribes weight loss or
an energy deficit; it prompts fuelling adequacy, protein and carbohydrate
targets, ferritin checks, and medical review if cycles become irregular or
absent, illness/injury recurs, or bone-stress pain appears. It is a training
aid, not medical advice or race clearance.

## Development

- Planner logic is Foundation-only in `TrailPath/Plan.swift` so it can be
  tested without iOS frameworks:
  `swiftc TrailPath/Plan.swift Tests/main.swift -o /tmp/trailpath-tests && /tmp/trailpath-tests`
- The same checks also exist as a real Xcode unit-test target
  (`TrailPathTests`, compiling `Plan.swift` directly); run them with
  Product → Test in Xcode, or `xcodebuild test -project TrailPath.xcodeproj
  -scheme TrailPath -destination 'platform=iOS Simulator,name=iPhone 16'`.
- GitHub Actions CI (`.github/workflows/ci.yml`) runs the planner tests and
  an unsigned iOS Simulator build on every push to `main` and every pull
  request. Note: Muse's GitHub App cannot edit workflow files; workflow
  changes must be pasted/committed by the owner. To also run the Xcode test
  target in CI, add a step to the `app-build` job (or a third job) running
  the `xcodebuild test` command above with `CODE_SIGNING_ALLOWED=NO`.
- New plan fields must decode tolerantly: old local state and old cloud
  documents must still load, and an older installed app must ignore unknown
  cloud fields rather than failing sync.
