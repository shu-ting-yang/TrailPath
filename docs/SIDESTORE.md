# TrailPath on your iPhone without Xcode (SideStore)

Plain-English guide. This is for fast testing for about one month. It is free.

## The idea in one minute

- Muse changes the code and merges it to `main` on GitHub.
- GitHub automatically builds the app file (`TrailPath.ipa`) and publishes it.
- SideStore on your iPhone signs the app with your free Apple ID and installs it.
- You tap **Update** in SideStore. No MacBook. No Xcode.
- Free Apple ID apps stop opening after **7 days**. A daily 3am Shortcut refreshes
  them, so you should never see the expiry.

## ⚠️ Important catch right now (29 Dec 2026)

SideStore sign-in is broken for many people since **25 December 2026**.
Apple changed its sign-in checks. You may see errors like `-20970`
("account information entered incorrectly", even with the right password),
`-29004`, `503`, or `-45063`. Fixes exist in code but were **not yet in an
official SideStore release** as of 28–29 Dec. Also, **LocalDevVPN was removed
from the App Store** in December; new setups use the free **WireGuard** app
instead (or LocalDevVPN if you already downloaded it before — do not delete it).

So: the pipeline below is ready, but the first sign-in may fail until SideStore
ships the fix. If it fails, wait a few days and try again, or use Xcode once
more in the meantime. Do **not** use random "fixed" SideStore downloads from
unknown sites — only official SideStore / iloader releases. Never type your
Apple ID password into a website.

Other catches:

- **3-app limit:** a free Apple ID allows 3 sideloaded apps. SideStore is 1,
  TrailPath is 1. One slot spare.
- **Wi-Fi needed for refresh**, plus the local VPN (WireGuard/LocalDevVPN).
  Your home Wi-Fi already blocks some addresses (workers.dev), so if refresh
  fails at home, try another Wi-Fi or a hotspot once to test.
- **Your data stays:** same bundle ID (`com.shuting.trailpath`), install over
  the old app, do not delete it first. The cloud-sync token is in the Keychain,
  which is tied to the signing team — you may need to paste the token once more
  after the first SideStore install.
- **Health check:** on first SideStore install, open TrailPath and confirm the
  Health permission prompt appears and workouts/period data load. The build
  embeds the HealthKit entitlement on purpose; if Health is empty, tell Muse.
- **Apple ID safety:** SideStore/iloader ask for your Apple ID to ask Apple for
  a free signing certificate. Use only official releases, keep 2FA on.

## One-time setup (about 20 minutes, MacBook needed once)

1. On the MacBook, download **iloader** from its official release page and open it.
2. On the iPhone, install **WireGuard** from the App Store (free).
   If you already have **LocalDevVPN**, keep it and use that instead.
3. Connect iPhone to MacBook with a cable. Unlock iPhone, tap **Trust**, enter passcode.
4. In iloader, sign in with your Apple ID, choose your iPhone,
   choose **Install SideStore** (latest official, 0.7.0 or newer — never 0.6.4).
5. In iloader, open **Manage Pairing File** and place the pairing file into SideStore.
6. On iPhone: **Settings → General → VPN & Device Management** → your Apple ID → **Trust**.
7. **Settings → Privacy & Security → Developer Mode → On** (phone restarts).
8. Open SideStore. Export the WireGuard config:
   **Settings → User Customizations → Export WireGuard Config**, save `SideStore.conf`,
   open it in WireGuard and turn that tunnel **On**.
   (With LocalDevVPN: just open it and tap Connect.)
   Also turn on **Enable EMProxy for WireGuard** in User Customizations if shown.
9. In SideStore, sign in with the same Apple ID.
   - If you see `503`, `-45063` or `-22441`: Settings → User Customizations →
     **On-Device Anisette OFF**; Settings → Anisette Servers → **SideStore (new)**,
     **Auto Rotation OFF**; Anisette Client Config → **Fetch** → **Save as Overrides**;
     **Reset adi.pb** (keep headers); force-close SideStore; sign in again.
   - If you see `-20970` or `-29004`: this is the 25 Dec Apple change.
     One reported workaround: Settings → User Customizations → Client
     Configuration → set serial number to `C02000000000`, save, retry.
     If it still fails, wait for the official fixed release.
10. Add the TrailPath source: SideStore → **Sources → +**, paste:
    `https://raw.githubusercontent.com/shu-ting-yang/TrailPath/main/altstore.json`
11. Install TrailPath from that source. Keep Wi-Fi and the local VPN on while installing.
12. Open TrailPath. Check Health permission, calendar, and cloud sync.
    Paste the sync token again if asked.

## Daily auto-refresh (set once)

1. Shortcuts app → **+** → name it **SideStore Auto Refresh**. Add actions:
   - **Set VPN** → Connect **WireGuard** (or LocalDevVPN)
   - **Wait** 5 seconds
   - **SideStore → Refresh All Apps** (turn off confirmation if offered)
   - **Wait** 60 seconds
   - **Set VPN** → Disconnect
2. Shortcuts → **Automation → + → Time of Day** → **03:00**, **Daily**,
   **Run Immediately**, notifications off → choose **SideStore Auto Refresh**.
3. Keep iPhone on Wi-Fi and charging overnight. Run the shortcut once by hand
   and check SideStore shows 7 days again.

## Updating TrailPath (the fast loop)

1. Tell Muse the change. Muse merges to `main`.
2. GitHub builds and publishes a new version (a few minutes).
3. On iPhone, Wi-Fi + local VPN on, open SideStore → TrailPath shows **Update** → tap it.
4. Open TrailPath and test.

## If apps expire

The icon stays, the app will not open, data is not lost.
Connect Wi-Fi + local VPN, open SideStore, tap **Refresh All**.
If SideStore itself expired, connect to the MacBook and reinstall SideStore
with iloader **over** the old one (do not delete), then refresh.

## For Muse / maintainers

- `scripts/build-ipa.sh` archives unsigned, sets version `1.0.<run>` / build
  `<run>`, ad-hoc signs with `TrailPath/TrailPath.entitlements` embedded,
  asserts `com.apple.developer.healthkit` is present, zips `Payload/` IPA.
- `scripts/make-altstore-source.py` writes `altstore.json` pointing at the
  GitHub Release asset `build-<run>/TrailPath.ipa`.
- `docs/release-ipa.workflow.yml` is the workflow Shuting pastes once to
  `.github/workflows/release-ipa.yml` (Muse cannot edit workflow files).
  It publishes the release and commits `altstore.json` with `[skip ci]`.
