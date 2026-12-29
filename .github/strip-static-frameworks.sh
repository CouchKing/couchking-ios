#!/bin/bash
# The player engine (MPVKit) is made of STATIC libraries: its code is already inside the app's own
# binary. Xcode still copies an empty shell of each one into <app>/Frameworks, and Apple refuses the
# upload because of them ("Frameworks/gmp.framework/gmp is not properly signed", Dec 29, Apple TV).
# This takes out every shell that nothing in the app links to; anything really used stays.
#
#   strip-static-frameworks.sh <App.app> [signing identity, "-" for ad-hoc] [keychain]
# With an identity the app is signed again afterwards (its contents changed), same entitlements.
set -euo pipefail
APP="${1:?app path}"; IDENTITY="${2:-}"; KEYCHAIN="${3:-}"
[ -d "$APP" ] || { echo "no app at $APP"; exit 1; }
if [ -d "$APP/Contents" ]; then FW="$APP/Contents/Frameworks"; ROOT="$APP/Contents"; else FW="$APP/Frameworks"; ROOT="$APP"; fi
[ -d "$FW" ] || { echo "no Frameworks folder - nothing to do"; exit 0; }

# everything the app's own programs link to (app, extensions, loose dylibs)
LINKS=$(mktemp)
find "$ROOT" -type f \( -perm -100 -o -name '*.dylib' \) -print0 | while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O' || continue
  case "$f" in "$FW"/*.framework/*) SELF=$(echo "${f#"$FW"/}" | cut -d/ -f1) ;; *) SELF="" ;; esac
  otool -L "$f" 2>/dev/null | tail -n +2 | awk '{print $1}' | grep -E '\.framework/' | { if [ -n "$SELF" ]; then grep -v "/$SELF/" || true; else cat; fi; } || true
done > "$LINKS"

gone=0; kept=0
for f in "$FW"/*.framework; do
  [ -d "$f" ] || continue
  n=$(basename "$f")
  if grep -v '^/System/' "$LINKS" | grep -q "/$n/"; then echo "keeping $n (the app links to it)"; kept=$((kept + 1))
  else rm -rf "$f"; gone=$((gone + 1)); fi
done
rmdir "$FW" 2>/dev/null || true
echo "static shells taken out: $gone, kept: $kept"

if [ -n "$IDENTITY" ] && [ "$gone" -gt 0 ]; then
  ARGS=(--force --sign "$IDENTITY" --preserve-metadata=identifier,entitlements,flags)
  [ -n "$KEYCHAIN" ] && ARGS+=(--keychain "$KEYCHAIN")
  codesign "${ARGS[@]}" "$APP"
  codesign --verify --strict "$APP" && echo "signature OK"
fi
