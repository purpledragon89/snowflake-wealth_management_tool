#!/usr/bin/env bash
# Runs the step 3 script, then the step 3 test, or only the test. Safe to rerun.
# Ends with the test's counts and any WARN lines the script reported.
#
# Usage: snowflake/run_step3.sh
#        snowflake/run_step3.sh --test-only
#   --test-only  skips the script and runs only the test, for when only the test changed.
#
# The script makes GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS, which reads only the access mappings, so it
# can run before dbt builds anything; dbt's unmapped_households_is_empty test reads it. The test's
# silver, gold and AML checks SKIP until dbt has built their objects, so rerun it with
# --test-only after each build.
#
# Uses the Snowflake CLI connection named in $SNOWFLAKE_CONN, or wealth_admin.
# Steps 1 and 2 must have run first.
set -euo pipefail

mode=all
if [[ $# -eq 1 && "$1" == "--test-only" ]]; then
  mode=test
elif [[ $# -ne 0 ]]; then
  echo "Usage: $0 [--test-only]" >&2
  exit 1
fi
conn="${SNOWFLAKE_CONN:-wealth_admin}"
base_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$base_dir/tests"

command -v snow >/dev/null || {
  echo "Snowflake CLI not found. Install it with: uv tool install snowflake-cli" >&2
  exit 1
}

# Every script's output goes to setup_log, so the summary can list its WARN lines.
setup_log="$(mktemp "${TMPDIR:-/tmp}/step3_setup.XXXXXX")"
test_log="$(mktemp "${TMPDIR:-/tmp}/step3_test.XXXXXX")"
trap 'rm -f "$setup_log" "$test_log"' EXIT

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

if [[ "$mode" == all ]]; then
  run "$base_dir/silver/mapped_households.sql"
fi

echo
echo "== tests/test_step3.sql"
if ! snow sql -c "$conn" -f "$test_dir/test_step3.sql" | tee "$test_log"; then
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
  echo "Step 3 test: $failed failed, $passed passed, $skipped skipped. The failures:" >&2
  results FAIL "$test_log" >&2
  exit 1
fi
echo "Step 3 test: all $passed checks passed, $skipped skipped until their objects are built."
