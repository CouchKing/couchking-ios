#!/bin/bash
T=$(ls dd/Build/Products/*.xctestrun | head -1)
exec xcodebuild test-without-building -xctestrun "$T" -destination "$(cat /tmp/ckqa/dest)" -resultBundlePath "/tmp/ckqa/res-$RANDOM.xcresult"
