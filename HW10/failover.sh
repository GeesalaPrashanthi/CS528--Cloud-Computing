#!/usr/bin/env bash
set -euo pipefail
: "${PROJECT:?Set PROJECT}"
: "${REGION:?Set REGION}"
: "${BASE:?Set BASE}"
mkdir -p evidence
victim="$REGION-a"
survivor="$REGION-b"
headers=$(mktemp)
trap 'rm -f "$headers"' EXIT

# Each curl process opens a fresh connection and records its completion time.
sample() {
  local start="$1" elapsed code rc zone
  : >"$headers"
  rc=0
  code=$(curl -sS --connect-timeout 2 --max-time 4 -D "$headers" \
    -o /dev/null -w '%{http_code}' "$BASE/1.html" 2>>evidence/failover-curl-errors.txt) || rc=$?
  zone=$(awk 'tolower($1)=="x-server-zone:" {sub(/\r$/, "", $2); print $2}' "$headers")
  elapsed=$(( $(date +%s) - start ))
  printf '%s,%s,%s,%s\n' "$elapsed" "$rc" "$code" "$zone"
}

columns=elapsed_seconds,curl_exit,http_status,zone
: > evidence/failover-curl-errors.txt
{
  echo "$columns"
  baseline=$(date +%s)
  for _ in {1..20}; do sample "$baseline"; done
} | tee evidence/baseline.csv
for zone in "$victim" "$survivor"; do
  if ! awk -F, -v zone="$zone" '$2==0 && $3==200 && $4==zone {seen=1} END {exit !seen}' evidence/baseline.csv; then
    echo "Baseline did not observe HTTP 200 from $zone. Check both backends and retry." >&2
    exit 1
  fi
done

start=$(date +%s)
echo "Stop requested at $(date -u +%FT%TZ) for hw10-web-$victim" | tee evidence/stop.txt
gcloud compute instances stop "hw10-web-$victim" --project "$PROJECT" --zone "$victim" \
  --quiet >>evidence/stop.txt 2>&1 &
stop_pid=$!
{
  echo "$columns"
  while (( $(date +%s) - start < 75 )); do
    sample "$start"
    sleep 1
  done
} | tee evidence/failover.csv
wait "$stop_pid"
gcloud compute backend-services get-health hw10-web --project "$PROJECT" --region "$REGION" \
  | tee evidence/health-after-stop.txt

awk -F, -v zone="$survivor" '
  NR == 1 {next}
  $2 == 28 {timeouts++}
  $2 != 0 && $2 != 28 {transport++}
  $2 == 0 && $3 != 200 {http++}
  $2 == 0 && $3 == 200 && $4 == zone {
    total_success++
    if (!streak++) start=$1
    next
  }
  {streak=0}
  END {
    printf "Timeouts: %d\nOther transport errors: %d\nHTTP errors: %d\nSurvivor HTTP 200s: %d\n", timeouts, transport, http, total_success
    if (streak >= 5) {
      printf "First response in final %d-probe survivor-only streak: %d s after stop request\n", streak, start
      printf "60-second target: %s\n", (start <= 60 ? "met" : "missed")
    } else print "No final survivor-only streak of at least five probes"
  }
' evidence/failover.csv | tee evidence/failover-summary.txt
