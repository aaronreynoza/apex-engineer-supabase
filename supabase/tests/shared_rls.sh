#!/usr/bin/env bash
# Repeatable RLS check for shared demo data. Needs .env (SUPABASE_URL, SUPABASE_ANON_KEY,
# SUPABASE_SERVICE_ROLE_KEY, LOADER_OWNER_ID). Creates a throwaway user + a private session, removes both.
set -u
cd "$(dirname "$0")/../.."; set -a; . ./.env; set +a
A=(-H "apikey: $SUPABASE_ANON_KEY"); S=(-H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY")
J=(-H 'Content-Type: application/json'); fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (got $2, want $3)"; fail=1; fi; }
len(){ python3 -c 'import sys,json;d=json.load(sys.stdin);print(len(d) if isinstance(d,list) else "ERR:"+str(d.get("code")))'; }
EM="tmp-rls-$RANDOM$RANDOM@example.com"; PW=$(python3 -c "import secrets;print(secrets.token_urlsafe(14))")
UID_=""; PRIV=""
cleanup(){ [ -n "$PRIV" ] && curl -s -X DELETE "$SUPABASE_URL/rest/v1/sessions?id=eq.$PRIV" "${S[@]}" -o /dev/null
  [ -n "$UID_" ] && curl -s -X DELETE "$SUPABASE_URL/auth/v1/admin/users/$UID_" "${S[@]}" -o /dev/null; }
trap cleanup EXIT
UID_=$(curl -s -X POST "$SUPABASE_URL/auth/v1/signup" "${A[@]}" "${J[@]}" -d "{\"email\":\"$EM\",\"password\":\"$PW\"}" | python3 -c 'import sys,json;d=json.load(sys.stdin);print((d.get("user") or d).get("id",""))')
T=$(curl -s -X POST "$SUPABASE_URL/auth/v1/token?grant_type=password" "${A[@]}" "${J[@]}" -d "{\"email\":\"$EM\",\"password\":\"$PW\"}" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("access_token",""))')
[ -n "$T" ] || { echo "FAIL signup/login"; exit 1; }
U=(-H "apikey: $SUPABASE_ANON_KEY" -H "Authorization: Bearer $T")
get(){ curl -s "$SUPABASE_URL/rest/v1/$1" "${U[@]}"; }
# private session owned by the demo user (not shared)
DEV=$(curl -s "$SUPABASE_URL/rest/v1/devices?select=id&kind=eq.lmu" "${S[@]}" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["id"])')
PRIV=$(curl -s -X POST "$SUPABASE_URL/rest/v1/sessions" "${S[@]}" "${J[@]}" -H 'Prefer: return=representation' \
  -d "{\"owner_id\":\"$LOADER_OWNER_ID\",\"device_id\":\"$DEV\",\"source_file\":\"private-test\",\"track\":\"x\",\"vehicle\":\"x\"}" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["id"])')

# allowlist invariant: shared sessions are exactly the 6 demo files (checked with the service role)
ok "shared set == demo allowlist" "$(curl -s "$SUPABASE_URL/rest/v1/sessions?select=source_file&is_shared=eq.true&order=source_file" "${S[@]}" | python3 -c 'import sys,json;print(",".join(r["source_file"] for r in json.load(sys.stdin)))')" "aim-sample-official-test.xrk,aim-sample-official-tesz.xrz,aim-streettriple-jb-0056.xrk,aim-streettriple-jb-0058.xrk,lmu-imola-2026-02-16.duckdb,lmu-imola-2026-04-13.duckdb"
SH=$(get "sessions?select=id&is_shared=eq.true" | len); ok "sees shared sessions (6)" "$SH" 6
ok "sees no private session" "$(get "sessions?select=id&id=eq.$PRIV" | len)" 0
ok "sees only shared sessions overall" "$(get "sessions?select=id" | len)" 6
for t in laps braking_zones corners lap_summary; do
  [ "$(get "$t?select=*&limit=1" | len)" = 1 ] && echo "PASS reads $t" || { echo "FAIL reads $t"; fail=1; }; done
ok "reads samples" "$(get "samples?select=i&limit=5" | len)" 5
SID=$(get "sessions?select=id&source_file=like.lmu-imola-2026-04*" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["id"])')
LAP=$(get "laps?select=id&session_id=eq.$SID&lap_number=eq.3" | python3 -c 'import sys,json;print(json.load(sys.stdin)[0]["id"])')
# writes against someone else's rows must fail or touch nothing
code(){ curl -s -o /tmp/rls_body -w '%{http_code}' "$@"; }
c=$(code -X POST "$SUPABASE_URL/rest/v1/sessions" "${U[@]}" "${J[@]}" -d "{\"owner_id\":\"$LOADER_OWNER_ID\",\"device_id\":\"$DEV\",\"source_file\":\"evil\",\"track\":\"x\",\"vehicle\":\"x\"}"); ok "cannot insert session as other owner" "$c" 403
c=$(code -X POST "$SUPABASE_URL/rest/v1/braking_zones" "${U[@]}" "${J[@]}" -d "{\"lap_id\":\"$LAP\",\"zone_index\":99,\"start_i\":0,\"end_i\":1}"); ok "cannot insert zone on shared lap" "$c" 403
c=$(code -X POST "$SUPABASE_URL/rest/v1/samples" "${U[@]}" "${J[@]}" -d "{\"lap_id\":\"$LAP\",\"i\":99999,\"t\":0,\"dist\":0,\"speed\":0,\"acc_lat\":0,\"acc_long\":0}"); ok "cannot insert sample on shared lap" "$c" 403
for m in "PATCH sessions?id=eq.$SID {\"is_shared\":false}" "PATCH sessions?id=eq.$SID {\"track\":\"pwn\"}" "PATCH laps?id=eq.$LAP {\"lap_time_s\":1}" "DELETE sessions?id=eq.$SID" "DELETE laps?id=eq.$LAP" "DELETE samples?lap_id=eq.$LAP"; do
  set -- $m; meth=$1; path=$2; body=${3:-}
  n=$(curl -s -X "$meth" "$SUPABASE_URL/rest/v1/$path" "${U[@]}" "${J[@]}" -H 'Prefer: return=representation' ${body:+-d "$body"} | len)
  [ "$n" = "ERR:42501" ] && n=0   # UPDATE privilege revoked on child tables (007000): denied outright
  ok "$meth $path affects 0 rows" "$n" 0; done
ok "shared lap still intact" "$(curl -s "$SUPABASE_URL/rest/v1/laps?select=id&id=eq.$LAP" "${S[@]}" | len)" 1
# RPCs work for non-owner on shared data, and refuse private data
rpc(){ curl -s -X POST "$SUPABASE_URL/rest/v1/rpc/$1" "${U[@]}" "${J[@]}" -d "$2"; }
ok "list_sessions returns shared only" "$(rpc list_sessions '{}' | python3 -c 'import sys,json;print(len(json.load(sys.stdin)))')" 6
ok "compare_laps works on shared" "$(rpc compare_laps "{\"p_session_id\":\"$SID\",\"p_lap_a\":3,\"p_lap_b\":6}" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("ok" if "corners" in d else d)')" ok
B0=$(curl -s "$SUPABASE_URL/rest/v1/braking_zones?select=id" "${S[@]}" | len)
rpc compute_session_analysis "{\"p_session_id\":\"$SID\"}" >/dev/null
ok "compute_session_analysis by non-owner changes nothing" "$(curl -s "$SUPABASE_URL/rest/v1/braking_zones?select=id" "${S[@]}" | len)" "$B0"
# user's own session: private by default, full control
OWN=$(curl -s -X POST "$SUPABASE_URL/rest/v1/sessions" "${U[@]}" "${J[@]}" -H 'Prefer: return=representation' -d "{\"device_id\":\"$DEV\",\"source_file\":\"mine\",\"track\":\"t\",\"vehicle\":\"v\"}" | python3 -c 'import sys,json;d=json.load(sys.stdin)[0];print(d["id"],d["is_shared"])')
ok "own session private by default" "${OWN#* }" False
curl -s -X DELETE "$SUPABASE_URL/rest/v1/sessions?id=eq.${OWN% *}" "${U[@]}" -o /dev/null
ok "anon denied" "$(curl -s "$SUPABASE_URL/rest/v1/sessions?select=id" "${A[@]}" -H "Authorization: Bearer $SUPABASE_ANON_KEY" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("code"))')" 42501
[ $fail = 0 ] && echo "ALL PASS" || echo "SOME FAILED"; exit $fail
