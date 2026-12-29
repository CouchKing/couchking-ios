#!/bin/bash
set -o pipefail
mkdir -p /tmp/ckqa/cmd /tmp/ckqa/out; chmod -R 777 /tmp/ckqa; touch /tmp/ckqa/crashmark
NEW=$(ls -d /Applications/Xcode_2*.app 2>/dev/null | sort -V | tail -1); [ -n "$NEW" ] && sudo xcode-select -s "$NEW"; xcodebuild -version
which xcodegen || brew install xcodegen
xcodegen generate --spec qa.yml || exit 1
S=com.apple.CoreSimulator.SimDeviceType
case $DEV in
  iphone) SCH=QA-iOS; DT=$(xcrun simctl list devicetypes | grep -oE "$S.iPhone-[0-9]+" | sort -t- -k2 -n | tail -1); PLAT='generic/platform=iOS Simulator';;
  ipad) SCH=QA-iOS; DT=$(xcrun simctl list devicetypes | grep -oE "$S.iPad-Air-11[A-Za-z0-9-]*|$S.iPad-Pro-11[A-Za-z0-9-]*" | tail -1); PLAT='generic/platform=iOS Simulator';;
  tv) SCH=QA-tvOS; DT=$(xcrun simctl list devicetypes | grep -oE "$S.Apple-TV[A-Za-z0-9-]*" | grep -i 1080 | tail -1); [ -z "$DT" ] && DT=$(xcrun simctl list devicetypes | grep -oE "$S.Apple-TV[A-Za-z0-9-]*" | tail -1); PLAT='generic/platform=tvOS Simulator';;
  mac) SCH=QA-macOS; PLAT='platform=macOS,arch=arm64';;
esac
if [ $DEV != mac ]; then
  U=$(xcrun simctl create ckqa "$DT") || exit 1; echo "device $DT $U"; (xcrun simctl boot "$U"; xcrun simctl bootstatus "$U" -b) > /tmp/ckqa/boot.log 2>&1 &
  echo "id=$U" > /tmp/ckqa/dest; X=(CODE_SIGN_IDENTITY=-)
else
  echo 'platform=macOS,arch=arm64' > /tmp/ckqa/dest; X=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual AD_HOC_CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM=)
fi
xcodebuild -project CouchKing.xcodeproj -scheme $SCH -configuration Release -destination "$PLAT" -derivedDataPath dd ONLY_ACTIVE_ARCH=YES ARCHS=arm64 "${X[@]}" build-for-testing > build.log 2>&1
R=$?; grep -E "error:|BUILD (SUCC|FAIL)|TEST BUILD" build.log | sort -u | head -40; [ $R = 0 ] || { tail -40 build.log; exit 1; }
APP=$(find dd/Build/Products -name CouchKing.app -type d | head -1); ls "$APP"
bash .github/strip-static-frameworks.sh "$APP" - || echo "strip skipped"
wait; tail -2 /tmp/ckqa/boot.log 2>/dev/null; exit 0
