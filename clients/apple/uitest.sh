#!/bin/sh
# Runs the iOS UI tests against a throwaway server. Screenshots land in the folder it prints.
set -e
here=$(cd "$(dirname "$0")" && pwd)
bin="$here/../../daybook"
sim="${SIM:-iPhone 17 Pro Max}"
id=$(xcrun simctl list devices available | grep -F "    $sim (" | grep -oE '[0-9A-F-]{36}' | tail -1)
work=$(mktemp -d)
day=$(date +%Y-%m-%d)
dir="$work/notes/daily/$(date +%Y)/$day"
mkdir -p "$dir" "$work/notes/book" "$work/shots"
printf '# plans\n\n- [ ] call mum\n- [x] buy film\n- a bullet\n\nsome **bold** text\n' > "$dir/note.md"
printf -- '- 09:12 summarised 14 mails\n- [ ] check the inbox\n' > "$dir/hermes.md"
printf '# kickstarter\n\nnotes about the campaign\n' > "$work/notes/book/kickstarter.md"
{ printf '# series\n\n'; i=1; while [ $i -le 40 ]; do printf -- '- show number %s\n  - a remark about it\n' $i; i=$((i+1)); done; } > "$work/notes/book/series.md"
{ printf '# middling\n'; i=1; while [ $i -le 11 ]; do printf -- '- show number %s\n  - a remark about it\n' $i; i=$((i+1)); done; } > "$work/notes/book/middling.md"
mkdir -p "$work/notes/book/trips"; printf '# ferry times\n' > "$work/notes/book/trips/ferry times.md"
i=1; while [ $i -le 25 ]; do printf '# zz %s\n' $i > "$work/notes/book/zz $i.md"; i=$((i+1)); done
if [ -n "$EXTRA_NOTE" ]; then cp "$EXTRA_NOTE" "$work/notes/book/longreal.md"; fi
"$bin" serve --dir "$work/notes" --listen 127.0.0.1:8760 > "$work/server.log" 2>&1 &
server=$!
trap 'kill $server' EXIT
sleep 3
old=$("$bin" code --dir "$work/notes")
key=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=')
curl -fsS -o /dev/null -H 'Content-Type: application/json' -d "{\"code\":\"$old\",\"name\":\"old-laptop\",\"kind\":\"device\",\"key\":\"$key\"}" http://127.0.0.1:8760/api/v1/pair
"$bin" revoke old-laptop --dir "$work/notes" > /dev/null
code=$("$bin" code --dir "$work/notes")
xcrun simctl boot "$id" 2>/dev/null || true
xcrun simctl bootstatus "$id" -b > /dev/null
xcrun simctl uninstall "$id" me.amees.daybook 2>/dev/null || true
xcrun simctl keychain "$id" reset
cd "$here"
xcodegen generate > /dev/null
TEST_RUNNER_DAYBOOK_LOOK="$LOOK" TEST_RUNNER_SHOTS="$work/shots" TEST_RUNNER_DAYBOOK_PAIR="http://127.0.0.1:8760 $code sim-iphone" \
  xcodebuild test -project daybook.xcodeproj -scheme daybook -destination "platform=iOS Simulator,id=$id" -derivedDataPath build $(for t in $ONLY; do printf -- '-only-testing:daybookUITests/FlowTests/%s ' "$t"; done) 2>&1 \
  | grep -E "error:|passed|failed|\*\* TEST" || true
"$bin" verify --dir "$work/notes"
if [ -e "$dir/hermes.md" ]; then echo "deleted card on the server: STILL THERE"; else echo "deleted card on the server: gone"; fi
if [ -e "$dir/ideas.md" ]; then echo "card whose delete was undone: kept"; else echo "card whose delete was undone: MISSING"; fi
echo "note on the server:"
cat "$dir/note.md"
echo "screenshots: $work/shots"
