#!/usr/bin/env python3
"""Sign-in identity + auto-retry patch for SideStore/SideSign.

Apple's 25 Dec 2026 GrandSlam change refuses most new anisette
identities (-20970 / -29004 / -332000) before checking the password,
and -22410 when the X-Mme-Device-Id string's case differs between
provisioning and sign-in init.
This patch, auth-only:
1. SideSign Authentication.swift: app-identity headers + "capp" in cpd,
   placeholder serial C02000000000, <macOS; -> <Mac OS X; normalisation.
2. SideStore AnisetteConfigManager.swift: provision identities with a
   client-info Apple accepts (<Mac OS X;26.2.2;25C56>) and serial
   C02000000000, and force the device ID to the stored identifier in
   lowercase (Swift UUID strings are uppercase; provisioning uses
   lowercase, and a case mismatch is -22410). GrandSlam init also
   lowercases X-Mme-Device-Id, so both sides send the exact string.
3. SideStore SignInOperation.swift: on identity refusal, clear the
   stored identifier + adi blob, rotate to the next anisette server,
   provision a fresh identity and retry, up to 20 attempts, moving
   the progress bar each attempt so retrying is visible.
   -22410 is retryable like the other identity refusals. Stops
   immediately on wrong password, lockout/rate-limit, 2FA errors or
   cancellation. No new endpoints, no credential handling changes.
"""
import pathlib, sys

auth_path = pathlib.Path(sys.argv[1])
root = auth_path.parents[4]  # sidestore-src/
assert (root / "SideStore").is_dir(), f"unexpected layout: {root}"

def patch(path, pairs):
    s = path.read_text()
    orig = s
    for old, new in pairs:
        assert old in s, f"pattern not found in {path.name}: {old[:80]!r} - upstream changed, re-audit"
        s = s.replace(old, new, 1)
    assert s != orig
    path.write_text(s)
    print("patched:", path)

# 1. SideSign GrandSlam identity
patch(auth_path, [
    ('"X-Mme-Device-Id": anisetteData.deviceID,',
     '"X-Mme-Device-Id": anisetteData.deviceID.lowercased(),'),
    ('"X-Apple-I-SRL-NO": anisetteData.serialNumber,',
     '"X-Apple-I-SRL-NO": (anisetteData.serialNumber.isEmpty || anisetteData.serialNumber == "0") ? "C02000000000" : anisetteData.serialNumber,\n            "capp": "SideStore",'),
    ('''        let headers: [String: String] = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.clientInfo,
            "Accept": "*/*",
            "User-Agent": h.grandSlam.userAgent,
            "Connection": "close"
        ]''',
     '''        let headers: [String: String] = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.clientInfo.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;"),
            "X-Apple-Client-App-Name": "SideStore",
            "X-Apple-I-Client-Bundle-Id": "com.SideStore.SideStore",
            "X-Apple-I-SRL-NO": (anisetteData.serialNumber.isEmpty || anisetteData.serialNumber == "0") ? "C02000000000" : anisetteData.serialNumber,
            "Accept": "*/*",
            "User-Agent": h.grandSlam.userAgent,
            "Connection": "close"
        ]'''),
])

# 2. Provision with accepted client-info + serial
patch(root / "SideStore/Core/Anisette/AnisetteConfigManager.swift", [
    ('''        return AnisetteRequestHeaders().with {
            $0.clientInfo = config.clientInfo.isEmpty ? AppConstants.Anisette.defaultClientInfo : config.clientInfo''',
     '''        return AnisetteRequestHeaders().with {
            // Patched: Apple refuses identities provisioned with newer
            // client-info strings (-29004); 26.2.2 is accepted.
            $0.clientInfo = "<MacBookPro17,1> <Mac OS X;26.2.2;25C56> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"'''),
    ('''            if let serial = config.customSerialNumber, !serial.isEmpty { $0.serialNumber = serial }''',
     '''            $0.serialNumber = (config.customSerialNumber?.isEmpty == false) ? config.customSerialNumber! : "C02000000000"'''),
    # -22410: device ID must be the exact lowercase string provisioning used.
    ('''    public func makeRequestHeaders() -> AnisetteRequestHeaders {
        let config = loadConfig()''',
     '''    public func makeRequestHeaders() -> AnisetteRequestHeaders {
        let config = loadConfig()
        let patchedDeviceID = resolveDeviceIdentifier().uuidString.lowercased()'''),
    ('''            if let customDev = config.customDeviceID, !customDev.isEmpty { $0.deviceID = customDev }''',
     '''            $0.deviceID = patchedDeviceID'''),
    ('''        anisetteIdentifier = generated.uuidString''',
     '''        anisetteIdentifier = generated.uuidString.lowercased()'''),
])

# 3. Auto-retry with fresh identity on refusal
old_signin = '''    private func signIn(appleID: String, password: String) async throws -> (ALTAccount, ALTAppleAPISession) {
        self.appleIDEmailAddress = appleID
        
        let anisetteData = try await self.getAnisetteData()
        let handler = self.signInHandler
        
        let xcodeVersion = await AnisetteConfigManager.shared.resolvedXcodeVersion()

        let (account, session) = try await AuthManager.shared.signIn('''
new_signin = '''    private func signIn(appleID: String, password: String) async throws -> (ALTAccount, ALTAppleAPISession) {
        self.appleIDEmailAddress = appleID
        let handler = self.signInHandler
        let xcodeVersion = await AnisetteConfigManager.shared.resolvedXcodeVersion()

        // Patched: Apple refuses most new anisette identities since
        // 25 Dec 2026 (-20970/-29004/-332000/-22410) before checking the
        // password. Retry with a fresh identity, rotating servers.
        // Any other error (wrong password, lockout, 2FA, cancel)
        // stops immediately.
        var lastError: Error?
        for attempt in 1...20 {
            if self.isCancelled { throw OperationError.cancelled }
            self.setProgress(Int64(attempt))
            if attempt > 1 {
                AnisetteConfigManager.shared.anisetteIdentifier = nil
                AnisetteConfigManager.shared.anisetteAdiBlob = nil
                SideSign.AnisetteDataManager.shared.clearCache()
                let servers = await AnisetteServersManager.shared.getActiveServerURLs()
                if servers.count > 1,
                   let idx = servers.firstIndex(of: UserDefaults.standard.menuAnisetteURL) {
                    UserDefaults.standard.menuAnisetteURL = servers[(idx + 1) % servers.count]
                }
                debugLog("[SignInOperation] Identity refused; fresh identity attempt \\(attempt)/20")
            }
            do {
                let anisetteData = try await self.getAnisetteData()
                let (account, session) = try await AuthManager.shared.signIn('''
# The original body after AuthManager.shared.signIn(...) is reused;
# close the do/catch after its closing parenthesis.
old_tail = '''            verificationHandler: { request in
                try await handler.verificationCode(for: request)
            }
        )
        
        AuthManager.shared.adsid = session.dsid'''
new_tail = '''            verificationHandler: { request in
                try await handler.verificationCode(for: request)
            }
                )
                AuthManager.shared.adsid = session.dsid'''
old_return = '''        AuthManager.shared.currentAppleID = appleID
        AuthManager.shared.password = password
        
        return (account, session)
    }'''
new_return = '''                AuthManager.shared.currentAppleID = appleID
                AuthManager.shared.password = password
                return (account, session)
            } catch let error as ServerError {
                guard case .underlyingError(let code, _) = error,
                      [-20970, -29004, -332000, -22410].contains(code) else { throw error }
                lastError = error
            }
        }
        throw lastError ?? OperationError.cancelled
    }'''
patch(root / "SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift",
      [(old_signin, new_signin), (old_tail, new_tail), (old_return, new_return)])
print("all patches applied")

# 4. HealthKit on free teams: SideSign classifies HealthKit as
# paid-only, so free signing strips/blocks it ("missing
# com.apple.developer.healthkit entitlement"). Xcode personal teams
# CAN provision HealthKit, so allow it for free teams and map the
# entitlement to its App ID feature so Apple provisions it.
patch(root / "Dependencies/SideSign/Sources/Models/Entitlement.swift", [
    ("""    static let freeEntitlements: Set<Entitlement> = [
        .appGroups,""",
     """    static let freeEntitlements: Set<Entitlement> = [
        .healthKit,
        .appGroups,"""),
])
patch(root / "Dependencies/SideSign/Sources/Models/Feature.swift", [
    ("        case .inAppPurchase:                   self = .inAppPurchase",
     "        case .inAppPurchase:                   self = .inAppPurchase\n        case .healthKit:                       self = .healthKit"),
    ('    static let inAppPurchase: Feature                   = "inAppPurchase"',
     '    static let inAppPurchase: Feature                   = "inAppPurchase"\n    static let healthKit: Feature                       = "HK421J6T7P"'),
    ("""    static let freeFeatures: Set<Feature> = [
        .appGroups,""",
     """    static let freeFeatures: Set<Feature> = [
        .healthKit,
        .appGroups,"""),
])
print("healthkit free-team patch applied")
