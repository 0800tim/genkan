#!/usr/bin/env bash
# genkan:summary=Every voice image in voice/compose.yaml exists, starts with our arguments and answers a Wyoming describe.
#
# The voice stack is optional and nothing in the household depends on it, so
# nothing used to start it. Until 2026-10-17 voice/compose.yaml pinned
# rhasspy/wyoming-whisper-cpp:2.5.0, a tag that has never existed: the first
# `docker compose -f voice/compose.yaml up` anyone ran would have failed to
# pull. This reads the image and the command for each Wyoming service from
# `docker compose config` (so it tests the file as written, not a copy),
# starts it on a throwaway network with a throwaway data directory, and asks
# it {"type":"describe"}. A Wyoming server answers with its "info".
#
# It never touches the microphone (no /dev/snd), the household, or the core
# stack. The two genkan/* images are built locally and are not checked here.
# The first run downloads models (piper fetches its voice, a few tens of MB),
# so give it a minute.
#
#   test/voice-images-test.sh       sudo not required. Needs docker and python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
NET="genkan-voice-test-$$"
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
NAMES=()
cleanup(){
  for n in "${NAMES[@]}"; do docker rm -f "$n" >/dev/null 2>&1; done
  docker network rm "$NET" >/dev/null 2>&1
  # The containers wrote as their own users; let docker remove what they made.
  docker run --rm -v "$WORK:/w" alpine:3 sh -c 'rm -rf /w/*' >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

cfg=$(docker compose -f "$R/voice/compose.yaml" config --format json 2>"$WORK/err") \
  || { bad "voice/compose.yaml does not parse: $(head -2 "$WORK/err")"; echo; echo "passed $pass, failed $fail"; exit 1; }
docker network create "$NET" >/dev/null

# service|image|port|command as JSON, for the rhasspy Wyoming services only.
mapfile -t SVCS < <(printf '%s' "$cfg" | python3 -c '
import json, sys, re
d = json.load(sys.stdin)
for name, s in d["services"].items():
    img = s.get("image", "")
    if not img.startswith("rhasspy/"): continue
    cmd = s.get("command") or []
    port = next((re.search(r":(\d+)$", c).group(1) for c in cmd if re.match(r"tcp://", c)), "")
    print("|".join([name, img, port, json.dumps(cmd)]))')
[ "${#SVCS[@]}" -gt 0 ] && ok "voice/compose.yaml names ${#SVCS[@]} Wyoming services" || bad "no Wyoming services found"

for line in "${SVCS[@]}"; do
  IFS='|' read -r svc img port cmdjson <<<"$line"
  echo "== $svc ($img) =="
  if ! timeout 600 docker pull -q "$img" >/dev/null 2>"$WORK/pull"; then
    bad "$img cannot be pulled: $(tail -1 "$WORK/pull")"; continue
  fi
  ok "$img exists and pulls"
  mkdir -p "$WORK/$svc"; chmod 777 "$WORK/$svc"
  mapfile -t args < <(printf '%s' "$cmdjson" | python3 -c 'import json,sys; [print(a) for a in json.load(sys.stdin)]')
  name="genkan-voice-test-$svc-$$"; NAMES+=("$name")
  docker run -d --name "$name" --network "$NET" --cap-drop ALL -v "$WORK/$svc:/data" "$img" "${args[@]}" >/dev/null 2>"$WORK/run" \
    || { bad "$svc does not start: $(tail -1 "$WORK/run")"; continue; }
  ip=""; answer=""
  for _ in $(seq 1 90); do
    [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" = true ] || break
    ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name")
    answer=$(python3 - "$ip" "$port" <<'PY' 2>/dev/null
import json, socket, sys
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), 2); s.settimeout(5)
s.sendall(b'{"type": "describe"}\n')
buf = b""
while b"\n" not in buf:
    c = s.recv(4096)
    if not c: break
    buf += c
print(json.loads(buf.split(b"\n")[0]).get("type", ""))
PY
)
    [ -n "$answer" ] && break
    sleep 2
  done
  if [ "$answer" = info ]; then ok "$svc starts with the compose file's arguments and answers describe"
  else bad "$svc did not answer describe (answer '$answer'). Last log lines: $(docker logs --tail 3 "$name" 2>&1 | tr '\n' ' ' | cut -c1-300)"; fi
  # Text to speech: a describe proves it listens, not that it speaks. Ask it
  # to say the confirmation the voice agent says, and count the audio.
  if [ "$answer" = info ] && [ "$svc" = piper ]; then
    bytes=$(python3 - "$ip" "$port" <<'PY' 2>&1
import json, socket, sys
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), 5); s.settimeout(60)
data = json.dumps({"text": "Okay. Nova has thirty more minutes."}).encode()
s.sendall(json.dumps({"type": "synthesize", "data_length": len(data)}).encode() + b"\n" + data)
f = s.makefile("rb"); audio = 0
while True:
    h = json.loads(f.readline())
    f.read(h.get("data_length") or 0)
    audio += len(f.read(h.get("payload_length") or 0))
    if h["type"] == "audio-stop": break
print(audio)
PY
)
    [[ "$bytes" =~ ^[0-9]+$ ]] && [ "$bytes" -gt 20000 ] && ok "piper speaks a sentence ($bytes bytes of audio)" \
      || bad "piper did not speak: $(printf '%s' "$bytes" | tail -1 | cut -c1-200)"
  fi
  # The custom wake word is trained separately (voice/README.md) and is not
  # in the repo, so its absence is reported, not failed.
  if [ "$answer" = info ] && [ "$svc" = wakeword ]; then
    words=$(python3 - "$ip" "$port" <<'PY' 2>/dev/null
import json, socket, sys
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), 5); s.settimeout(10)
s.sendall(b'{"type": "describe"}\n')
f = s.makefile("rb"); h = json.loads(f.readline())
d = json.loads(f.read(h.get("data_length") or 0) or b"{}") if h.get("data_length") else h.get("data", {})
print(" ".join(m["name"] for w in d.get("wake", []) for m in w.get("models", [])))
PY
)
    [ -n "$words" ] && ok "the wake word service offers: $words" || bad "the wake word service offers no wake words"
    case " $words " in *" hey_claudia "*) ok "hey_claudia is among them";;
      *) echo "  NOTE  hey_claudia is not trained yet, so the stack cannot be woken by name (voice/README.md)";; esac
  fi
  dep=$(docker logs "$name" 2>&1 | grep -i -m1 "deprecat" || true)
  [ -z "$dep" ] && ok "$svc logs no deprecation warning" || bad "$svc warns: $dep"
  docker rm -f "$name" >/dev/null 2>&1
done

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
