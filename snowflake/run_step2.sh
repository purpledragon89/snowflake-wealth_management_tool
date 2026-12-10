#!/usr/bin/env bash
# Runs the step 2 scripts in order, then the step 2 test, or only the test. Safe to rerun.
# Ends with the test's counts and any WARN lines the scripts reported.
#
# Usage: snowflake/run_step2.sh
#        snowflake/run_step2.sh --test-only
#   --test-only  skips the scripts and runs only the test, for when only the test changed.
#
# Uses the Snowflake CLI connection named in $SNOWFLAKE_CONN, or wealth_admin, and the
# Marketplace database named in $MARKETPLACE_DB, or SNOWFLAKE_CURATED_DATA_FREE.
# Step 1 must have run first. Later steps of step 2 add their scripts here: the mappings come
# with step 12.
set -euo pipefail

test_only=false
if [[ $# -eq 1 && "$1" == "--test-only" ]]; then
  test_only=true
elif [[ $# -ne 0 ]]; then
  echo "Usage: $0 [--test-only]" >&2
  exit 1
fi
conn="${SNOWFLAKE_CONN:-wealth_admin}"
marketplace_db="${MARKETPLACE_DB:-SNOWFLAKE_CURATED_DATA_FREE}"
base_dir="$(cd "$(dirname "$0")" && pwd)"
repo_dir="$(dirname "$base_dir")"
test_dir="$base_dir/tests"
universe_file="$repo_dir/dbt/seeds/universe.csv"

command -v snow >/dev/null || {
  echo "Snowflake CLI not found. Install it with: uv tool install snowflake-cli" >&2
  exit 1
}
if [[ ! -f "$universe_file" ]]; then
  echo "Missing $universe_file, which the test reads for the number of tickers." >&2
  exit 1
fi
# The tickers in the universe: every line after the header that isn't empty.
universe_size=$(tail -n +2 "$universe_file" | grep -c .)

# Every script's output goes to setup_log, so the summary can list its WARN lines.
setup_log="$(mktemp "${TMPDIR:-/tmp}/step2_setup.XXXXXX")"
test_log="$(mktemp "${TMPDIR:-/tmp}/step2_test.XXXXXX")"
files_dir="$(mktemp -d "${TMPDIR:-/tmp}/step2_files.XXXXXX")"
trap 'rm -rf "$setup_log" "$test_log" "$files_dir"' EXIT

run() {
  local script="$1"
  shift
  echo
  echo "== ${script#"$base_dir"/}"
  snow sql -c "$conn" -f "$script" "$@" | tee -a "$setup_log"
}

# The output can include the text of a script block, which has the same markers inside SQL
# strings, as in RETURN 'PASS: ...'. A result never has a quote just before its marker, so
# these patterns skip the SQL text and match results only.
results() {
  grep -E "(^|[^'])$1:" "$2" || true
}

show_warnings() {
  local warned
  warned=$(results WARN "$setup_log" | wc -l | tr -d ' ')
  if [[ "$warned" -gt 0 ]]; then
    echo >&2
    echo "Setup reported $warned warnings, which need your attention:" >&2
    results WARN "$setup_log" >&2
  fi
}

if [[ "$test_only" == false ]]; then
  run "$base_dir/platform/08_marketplace.sql" -D "marketplace_db=$marketplace_db"
  run "$base_dir/bronze/custodian.sql"
  run "$base_dir/bronze/crm.sql"
  run "$base_dir/bronze/compliance.sql"
  run "$base_dir/bronze/yahoo.sql"
  run "$base_dir/bronze/load_audit.sql"
fi

echo
echo "== test files"
bash "$test_dir/make_step2_files.sh" "$files_dir"

echo
echo "== tests/test_step2.sql"
if ! snow sql -c "$conn" -f "$test_dir/test_step2.sql" \
    -D "marketplace_db=$marketplace_db" \
    -D "files_dir=$files_dir" \
    -D "universe_size=$universe_size" | tee "$test_log"; then
  echo >&2
  echo "The test stopped at a statement that errored (see above). Fix the cause and rerun." >&2
  show_warnings
  exit 1
fi

passed=$(results PASS "$test_log" | wc -l | tr -d ' ')
failed=$(results FAIL "$test_log" | wc -l | tr -d ' ')
skipped=$(results SKIP "$test_log" | wc -l | tr -d ' ')
show_warnings
echo
if [[ "$failed" -gt 0 ]]; then
  echo "Step 2 test: $failed failed, $passed passed, $skipped skipped. The failures:" >&2
  results FAIL "$test_log" >&2
  exit 1
fi
echo "Step 2 test: all $passed checks passed, $skipped skipped until the price history is loaded."
