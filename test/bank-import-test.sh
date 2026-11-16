#!/usr/bin/env bash
# genkan:summary=A whole quiz bank imported from JSON: the validator's rules, nothing cut short, every word text.
#
# The Learn to earn page takes a bank written as JSON and writes it to the
# database (dashboard/earn.mjs, bankImportApi). This proves:
#
#   1. a shipped bank goes in whole: every question, choice and explanation
#      exactly as written (the longest choice is 206 characters and the longest
#      explanation 404), as a draft, under its own id or a free one
#   2. every rule tools/validate-quizzes.mjs enforces refuses the bank, and a
#      refused bank leaves nothing behind; a package is refused too
#   3. too long is refused, never cut; control characters are dropped
#   4. a bank full of markup is stored as text and shown as text, on the
#      dashboard and on every portal page that shows a bank
#   5. a big bank fits, a body far bigger is refused and the dashboard carries on
#   6. a question of an imported bank can be edited on the page without losing
#      the end of a long choice
#   7. a bank's subject, school years and the note on why can be set and
#      changed on the page, and a save that leaves the note out keeps it
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, the servers in demo mode on
# loopback ports, connected as a login role IN ROLE kids_app.
#
#   sudo not required. Needs docker, node, curl, python3 and a running postgres
#   container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_bankimport_test_$$"
ROLE="genkan_bankimport_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
DP=$(( 24000 + $$ % 8000 )); PP=$(( DP + 1 ))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, a dashboard and a portal on it =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Moana',11,'child','young')" >/dev/null
URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB"
KIDS_DB_URL="$URL" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo QUIZ_DIR="$R/portal/quizzes" \
  GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
KIDS_DB_URL="$URL" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$PP QUIZ_DIR="$R/portal/quizzes" \
  node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 & PIDS+=($!)
for p in $DP $PP; do for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$p/" && break; sleep 0.2; done; done
curl -s -o /dev/null "http://127.0.0.1:$DP/" && ok "dashboard and portal answering, as a kids_app login" || { bad "servers did not start"; tail -5 "$WORK"/*.log; exit 1; }

# imp <file> [visitor]: POST the file's text as the bank. Prints "<http code> <reply>".
imp(){ python3 -c 'import json,sys; print(json.dumps({"bank": open(sys.argv[1]).read()}))' "$1" > "$WORK/body.json"
  curl -s -o "$WORK/reply" -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
       -H "cf-connecting-ip: 198.51.100.${2:-1}" --data-binary @"$WORK/body.json" "http://127.0.0.1:$DP/api/bank-import"
  cat "$WORK/reply"; }
# mk <out> <python that edits d>: a copy of a shipped bank, changed.
mk(){ python3 - "$R/portal/quizzes/${3:-nz-ncea-biology}.json" "$1" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[3])
json.dump(d, open(sys.argv[2], "w"), ensure_ascii=False)
PY
}
nbanks(){ sql "SELECT count(*) FROM quiz_banks"; }
nqs(){ sql "SELECT count(*) FROM quiz_bank_questions"; }

echo "== 0. behind the dashboard's token, like every control =="
mk0=$(python3 -c 'import json; print(json.dumps({"bank": open("'"$R"'/portal/quizzes/astronomy.json").read()}))')
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -H 'cf-connecting-ip: 198.51.100.9' \
       -d "$mk0" "http://127.0.0.1:$DP/api/bank-import")
[ "$code" = 403 ] && [ "$(sql "SELECT count(*) FROM quiz_banks")" = 0 ] && ok "without the token: 403, and nothing imported" || bad "no token: HTTP $code"

echo "== 1. a shipped bank goes in whole =="
mk "$WORK/bio.json" 'd["id"] = "my-biology"'
o=$(imp "$WORK/bio.json")
[ "${o%% *}" = 200 ] && [ "$(sql "SELECT active FROM quiz_banks WHERE id='my-biology'")" = f ] \
  && ok "the NCEA biology bank imports, as a draft off the kids' list" || bad "import: $o"
same=$(python3 - "$WORK/bio.json" <<PY
import json, subprocess, sys
d = json.load(open(sys.argv[1]))
rows = subprocess.run(["docker", "exec", "-i", "$PG", "psql", "-U", "postgres", "-d", "$DB", "-tAc",
    "SELECT json_agg(json_build_object('id',question_id,'prompt',prompt,'choices',choices,'answer_index',answer_index,'difficulty',difficulty,'explanation',explanation) ORDER BY seq) FROM quiz_bank_questions WHERE bank_id='my-biology'"],
    stdin=subprocess.DEVNULL, capture_output=True, text=True).stdout
got = json.loads(rows)
want = [{k: q.get(k) for k in ("id", "prompt", "choices", "answer_index", "difficulty", "explanation")} for q in d["questions"]]
print("same" if got == want else f"differs: {len(got)} rows vs {len(want)}; first {next((a, b) for a, b in zip(got, want) if a != b) if len(got) == len(want) else ''}")
PY
)
[ "$same" = same ] && ok "every question, choice, answer, difficulty and explanation exactly as written (404-character explanation included)" || bad "stored bank: ${same:0:300}"
[ "$(sql "SELECT title||'|'||minutes_per_pass||'|'||pass_mark||'|'||questions_per_round||'|'||suggested_age_min||'|'||created_by FROM quiz_banks WHERE id='my-biology'")" \
  = "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(f"{d["title"]}|{d["minutes_per_pass"]}|{d["pass_mark"]}|{d["questions_per_round"]}|{d["suggested_age_min"]}|import")' "$WORK/bio.json")" ] \
  && ok "and the bank's own settings, marked as imported" || bad "bank row: $(sql "SELECT * FROM quiz_banks WHERE id='my-biology'")"
[ "$(sql "SELECT subject||'|'||year_from||'|'||year_to||'|'||(year_note IS NOT NULL) FROM quiz_banks WHERE id='my-biology'")" \
  = "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(f"{d["subject"]}|{d["year_from"]}|{d["year_to"]}|true")' "$WORK/bio.json")" ] \
  && ok "and where it sits in the school years: its subject, its year band and why" || bad "years: $(sql "SELECT subject, year_from, year_to FROM quiz_banks WHERE id='my-biology'")"
o=$(sql "UPDATE quiz_banks SET year_to=14 WHERE id='my-biology'" 2>&1)
grep -q "quiz_banks_years_ck" <<<"$o" && ok "and the database itself refuses a Year 14" || bad "year 14 accepted: $o"
# One year without the other got past the first version of that check (a
# CHECK passes on NULL), so a write that skipped the dashboard's own test, a
# package for one, could store half a band.
o=$(sql "UPDATE quiz_banks SET year_to=NULL WHERE id='my-biology'" 2>&1)
grep -q "quiz_banks_years_ck" <<<"$o" && ok "and refuses one school year without the other" || bad "half a band accepted: $o"
o=$(imp "$R/portal/quizzes/astronomy.json" 2)
[ "${o%% *}" = 200 ] && grep -q 'saved as \\"astronomy-2\\"' <<<"$o" && [ -n "$(sql "SELECT 1 FROM quiz_banks WHERE id='astronomy-2'")" ] \
  && ok "a bank whose id a file bank already has is saved under a free one, and the reply says so" || bad "id clash with a file bank: $o"
o=$(imp "$WORK/bio.json" 3)
[ -n "$(sql "SELECT 1 FROM quiz_banks WHERE id='my-biology-2'")" ] && ok "the same bank twice: the second is my-biology-2, the first untouched" || bad "second import: $o"

echo "== 2. every rule of the validator, and a package =="
b0=$(nbanks); q0=$(nqs)
i=10
while IFS='|' read -r what edit; do
  i=$((i+1)); mk "$WORK/bad.json" "$edit"
  o=$(imp "$WORK/bad.json" "$i")
  [ "${o%% *}" = 400 ] && [ "$(nbanks)|$(nqs)" = "$b0|$q0" ] && ok "refused: $what" || bad "$what was not refused: $o"
done <<'RULES'
three choices|d["questions"][0]["choices"] = d["questions"][0]["choices"][:3]
an answer that is not 0 to 3|d["questions"][0]["answer_index"] = 4
two choices the same|d["questions"][0]["choices"][1] = d["questions"][0]["choices"][0]
an empty prompt|d["questions"][0]["prompt"] = "  "
two questions with the same prompt|d["questions"][1]["prompt"] = d["questions"][0]["prompt"]
two questions with the same id|d["questions"][1]["id"] = d["questions"][0]["id"]
difficulty on some questions and not others|del d["questions"][0]["difficulty"]
a difficulty of 9|d["questions"][0]["difficulty"] = 9
too few easy questions for a struggling child's round|[q.__setitem__("difficulty", 4) for q in d["questions"]]
fewer than four rounds of questions|d["questions"] = d["questions"][:20]
a pass mark above the round|d["pass_mark"] = 11
a subject that is not on the list|d["subject"] = "cooking"
a school year of 14|d["year_to"] = 14
no title|d["title"] = ""
a community package|d["package"] = {"author": "a stranger", "licence": "CC-BY-4.0"}
RULES
printf 'this is not { json' > "$WORK/notjson.json"
o=$(imp "$WORK/notjson.json" 40); [ "${o%% *}" = 400 ] && grep -q "not JSON" <<<"$o" && ok "refused, with words: text that is not JSON" || bad "not JSON: $o"
grep -q "community package" <<<"$(mk "$WORK/pkg.json" 'd["package"]={"author":"x","licence":"CC-BY-4.0"}'; imp "$WORK/pkg.json" 41)" \
  && ok "and the package refusal says to use genkan-pack at a terminal" || bad "package wording"

echo "== 3. too long is refused, never cut; control characters dropped =="
mk "$WORK/long.json" 'd["id"]="long-one"; d["questions"][0]["explanation"] = "x" * 801'
o=$(imp "$WORK/long.json" 50); [ "${o%% *}" = 400 ] && grep -q "801 characters" <<<"$o" && [ -z "$(sql "SELECT 1 FROM quiz_banks WHERE id='long-one'")" ] \
  && ok "an 801-character explanation is refused, not cut to 800" || bad "long explanation: $o"
mk "$WORK/long.json" 'd["id"]="long-two"; d["questions"][0]["choices"][0] = "y" * 301'
o=$(imp "$WORK/long.json" 51); [ "${o%% *}" = 400 ] && grep -q "301 characters" <<<"$o" && ok "a 301-character choice is refused" || bad "long choice: $o"
mk "$WORK/long.json" 'd["id"]="long-three"; d["year_note"] = "z" * 601'
o=$(imp "$WORK/long.json" 53); [ "${o%% *}" = 400 ] && grep -q "601 characters" <<<"$o" && [ -z "$(sql "SELECT 1 FROM quiz_banks WHERE id='long-three'")" ] \
  && ok "a 601-character year note is refused, not cut to 600" || bad "long year note: $o / $(sql "SELECT length(year_note) FROM quiz_banks WHERE id='long-three'")"
mk "$WORK/ctl.json" 'd["id"]="ctl"; d["questions"][0]["prompt"] = "Bell\u0007 and\ttab\nnewline?"'
o=$(imp "$WORK/ctl.json" 52)
[ "$(sql "SELECT prompt FROM quiz_bank_questions WHERE bank_id='ctl' ORDER BY seq LIMIT 1")" = "Bell and tab newline?" ] \
  && ok "a bell, a tab and a newline in a prompt are dropped or folded, nothing else changed" || bad "control characters: $o / $(sql "SELECT prompt FROM quiz_bank_questions WHERE bank_id='ctl' ORDER BY seq LIMIT 1")"

echo "== 4. a bank full of markup is text everywhere =="
X='</script><x-genkan-probe>'
mk "$WORK/xss.json" "X='$X'
d['id'], d['title'] = 'probe-bank', 'Stars ' + X
d['source_note'] = X
for q in d['questions']:
    q['prompt'] += ' ' + X; q['choices'] = [c + ' ' + X for c in q['choices']]; q['explanation'] = q.get('explanation','') + ' ' + X" astronomy
o=$(imp "$WORK/xss.json" 60)
[ "${o%% *}" = 200 ] && grep -qF "$X" <<<"$(sql "SELECT prompt FROM quiz_bank_questions WHERE bank_id='probe-bank' ORDER BY seq LIMIT 1")" \
  && ok "the markup is stored as written, as text" || bad "markup bank: $o"
# Switched on the way the page does it (updated_ts is what tells the portal
# something changed), then wait for the portal's 30-second re-read.
sql "UPDATE quiz_banks SET active=true, updated_ts=now() WHERE id='probe-bank'" >/dev/null
for _ in $(seq 1 40); do curl -s "http://127.0.0.1:$PP/study/probe-bank?kid=Moana" | grep -q 'x-genkan-probe' && break; sleep 1; done
raw=(); shown=()
for p in "D/earn" "P/?kid=Moana" "P/learn?kid=Moana" "P/study/probe-bank?kid=Moana" "P/quiz/probe-bank?kid=Moana"; do
  port=$DP; [ "${p%%/*}" = P ] && port=$PP
  curl -s "http://127.0.0.1:$port/${p#*/}" -o "$WORK/page"
  grep -q '<x-genkan-probe' "$WORK/page" && raw+=("$p")
  grep -q '&lt;x-genkan-probe' "$WORK/page" && shown+=("$p")
done
[ "${#raw[@]}" = 0 ] && ok "no page carries the bank's markup raw" || bad "raw markup on: ${raw[*]}"
# The probe is a copy of astronomy (Years 7 to 10): the Learning home files it
# under Year 8, where an imported bank used to be "any year".
y=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["year_from"] + 1)' "$WORK/xss.json")
curl -s "http://127.0.0.1:$PP/learn?kid=Moana&year=$y" -o "$WORK/learn"
grep -q 'href="/quiz/probe-bank' "$WORK/learn" && ok "the imported bank is on the Learning home under Year $y, its own band" || bad "probe bank not under Year $y"
# And on the shelf for its subject, not the "any subject" one at the bottom.
shelf=$(python3 - "$WORK/learn" "$WORK/xss.json" "$R/dashboard/portal-learn.mjs" <<'PY'
import json, re, sys
page, bank, learn = open(sys.argv[1]).read(), json.load(open(sys.argv[2])), open(sys.argv[3]).read()
title = re.search(r'id: "%s",\s*emoji: "[^"]*",\s*title: "([^"]+)"' % re.escape(bank["subject"]), learn).group(1)
card = next((c for c in page.split('<div class="card">') if 'href="/quiz/probe-bank' in c), "")
h2 = re.search(r"<h2>(.*?)</h2>", card)
print("ok" if h2 and h2.group(1).endswith(" " + title) else f"under {h2.group(1) if h2 else 'no heading'}, wanted {title}")
PY
)
[ "$shelf" = ok ] && ok "and on its subject's shelf, where an imported bank used to be filed as general interest" || bad "imported bank shelf: $shelf"
for p in "D/earn" "P/study/probe-bank?kid=Moana" "P/quiz/probe-bank?kid=Moana"; do
  [[ " ${shown[*]} " == *" $p "* ]] && ok "${p#*/} really showed the imported bank, escaped" || bad "${p#*/} never showed the imported bank, so it was not tested"
done

echo "== 5. size =="
mk "$WORK/big.json" 'd["id"]="big-bank"; base=d["questions"]
d["questions_per_round"]=50; d["pass_mark"]=40
d["questions"]=[dict(q, id=f"bb-{i:03d}", prompt=f"{q["prompt"]} (copy {i})", difficulty=1 if i%2 else 3) for i,q in enumerate(base*20)][:200]' astronomy
sz=$(wc -c < "$WORK/big.json")
o=$(imp "$WORK/big.json" 70)
[ "${o%% *}" = 200 ] && [ "$(sql "SELECT count(*) FROM quiz_bank_questions WHERE bank_id='big-bank'")" = 200 ] \
  && ok "a 200-question bank ($((sz/1024)) kB) fits" || bad "big bank ($sz bytes): $o"
head -c 700000 /dev/zero | tr '\0' 'a' > "$WORK/huge.json"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
       -H 'cf-connecting-ip: 198.51.100.71' --data-binary @"$WORK/huge.json" "http://127.0.0.1:$DP/api/bank-import")
case "$code" in 400|000) ok "a 700 kB body is refused (curl saw $code)";; *) bad "700 kB body: HTTP $code";; esac
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$DP/earn")" = 200 ] && ok "and the dashboard carries on" || bad "dashboard down after a huge body"

echo "== 6. editing an imported question keeps it whole =="
qid=$(sql "SELECT question_id FROM quiz_bank_questions WHERE bank_id='my-biology' AND (SELECT max(length(c)) FROM jsonb_array_elements_text(choices) c) > 120 LIMIT 1")
if [ -z "$qid" ]; then bad "no imported question has a choice over 120 characters, so this proves nothing"
else
  body=$(docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "SELECT json_build_object('action','qsave','bank_id',bank_id,'question_id',question_id,
           'prompt',prompt,'choices',choices,'answer_index',answer_index,'difficulty',difficulty,'explanation',explanation)
           FROM quiz_bank_questions WHERE bank_id='my-biology' AND question_id='$qid'" </dev/null)
  before=$(sql "SELECT choices::text||explanation FROM quiz_bank_questions WHERE bank_id='my-biology' AND question_id='$qid'")
  curl -s -o /dev/null -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' -H 'cf-connecting-ip: 198.51.100.80' \
       -d "$body" "http://127.0.0.1:$DP/api/bank"
  [ "$(sql "SELECT choices::text||explanation FROM quiz_bank_questions WHERE bank_id='my-biology' AND question_id='$qid'")" = "$before" ] \
    && ok "saving question $qid unchanged on the page keeps its long choice and its explanation whole" || bad "saving $qid changed it"
fi
echo "== 7. a bank typed in on the page gets a subject and school years too =="
bank(){ curl -s -o "$WORK/reply" -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
          -H "cf-connecting-ip: 198.51.100.$((90 + RANDOM % 9))" -d "$1" "http://127.0.0.1:$DP/api/bank"; cat "$WORK/reply"; }
o=$(bank '{"action":"create","title":"Spelling week 4","emoji":"📝","per_round":10,"pass_mark":8,"minutes":10,"subject":"english","year_from":3,"year_to":4}')
[ "$(sql "SELECT subject||'|'||year_from||'|'||year_to FROM quiz_banks WHERE id='spelling-week-4'")" = "english|3|4" ] \
  && ok "a new bank keeps the subject and years it was given" || bad "create with years: $o"
upd(){ bank "{\"action\":\"update\",\"bank_id\":\"spelling-week-4\",\"title\":\"Spelling week 4\",\"per_round\":10,\"pass_mark\":8,\"minutes\":10,$1}"; }
n=0
for bad_years in '"year_from":9,"year_to":4' '"year_from":3,"year_to":14' '"year_from":3' '"subject":"cooking"'; do
  o=$(upd "$bad_years"); case "$o" in 400*) n=$((n+1));; esac
done
[ "$n" = 4 ] && [ "$(sql "SELECT subject||'|'||year_from||'|'||year_to FROM quiz_banks WHERE id='spelling-week-4'")" = "english|3|4" ] \
  && ok "years that run backwards, a Year 14, one year without the other and an unknown subject are refused, and change nothing" || bad "$n of 4 refused"
o=$(upd '"subject":"","year_from":"","year_to":""')
[ "$(sql "SELECT coalesce(subject,'-')||'|'||coalesce(year_from::text,'-')||'|'||coalesce(year_to::text,'-') FROM quiz_banks WHERE id='spelling-week-4'")" = "-|-|-" ] \
  && ok "and blank puts it back under any year" || bad "clearing years: $o"
note(){ sql "SELECT coalesce(year_note,'-') FROM quiz_banks WHERE id='$1'"; }
o=$(upd '"subject":"english","year_from":3,"year_to":4,"year_note":"Level 2 spelling lists, read against the school'"'"'s own."')
[ "$(note spelling-week-4)" = "Level 2 spelling lists, read against the school's own." ] \
  && ok "the page can say why a bank has its years" || bad "saving a year note: $o / $(note spelling-week-4)"
o=$(upd '"subject":"english","year_from":3,"year_to":4')
[ "$(note spelling-week-4)" = "Level 2 spelling lists, read against the school's own." ] \
  && ok "a save that leaves the note out of the request keeps it" || bad "a save without the note changed it: $(note spelling-week-4)"
o=$(upd "\"year_note\":\"$(printf 'n%.0s' $(seq 1 601))\"")
case "$o" in 400*) grep -q "601 characters" <<<"$o" && [ "$(note spelling-week-4)" = "Level 2 spelling lists, read against the school's own." ] \
  && ok "a 601-character note is refused, with the count, and changes nothing" || bad "long note: $o";; *) bad "a 601-character note was accepted: $o";; esac
o=$(upd '"year_note":"  "')
[ "$(note spelling-week-4)" = "-" ] && ok "and a blank note clears it" || bad "clearing the note: $o / $(note spelling-week-4)"
o=$(bank '{"action":"create","title":"Times tables 7","per_round":10,"pass_mark":8,"minutes":10,"subject":"maths","year_from":3,"year_to":4,"year_note":"Level 2: recall of the facts to 10 x 10."}')
[ "$(note times-tables-7)" = "Level 2: recall of the facts to 10 x 10." ] && ok "a new bank keeps the note it was started with" || bad "create with a note: $o"
bio_note=$(sql "SELECT year_note FROM quiz_banks WHERE id='my-biology'")
o=$(upd '"year_note":"<x-genkan-probe> & \"quoted\""')
curl -s "http://127.0.0.1:$DP/earn" -o "$WORK/earn"
grep -qF "id=\"b_spelling-week-4_yn\" value=\"&lt;x-genkan-probe&gt; &amp; &quot;quoted&quot;\"" "$WORK/earn" && ! grep -q '<x-genkan-probe>' "$WORK/earn" \
  && ok "a note full of markup is shown as text in the editor" || bad "the note in the editor: $(grep -o 'id="b_spelling-week-4_yn"[^>]*' "$WORK/earn")"
python3 - "$WORK/earn" "$bio_note" <<'PY' && ok "the editor shows an imported bank's year note, so it can be edited" || bad "the imported note is not in the editor"
import html, re, sys
m = re.search(r'id="b_my-biology_yn" value="([^"]*)"', open(sys.argv[1]).read())
sys.exit(0 if m and html.unescape(m.group(1)) == sys.argv[2] else 1)
PY
grep -q 'id="b_my-biology_sj"' "$WORK/earn" && grep -q '<option value="science" selected>' "$WORK/earn" \
  && ok "the editor shows an imported bank's subject" || bad "the editor does not show the imported bank's subject"

grep -q "permission denied" "$WORK/dash.log" "$WORK/portal.log" && bad "kids_app was refused something: $(grep -h -m2 'permission denied' "$WORK"/*.log)" \
  || ok "all of it as kids_app, with nothing refused"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
