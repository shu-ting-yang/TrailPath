# Patched SideStore build

Why: official SideStore sign-in broke after Apple's 25 Dec 2026 GrandSlam
change (-20970 / -29004 / -332000 / 503), even with correct credentials.
The fix is known but not yet in an official release. This builds SideStore
ourselves, in GitHub Actions only, from pinned official source plus a small
audited patch.

- Pinned upstream: SideStore/SideStore `a6cb0e7b5cbe8ab5feef2a357dc9a6bdd6ad5aa0`
  (SideSign submodule as pinned by upstream).
- Patch (`apply_patch.py`, three auth files):
  - SideSign `Authentication.swift`: app-identity headers, `capp` in the
    client dictionary, `<macOS;` normalised to `<Mac OS X;`, placeholder
    serial `C02000000000` when serial is empty/0.
  - `AnisetteConfigManager.swift`: provisioning uses client info
    `<MacBookPro17,1> <Mac OS X;26.2.2;25C56> ...` and serial
    `C02000000000`, so the identity is provisioned exactly as presented.
  - `SignInOperation.swift`: if Apple refuses the identity
    (-20970 / -29004 / -332000), clear identifier + adi blob, rotate to the
    next anisette server, provision a fresh identity and retry, up to 20
    attempts. Any other error — wrong password, lockout/rate limit, 2FA,
    cancellation — stops immediately.
  Nothing else: no new endpoints, no credential handling changes.
  The exact recipe is `apply_patch.py` in this folder; the release also
  attaches `SideStore-patch.diff` (SideSign part).
- The workflow publishes `SideStore-patched.ipa`, its SHA256, and the diff
  as a GitHub Release in this repo. Changing files under
  `docs/sidestore-patch/` on `main` triggers a new build.

## Install (plain English)

1. Download `SideStore-patched.ipa` from the newest Release.
2. Install it **over** your existing SideStore with iloader — do not delete
   SideStore first, so pairing file and data are preserved.
3. Open SideStore, Wi-Fi and WireGuard on, sign in once and wait. It may
   take a few minutes while it retries fresh identities by itself; keep the
   app open. Do not keep tapping sign-in manually.
4. When the official fix ships (daily watch will tell you), switch back to
   official SideStore the same way: install over, never delete first.

Never install "fixed" IPAs from random websites. This one is built from
pinned official source; check the attached diff and SHA256.

Build retriggered 29 Dec 2026 after runner-capacity cancellation.
