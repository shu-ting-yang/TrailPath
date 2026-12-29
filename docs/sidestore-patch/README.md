# Patched SideStore build

Why: official SideStore sign-in broke after Apple's 25 Dec 2026 GrandSlam
change (-20970 / -29004 / 503). The fix is known but not yet in an official
release. This builds SideStore ourselves, in GitHub Actions only, from
pinned official source plus a tiny audited patch.

- Pinned upstream: SideStore/SideStore `a6cb0e7b5cbe8ab5feef2a357dc9a6bdd6ad5aa0`
  (SideSign submodule as pinned by upstream).
- Patch (`apply_patch.py`, one file: SideSign `Authentication.swift`):
  adds app-identity headers, normalises `<macOS;` to `<Mac OS X;` in client
  info, placeholder serial `C02000000000` when serial is empty/0.
  Nothing else: no new endpoints, no credential handling changes.
- The workflow publishes `SideStore-patched.ipa`, its SHA256, and the exact
  `SideStore-patch.diff` as a GitHub Release in this repo.

## One paste step (GitHub blocks Muse from editing workflow files)

Create `.github/workflows/sidestore-patched.yml` with the exact contents of
`docs/sidestore-patched.workflow.yml`, commit to `main`. That triggers the
build. Or run it later from Actions → Build patched SideStore → Run workflow.

## Install (plain English)

1. Download `SideStore-patched.ipa` from the Release.
2. Install it **over** your existing SideStore with iloader — do not delete
   SideStore first, so pairing file and data are preserved.
3. Open SideStore, connect WireGuard, sign in. If you still see -29004,
   retry a few times (Apple refuses most new identities), or set serial
   `C02000000000` in Settings → User Customizations → Client Configuration.
4. When the official fix ships (daily watch will tell you), switch back to
   official SideStore the same way: install over, never delete first.

Never install "fixed" IPAs from random websites. This one is built from
pinned official source; check the attached diff and SHA256.

Note: first workflow runs on 29 Dec 2026 failed to acquire a macOS runner (GitHub capacity), so the builds were retriggered. That failure was not a code error.
