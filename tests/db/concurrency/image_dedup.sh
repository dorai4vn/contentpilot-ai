#!/usr/bin/env bash
# IPL: concurrent ipl-1.0 attestations of the SAME exact bytes on two different posts of one workspace => exactly one wins;
# repeated attestations of the winner stay idempotent; the loser never gets evidence.
set -euo pipefail
WS=6c000000-0000-0000-0000-000000000001
PROJECT=6c100000-0000-0000-0000-000000000001
CHANNEL=60000000-0000-4000-8000-000000000080
WORKER=00000000-0000-0000-0000-0000000006c3
q() { psql "$TEST_DATABASE_URL" -X -q -At -v ON_ERROR_STOP=1 "$@"; }
as() { printf "set role authenticated;\nselect set_config('request.jwt.claim.sub','%s',false);\n" "$1"; }
mk() {
  q <<SQL
$(as $WORKER)
select public.record_sports_news('$WS','$PROJECT','https://iplconc.example/$1',encode(sha256(convert_to('iplconc-$1','UTF8')),'hex'),8,'IPLC $1','Caption','SVBMLWNvbmM=','RSS',array['$CHANNEL'::uuid]);
SQL
}
attest() {
  q <<SQL
$(as $WORKER)
select public.attest_sports_image('$WS','$1'::uuid,1,'ipl-1.0',sha256(decode('SVBMLWNvbmM=','base64')));
SQL
}
A=$(mk a | tail -1); B=$(mk b | tail -1)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for i in 1 2 3 4 5 6; do ( attest "$A" | tail -1 > "$tmp/a$i"; attest "$B" | tail -1 > "$tmp/b$i" ) & done
wait
rows=$(q -c "select count(*) from contentpilot_private.sports_image_evidence where post_id in ('$A','$B')")
[[ "$rows" == "1" ]] || { echo "ASSERTION FAILED: $rows evidence rows for identical bytes (expected exactly 1)"; exit 1; }
trues=$(cat "$tmp"/a* "$tmp"/b* | grep -c '^t$' || true)
[[ "$trues" == "6" ]] || { echo "ASSERTION FAILED: $trues successful attestations (expected 6 = every retry of the single winner)"; exit 1; }
dups=$(q -c "select count(*) from contentpilot_private.sports_image_skips where post_id in ('$A','$B') and reason_code='image_duplicate'")
[[ "$dups" == "1" ]] || { echo "ASSERTION FAILED: $dups duplicate skip rows (expected 1)"; exit 1; }
echo "  ok - concurrent duplicate attestations: exactly one winner, idempotent retries, loser logged once"
