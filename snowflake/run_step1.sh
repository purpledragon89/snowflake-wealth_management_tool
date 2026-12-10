#!/usr/bin/env bash
# Runs the step 1 scripts in order, then the step 1 test, or only the test. Safe to rerun.
# Ends with the test's counts and any WARN lines the scripts reported.
#
# Usage: snowflake/run_step1.sh <email>
#        snowflake/run_step1.sh --test-only
#   <email>      your verified email address in Snowflake, for budget alerts. It's passed to
#                Snowflake at run time and never written to a file.
#   --test-only  skips the scripts and runs only the test, for when only the test changed.
#
# Uses the Snowflake CLI connection named in $SNOWFLAKE_CONN, or wealth_admin, and the
# public keys that snowflake/make_keys.sh made.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <your verified email address, for budget alerts>" >&2
  echo "       $0 --test-only" >&2
  exit 1
fi
test_only=false
admin_email=""
if [[ "$1" == "--test-only" ]]; then
  test_only=true
else
  admin_email="$1"
fi
conn="${SNOWFLAKE_CONN:-wealth_admin}"
key_dir="${SNOWFLAKE_KEY_DIR:-$HOME/.snowflake/keys}"
base_dir="$(cd "$(dirname "$0")" && pwd)"
script_dir="$base_dir/platform"
test_dir="$base_dir/tests"

command -v snow >/dev/null || {
  echo "Snowflake CLI not found. Install it with: uv tool install snowflake-cli" >&2
  exit 1
}

# A public key without its header and footer lines, on one line.
public_key() {
  local file="$key_dir/$1.pub"
  if [[ ! -f "$file" ]]; then
    echo "Missing $file. Run snowflake/make_keys.sh first." >&2
    return 1
  fi
  grep -v -- '-----' "$file" | tr -d '\n'
}

# Every script's output goes to setup_log, so the summary can list its WARN lines: problems
# a script reported without stopping, such as budget alerts it couldn't set.
setup_log="$(mktemp "${TMPDIR:-/tmp}/step1_setup.XXXXXX")"
test_log="$(mktemp "${TMPDIR:-/tmp}/step1_test.XXXXXX")"
trap 'rm -f "$setup_log" "$test_log"' EXIT

run() {
  local script="$1"
  shift
  echo
  echo "== $script"
  snow sql -c "$conn" -f "$script_dir/$script" "$@" | tee -a "$setup_log"
}

# The output can include the text of a script block, which has the same markers inside SQL
# strings, as in RETURN 'WARN: ...'. A result never has a quote just before its marker, so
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
  ingest_key=$(public_key svc_ingest)
  transform_key=$(public_key svc_transform)
  search_key=$(public_key svc_search)
  drafting_key=$(public_key svc_drafting)

  run 01_account.sql
  run 02_roles_and_users.sql \
    -D "ingest_key=$ingest_key" \
    -D "transform_key=$transform_key" \
    -D "search_key=$search_key" \
    -D "drafting_key=$drafting_key"
  run 03_warehouses.sql
  run 04_databases.sql
  run 05_governance.sql
  run 06_grants.sql
  run 07_account_after.sql -D "admin_email=$admin_email"
fi

echo
echo "== test_step1.sql"
if ! snow sql -c "$conn" -f "$test_dir/test_step1.sql" | tee "$test_log"; then
  echo >&2
  echo "The test stopped at a statement that errored (see above). Fix the cause and rerun." >&2
  show_warnings
  exit 1
fi

passed=$(results PASS "$test_log" | wc -l | tr -d ' ')
failed=$(results FAIL "$test_log" | wc -l | tr -d ' ')
show_warnings
echo
if [[ "$failed" -gt 0 ]]; then
  echo "Step 1 test: $failed failed, $passed passed. The failures:" >&2
  results FAIL "$test_log" >&2
  exit 1
fi
echo "Step 1 test: all $passed checks passed."
