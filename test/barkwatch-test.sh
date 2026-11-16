#!/usr/bin/env bash
# genkan:summary=The camera hub's bark listener: the rule that decides "sustained", and the whole chain from a stand-in camera to an alert row.
#
# config/cameras/barkwatch/barkwatch.py (docs/CAMERAS.md). Two halves:
#
#   1. the rule, on made-up seconds: barking minutes in a row start a bout and
#      alert once; reminders follow while it carries on; quiet minutes end the
#      bout; one loud minute does not count; settings change it live
#   2. the real thing, end to end: a stand-in camera (go2rtc serving a dog
#      recording as A-law sound, as a Tapo does) -> the hub's go2rtc behind
#      its password -> the listener's own image -> one 'bark' alert in a
#      throwaway database. The same chain with birdsong raises nothing.
#
# Half 2 needs two short public recordings (ESC-50, fetched into a temporary
# folder and never kept) and the go2rtc and listener images; it says SKIP,
# not PASS, when it cannot have them. Nothing here touches a real camera or
# the household database.
#
#   sudo not required. Needs python3; half 2 also docker, curl and a running
#   postgres container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
pass=0; fail=0; skip=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
skp(){ skip=$((skip+1)); printf '  \033[33mSKIP\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); DB="genkan_bark_test_$$"; ROLE="genkan_bark_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
CONTS="genkan-bark-test-cam-$$ genkan-bark-test-hub-$$ genkan-bark-test-listen-$$"
cleanup(){
  for c in $CONTS; do docker rm -f "$c" >/dev/null 2>&1; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== 1. the rule =="
PYTHONDONTWRITEBYTECODE=1 python3 - "$R/config/cameras/barkwatch" <<'PY2' > "$WORK/rule.out"
import sys; sys.path.insert(0, sys.argv[1])
from barkwatch import Sustained
def run(plan, **kw):
    """plan: barking seconds per minute, minute by minute. Returns the alerts."""
    r = Sustained(**{**dict(threshold=0.3, per_minute=3, minutes=2, repeat_min=10, bout_gap_min=10), **kw})
    out = []
    for m, barks in enumerate(plan):
        for s in range(60):
            got = r.add(m * 60 + s, 0.9 if s < barks else 0.01)
            if got: out.append((m, got[0]))
    return out
show = lambda name, a: print(name, len(a), " ".join("%s@%d" % (k, m) for m, k in a) or "-")
show("two",        run([4, 4]))
show("one",        run([4, 0, 0]))
show("burst",      run([60, 0, 0]))
show("long",       run([5] * 30))
show("noremind",   run([5] * 30, repeat_min=0))
show("newbout",    run([4, 4, 4] + [0] * 10 + [4, 4]))
show("shortgap",   run([4, 4] + [0] * 5 + [4, 4]))
show("quietdog",   run([2] * 10))
r = Sustained(threshold=0.3, per_minute=3, minutes=2, repeat_min=10, bout_gap_min=10); n = []
for m in [0, 1]:
    for s in range(60): n += [r.add(m * 60 + s, 0.9 if s < 4 else 0.0)]
for m in [30, 31]:   # half an hour of no sound at all, then barking again
    for s in range(60): n += [r.add(m * 60 + s, 0.9 if s < 4 else 0.0)]
print("silence", sum(1 for x in n if x and x[0] == "start"))
r = Sustained(threshold=0.3, per_minute=3, minutes=2, repeat_min=10, bout_gap_min=10); k = 0
for s in range(120): k += r.add(s, 0.9 if s % 60 < 4 else 0.01) is not None
r.tune(0.3, 3, 5, 10, 10)   # the page raised it to five minutes mid-bout
print("tuned", k)
PY2
v(){ awk -v k="$1" '$1==k {print $2}' "$WORK/rule.out"; }
line(){ grep "^$1 " "$WORK/rule.out"; }
[ "$(line two)" = "two 1 start@1" ] && ok "two barking minutes in a row: one alert, at the end of the second" || bad "two minutes: $(line two)"
[ "$(v one)" = 0 ] && ok "one barking minute and then quiet: nothing" || bad "one minute: $(line one)"
[ "$(v burst)" = 0 ] && ok "one very loud minute at the postman: nothing" || bad "burst: $(line burst)"
[ "$(line long)" = "long 3 start@1 still@11 still@21" ] && ok "half an hour of barking: the first alert, then a reminder every ten minutes" || bad "long bark: $(line long)"
[ "$(line noremind)" = "noremind 1 start@1" ] && ok "with reminders off, one alert for the whole bout" || bad "no reminders: $(line noremind)"
[ "$(line newbout)" = "newbout 2 start@1 start@14" ] && ok "ten quiet minutes end a bout, so the next one alerts afresh" || bad "new bout: $(line newbout)"
case "$(line shortgap)" in "shortgap 1 start@1"*) ok "five quiet minutes do not: it is the same bout";; *) bad "short gap: $(line shortgap)";; esac
[ "$(v quietdog)" = 0 ] && ok "a couple of woofs a minute is not barking a lot" || bad "quiet dog: $(line quietdog)"
[ "$(v silence)" = 2 ] && ok "half an hour with no sound at all ends the bout too" || bad "silence: $(line silence)"
[ "$(v tuned)" = 1 ] && ok "settings can change while it is listening" || bad "tuned: $(line tuned)"

echo "== 2. the whole chain =="
have(){ command -v "$1" >/dev/null; }
if ! have docker || ! have curl; then skp "docker or curl missing, so the chain is not run"; else
  F="$WORK/fix"; mkdir -p "$F"
  for f in 1-100032-A-0 1-100038-A-14; do
    curl -sfL --max-time 30 -o "$F/$f.wav" "https://raw.githubusercontent.com/karolpiczak/ESC-50/master/audio/$f.wav" || rm -f "$F/$f.wav"
  done
  if [ ! -s "$F/1-100032-A-0.wav" ] || [ ! -s "$F/1-100038-A-14.wav" ]; then
    skp "the two ESC-50 recordings could not be fetched, so the chain is not run"
  elif ! docker image inspect alexxit/go2rtc:1.9.12 >/dev/null 2>&1 && ! docker pull -q alexxit/go2rtc:1.9.12 >/dev/null 2>&1; then
    skp "the go2rtc image is not available, so the chain is not run"
  elif ! docker build -q -t genkan-barkwatch:test "$R/config/cameras/barkwatch" >"$WORK/build.log" 2>&1; then
    bad "the listener's image did not build: $(tail -3 "$WORK/build.log")"
  else
    ok "the listener's image builds, with the model's checksum verified"
    docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null
    bash "$R/config/db/load.sh" "$DB" "$PG" >/dev/null 2>&1
    docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
    sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }
    sql "INSERT INTO devices(mac,label,reserved_ip,kind,category,is_active) VALUES
           ('cc:dd:ee:00:00:11','Puppy cam','192.0.2.11','camera','iot',true),
           ('cc:dd:ee:00:00:12','Garden cam','192.0.2.12','camera','iot',true)" >/dev/null
    sql "INSERT INTO device_policy(device_id,reachable_from_hub,bark_alerts,set_by) SELECT id,true,true,'test' FROM devices" >/dev/null
    P1=$(sql "SELECT id FROM devices WHERE label='Puppy cam'"); P2=$(sql "SELECT id FROM devices WHERE label='Garden cam'")
    B=$(( 26000 + $$ % 3000 )); HUBPASS="hub$$pass"
    cat > "$WORK/cam.yaml" <<EOF
api:
  listen: "127.0.0.1:$B"
rtsp:
  listen: "127.0.0.1:$((B+1))"
webrtc:
  listen: ""
srtp:
  listen: ""
streams:
  dog: "exec:ffmpeg -hide_banner -re -stream_loop -1 -i /f/1-100032-A-0.wav -f lavfi -i testsrc=size=160x120:rate=2 -c:v libx264 -preset ultrafast -g 4 -c:a pcm_alaw -ar 8000 -ac 1 -rtsp_transport tcp -f rtsp {output}"
  birds: "exec:ffmpeg -hide_banner -re -stream_loop -1 -i /f/1-100038-A-14.wav -f lavfi -i testsrc=size=160x120:rate=2 -c:v libx264 -preset ultrafast -g 4 -c:a pcm_alaw -ar 8000 -ac 1 -rtsp_transport tcp -f rtsp {output}"
EOF
    cat > "$WORK/hub.yaml" <<EOF
api:
  listen: "127.0.0.1:$((B+2))"
  username: "genkan"
  password: $HUBPASS
  local_auth: true
rtsp:
  listen: ""
webrtc:
  listen: ""
srtp:
  listen: ""
streams:
  cam${P1}_sd: "rtsp://127.0.0.1:$((B+1))/dog"
  cam${P2}_sd: "rtsp://127.0.0.1:$((B+1))/birds"
EOF
    set -- $CONTS
    docker run -d --name "$1" --network host --read-only --tmpfs /tmp -m 256m -v "$F:/f:ro" -v "$WORK/cam.yaml:/config/go2rtc.yaml:ro" alexxit/go2rtc:1.9.12 >/dev/null
    docker run -d --name "$2" --network host --read-only --tmpfs /tmp -m 256m -v "$WORK/hub.yaml:/config/go2rtc.yaml:ro" alexxit/go2rtc:1.9.12 >/dev/null
    sleep 3
    # A "minute" of six seconds, one bark heard in each, three in a row: the
    # five-minute rule squeezed into under half a minute. Nothing else differs.
    # The clock zone mounted exactly as config/cameras/compose.yaml mounts it.
    LT=$(sed -n '/genkan-barkwatch/,/environment:/p' "$R/config/cameras/compose.yaml" | grep -o '"/etc/localtime:/etc/localtime:ro"' | tr -d '"')
    docker run -d --name "$3" --network host --read-only --tmpfs /tmp -m 384m ${LT:+-v "$LT"} \
      -e GENKAN_GO2RTC_URL="http://127.0.0.1:$((B+2))" -e GENKAN_GO2RTC_PASS="$HUBPASS" \
      -e KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" \
      -e BARK_SECONDS_PER_MINUTE=6 -e BARK_PER_MINUTE=1 -e BARK_MINUTES=3 -e BARK_REPEAT_MIN=60 -e BARK_ENV_WINS=1 genkan-barkwatch:test >/dev/null
    for _ in $(seq 1 60); do [ "$(sql "SELECT count(*) FROM alerts WHERE category='bark'")" -ge 1 ] && break; sleep 1; done
    sleep 8   # long enough for a second alert, if reminders came too soon
    rows=$(sql "SELECT detail FROM alerts WHERE category='bark' ORDER BY id")
    [ "$(printf '%s\n' "$rows" | grep -c 'Puppy cam')" = 1 ] && ok "the dog recording, through the camera and the hub, raises one bark alert" \
      || bad "dog alerts: '$rows' ($(docker logs "$3" 2>&1 | tail -3 | tr '\n' ' '))"
    printf '%s\n' "$rows" | grep -q 'Garden cam' && bad "birdsong raised a bark alert" || ok "the same chain carrying birdsong raises nothing"
    case "$rows" in *"has heard a dog barking, on and off, since about"*) ok "the alert says which camera and since when";; *) bad "alert wording: $rows";; esac
    [ "$(sql "SELECT severity FROM alerts WHERE category='bark' LIMIT 1")" = warn ] && ok "it is a warning, so quiet hours hold it until morning" || bad "bark severity"
    logs=$(docker logs "$3" 2>&1)
    case "$logs" in *"$HUBPASS"*|*"$PW"*) bad "the listener logged a password";; *) ok "the listener's log carries no password";; esac
    case "$logs" in *"listening to the Puppy cam"*) ok "and says what it is listening to";; *) bad "listener log: $(printf '%s' "$logs" | tail -3)";; esac
    [ "$(docker inspect -f '{{.Config.User}}' "$3")" = nobody ] && ok "it runs as nobody, read-only" || bad "listener user"
    # "since about HH:MM" is the box's own time, not UTC (the slim image has
    # no zone of its own; compose mounts the box's).
    at=$(printf '%s\n' "$rows" | grep -o 'since about [0-9][0-9]:[0-9][0-9]' | head -1 | grep -o '[0-9][0-9]:[0-9][0-9]')
    if [ -n "$at" ]; then
      d=$(( ( $(date +%s) / 60 % 1440 + $(date +%z | sed -E 's/^([+-])0?([0-9]+)([0-9]{2})$/\1(\2*60+\3)/') + 1440 - (10#${at%:*} * 60 + 10#${at#*:}) ) % 1440 ))
      [ -n "$LT" ] && [ "$d" -le 5 ] && ok "the alert's time is the box's local time ($at), not UTC" || bad "alert time $at is $d minutes from local now (compose mount: '${LT:-none}')"
    else bad "no time in the alert: $rows"; fi
    t0=$(date +%s%N); docker stop -t 10 "$3" >/dev/null; t1=$(( ($(date +%s%N) - t0) / 1000000 ))
    [ "$t1" -lt 5000 ] && ok "it stops at once while listening (${t1} ms), not after docker's 10 second grace" || bad "docker stop took ${t1} ms"
  fi
fi

echo
echo "passed $pass, failed $fail, skipped $skip"
[ "$fail" = 0 ]
