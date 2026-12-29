#!/usr/bin/env python3
"""Minimal sign-in identity patch for SideSign (SideStore submodule).
Only changes GrandSlam authentication identity headers:
- adds X-Apple-Client-App-Name / X-Apple-I-Client-Bundle-Id (fixes -20970)
- normalises client info <macOS; -> <Mac OS X; (fixes 503)
- placeholder serial C02000000000 when serial empty/0 (helps -29004)
No credential handling, endpoints, or storage are changed.
"""
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
orig = s
# 1. serial fallback in client dictionary (cpd)
s = s.replace(
    '"X-Apple-I-SRL-NO": anisetteData.serialNumber,',
    '"X-Apple-I-SRL-NO": (anisetteData.serialNumber.isEmpty || anisetteData.serialNumber == "0") ? "C02000000000" : anisetteData.serialNumber,',
    1)
# 2. GrandSlam request headers
old = '''        let headers: [String: String] = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.clientInfo,
            "Accept": "*/*",
            "User-Agent": h.grandSlam.userAgent,
            "Connection": "close"
        ]'''
new = '''        let headers: [String: String] = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.clientInfo.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;"),
            "X-Apple-Client-App-Name": "SideStore",
            "X-Apple-I-Client-Bundle-Id": "com.SideStore.SideStore",
            "X-Apple-I-SRL-NO": (anisetteData.serialNumber.isEmpty || anisetteData.serialNumber == "0") ? "C02000000000" : anisetteData.serialNumber,
            "Accept": "*/*",
            "User-Agent": h.grandSlam.userAgent,
            "Connection": "close"
        ]'''
assert old in s, "GrandSlam headers block not found - upstream changed, re-audit patch"
s = s.replace(old, new, 1)
assert s != orig
p.write_text(s)
print("patch applied:", p)
