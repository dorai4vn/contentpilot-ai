#!/usr/bin/env bash
# FN11-B2: concurrent Auto claims of one attested RSS post produce exactly one delivery; unattested posts never claim.
set -euo pipefail
WS=6c000000-0000-0000-0000-000000000001
PROJECT=6c100000-0000-0000-0000-000000000001
CHANNEL=60000000-0000-4000-8000-000000000080
WORKER=00000000-0000-0000-0000-0000000006c3
OWNER=00000000-0000-0000-0000-0000000006c1
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }

q -o /dev/null -c "update contentpilot_private.sports_auto_publish_deliveries set slot = slot + 3000000"
QUOTA=$(q -c "select count(*) + 20 from contentpilot_private.sports_auto_publish_deliveries d where (d.started_at at time zone 'Asia/Dubai')::date=(clock_timestamp() at time zone 'Asia/Dubai')::date")
q -o /dev/null <<SQL
$(as $OWNER)
select public.set_sports_automation_mode('$WS','$PROJECT','$CHANNEL','auto',$QUOTA);
SQL
mk() {
  q <<SQL
$(as $WORKER)
select public.record_sports_news_assessment('$WS','$PROJECT','https://imgconc.example/$1',encode(sha256(convert_to('imgconc-$1','UTF8')),'hex'),9,'IC $1','Caption',$2,'T',
  array['$CHANNEL'::uuid], jsonb_build_object('publishedAt',clock_timestamp(),'rubricVersion','sports-v2','decision','threshold_met'));
SQL
}
claim() {
  q <<SQL
$(as $WORKER)
select count(*) from public.claim_sports_auto_publish('$WS','$PROJECT','$CHANNEL','$1'::uuid);
SQL
}
GOOD=$(mk good "'aW1hZ2U='" | tail -1)
BAD=$(mk bad "'aW1hZ2UyCg=='" | tail -1)
q -o /dev/null <<SQL
$(as $WORKER)
select public.attest_sports_image('$WS','$GOOD'::uuid,1,'fn11-a3e.1',sha256(decode('aW1hZ2U=','base64')));
SQL
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for i in 1 2 3 4 5 6; do ( claim "$GOOD" | tail -1 > "$tmp/g$i"; claim "$BAD" | tail -1 > "$tmp/b$i" ) & done
wait
good=$(cat "$tmp"/g* | paste -sd+ | bc); bad=$(cat "$tmp"/b* | paste -sd+ | bc)
[[ "$good" == "1" ]] || { echo "ASSERTION FAILED: attested post claimed $good times (expected exactly 1)"; exit 1; }
[[ "$bad" == "0" ]] || { echo "ASSERTION FAILED: unattested post claimed $bad times (expected 0)"; exit 1; }
echo "  ok - concurrent claims: attested post claimed once, unattested never"
