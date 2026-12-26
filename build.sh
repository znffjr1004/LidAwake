#!/bin/sh
# 빌드 → 자체 검사 → /Applications/LidAwake.app 교체·실행. 아이콘은 make-icon.swift 가 만든 AppIcon.icns 를 담는다.
# 켜져 있으면 SIGTERM 으로 끝낸다 — 정상 종료와 달리 disablesleep 1 이 남아, 덮개가 닫혀 있어도 교체 중에 잠들지 않는다.
# 이어서 남은 시간만큼 URL 로 다시 켠다. 새 앱이 뜨지 않으면 이전 앱으로 되돌린다.
set -e
NAME=LidAwake; ID=local.roamer.LidAwake; SCHEME=lidawake; DEST=/Applications/$NAME.app
D="$(cd "$(dirname "$0")" && pwd)"
APP="$D/$NAME.app"; BIN="$APP/Contents/MacOS/$NAME"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$D/Info.plist" "$APP/Contents/"
[ -f "$D/AppIcon.icns" ] && cp "$D/AppIcon.icns" "$APP/Contents/Resources/"
xcrun swiftc -O -target arm64-apple-macos14.0 "$D/main.swift" -o "$BIN"
codesign -fs - "$APP"
"$BIN" --selftest; "$BIN" --check

PREV="$(mktemp -d)/$NAME.prev"   # .app 이 아닌 이름 — URL 이 이전 버전을 열지 않게
M=0
if pgrep -x $NAME >/dev/null; then
  E="$(defaults read $ID deadline 2>/dev/null || echo 0)"
  M=$(( (${E%.*} - $(date +%s) + 59) / 60 ))
  if [ "$M" -lt 0 ]; then M=0; fi
  pkill -TERM -x $NAME
  while pgrep -x $NAME >/dev/null; do sleep 0.1; done
fi
start() { if [ "$M" -gt 0 ]; then open -a "$DEST" "$SCHEME://on?minutes=$M"; else open "$DEST"; fi; }
if [ -d "$DEST" ] && ! mv "$DEST" "$PREV"; then start; exit 1; fi   # 옮기지 못하면 이전 앱을 다시 켠다
if ditto "$APP" "$DEST" && start && sleep 3 && pgrep -x $NAME >/dev/null; then
  rm -rf "$PREV"
  echo "installed: $DEST (이어서 켠 시간: ${M}분)"
else
  echo "새 앱이 실행되지 않아 이전 앱으로 되돌린다" >&2
  if [ -d "$PREV" ]; then rm -rf "$DEST"; mv "$PREV" "$DEST"; start; fi
  exit 1
fi
