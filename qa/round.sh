#!/bin/bash
# round.sh <n>: fetch qa/cmds/$DEV/<n>.txt from the branch (waits up to 7 min), hand it to the running test, wait for it.
N=$1; [ -f /tmp/ckqa/cmd/end ] && exit 0
mkdir -p /tmp/ckqa/cmd /tmp/ckqa/out /tmp/ckqa/up; rm -rf /tmp/ckqa/up/*
get() { curl -sf -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github.raw' "https://api.github.com/repos/$GITHUB_REPOSITORY/contents/qa/cmds/$DEV/$1?ref=qa-apple&x=$RANDOM" -o "$2"; }
ok=no
for i in $(seq 1 ${WAITS:-100}); do get "$N.txt" /tmp/ckqa/cmd/next && { ok=yes; break; }; sleep 7; done
if [ $ok = no ] || grep -q '^end' /tmp/ckqa/cmd/next; then echo "no more commands"; touch /tmp/ckqa/cmd/end; exit 0; fi
if ! pgrep -f 'xcodebuild.*test-without-building' > /dev/null; then
  echo "starting the test runner"
  nohup bash qa/runner.sh >> /tmp/ckqa/runner.log 2>&1 &
fi
mv /tmp/ckqa/cmd/next "/tmp/ckqa/cmd/$N.txt"
D=""
for i in $(seq 1 300); do
  O=$(grep -ao 'CKQA OUT=.*' /tmp/ckqa/runner.log | tail -1 | cut -d= -f2-); O=${O:-/tmp/ckqa/out}
  [ -f "$O/$N/done" ] && { D=yes; break; }
  if [ $i -gt 60 ] && ! pgrep -f 'xcodebuild.*test-without-building' > /dev/null; then echo "runner died"; break; fi
  sleep 2
done
echo "done=$D out=$O"; cat "$O/$N/log.txt"
for f in "$O/$N"/*.png; do [ -f "$f" ] && sips -Z 1500 -s format jpeg -s formatOptions 70 "$f" --out "/tmp/ckqa/up/$(basename "$f" .png).jpg" > /dev/null; done
cp "$O/$N"/*.txt /tmp/ckqa/up/ 2>/dev/null
[ -z "$D" ] && { screencapture -x /tmp/ckqa/up/mac-screen.png; tail -c 30000 /tmp/ckqa/runner.log > /tmp/ckqa/up/runner-tail.txt; touch "$O/$N/done" 2>/dev/null; }
find ~/Library/Logs/DiagnosticReports /Library/Logs/DiagnosticReports -name '*ouch*' -newer /tmp/ckqa/crashmark 2>/dev/null | while read -r f; do cp "$f" /tmp/ckqa/up/; done
touch /tmp/ckqa/crashmark
echo ok > /tmp/ckqa/up/round.txt
exit 0
