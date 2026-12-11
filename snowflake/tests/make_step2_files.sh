#!/usr/bin/env bash
# Writes the small files that test_step2.sql uploads and loads, into the folder given.
# snowflake/run_step2.sh calls it with a temporary folder and deletes the folder afterwards.
#
# Every value is made up. The tickers start with ZZT, so no file can be mistaken for real data.
# The files are made here rather than in SQL because SQL can't write a broken gzip file, and
# because PUT is how the pipeline delivers its own files.
#
# Usage: snowflake/tests/make_step2_files.sh <folder>
set -euo pipefail

if [[ $# -ne 1 || ! -d "$1" ]]; then
  echo "Usage: $0 <existing folder>" >&2
  exit 1
fi
out="$1"

# gzip -n leaves out the name and time, so the same text always gives the same bytes.
gz() {
  gzip -n -c > "$out/$1"
}

header="ticker,price_date,open,high,low,close,adj_close,volume"

# Three tickers in the fetcher's column order. The numbers are written the way the fetcher
# writes them, so the test can check that bronze keeps the text exactly.
printf '%s\n' \
  "$header" \
  "ZZTA,2026-09-04,100.5,102.25,99.75,101.25,100.98765432101234,1200" \
  "ZZTB,2026-09-04,20.0,20.5,19.5,20.25,20.25,0" \
  "ZZTC,2026-09-04,3.1,3.2,3.0,3.15,3.15,300" | gz prices_good.csv.gz

# The same columns in another order: bronze must match them by name.
printf '%s\n' \
  "volume,close,ticker,adj_close,price_date,low,high,open" \
  "400,4.25,ZZTD,4.2,2026-09-04,4.0,4.5,4.1" | gz prices_reordered.csv.gz

# A date that isn't a date: bronze must keep it as text, for silver to reject.
printf '%s\n' \
  "$header" \
  "ZZTE,2026-13-45,5.0,5.5,4.5,5.25,5.25,500" | gz prices_bad_date.csv.gz

# A full row, then a row cut short after its third field. Snowflake skips the whole file.
printf '%s\n' \
  "$header" \
  "ZZTF,2026-09-04,6.0,6.5,5.5,6.25,6.25,600" \
  "ZZTG,2026-09-04,7.0" | gz prices_short_row.csv.gz

# Only the header row, like the usual day's flags file.
printf '%s\n' "$header" | gz prices_header_only.csv.gz

# A file cut off partway through, like an upload that stopped. It holds 500 rows before it's
# cut, so the cut falls inside the compressed data rather than in gzip's own header.
{
  printf '%s\n' "$header"
  for i in $(seq 1 500); do
    printf 'ZZT%03d,2026-09-04,%d.5,%d.75,%d.25,%d.5,%d.5,%d\n' "$i" "$i" "$i" "$i" "$i" "$i" "$((i * 100))"
  done
} | gzip -n -c > "$out/prices_full.tmp"
size=$(wc -c < "$out/prices_full.tmp" | tr -d ' ')
head -c "$((size / 2))" "$out/prices_full.tmp" > "$out/prices_corrupt.csv.gz"
rm "$out/prices_full.tmp"

# Two JSON records, one per line, as the CRM sends them.
printf '%s\n' \
  '{"client_id":"ZZTEST-C1","status":"ACTIVE","tags":["test"]}' \
  '{"client_id":"ZZTEST-C2","status":"CLOSED","tags":[]}' | gz clients_good.json.gz

# A good record, then a record cut off partway: the whole file must be skipped.
printf '%s\n' \
  '{"client_id":"ZZTEST-C3","status":"ACTIVE","tags":[]}' \
  '{"client_id":"ZZTEST-C4","status":' | gz clients_malformed.json.gz

# No records at all: the gzip of nothing, as the CRM writes on a day when no record changed.
printf '' | gz clients_empty.json.gz

ls "$out"
