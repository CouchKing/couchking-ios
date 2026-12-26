#!/usr/bin/env python3
"""
TestFlight lane, after make-signing.py: write each target's provisioning profile into
project.yml and regenerate the Xcode project.

Why here and not on the xcodebuild command line: a profile given on the command line applies
to EVERY target, and the app now carries an extension (the lock-screen live score) that is
signed with its own profile.

If the extension's profile could not be created (WIDGET_PROFILE_NAME empty), everything
between the LIVE-SCORE-WIDGET markers is removed, so the app is built and uploaded without
the extension exactly as it was before the extension existed.
"""
import os, re, subprocess, sys

app = os.environ.get("PROFILE_NAME") or ""
widget = os.environ.get("WIDGET_PROFILE_NAME") or ""
if not app:
    print("❌ PROFILE_NAME missing — make-signing.py must run first"); sys.exit(1)

spec = open("project.yml").read()
if "# CI-SIGN-APP" not in spec:
    print("❌ project.yml lost its CI-SIGN-APP marker"); sys.exit(1)

def profile(name):
    return 'PROVISIONING_PROFILE_SPECIFIER: "%s"' % name.replace('"', "")

spec = re.sub(r"# CI-SIGN-APP[^\n]*", lambda m: profile(app), spec)
if widget and "# CI-SIGN-WIDGET" in spec:
    spec = re.sub(r"# CI-SIGN-WIDGET[^\n]*", lambda m: profile(widget), spec)
    print("✅ signing: app + live-score extension")
else:
    spec, n = re.subn(r"[ \t]*# >>> LIVE-SCORE-WIDGET.*?# <<< LIVE-SCORE-WIDGET[^\n]*\n", "", spec, flags=re.S)
    widget = ""
    print("⚠️ building WITHOUT the live-score extension (%d block(s) removed)" % n)
open("project.yml", "w").write(spec)
with open(os.environ["GITHUB_ENV"], "a") as f:
    f.write("WIDGET_PROFILE_NAME=%s\n" % widget)
subprocess.run(["xcodegen", "generate"], check=True)
