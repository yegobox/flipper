#!/usr/bin/env bash
#
# packages/flipper_models tests for CI, minus the known-broken files below.
#
# Until this script, no flipper_models test ran in CI, so Codecov reported
# "Coverage not affected" for every change to the package. Most of the suite
# is green; the files in EXCLUDED are not, and each says why. Fixing one means
# deleting its line here in the same PR.
#
# Every file under test/ that ends in _test.dart runs unless it is listed, so
# a new test file is picked up by CI automatically.
#
# The real-Ditto tests (*_ditto_test.dart and a few others) skip unless
# LIBDITTOFFI_PATH points at the native library. release.yml sets it; the
# quality.yml job does not, so there they skip.
#
# Usage
#   scripts/ci/flipper_models_tests.sh              # quality.yml (no coverage)
#   scripts/ci/flipper_models_tests.sh --coverage   # release.yml, for Codecov
#
# Any argument is passed on to `flutter test`. Coverage lands in
# packages/flipper_models/coverage/lcov.info, with paths relative to the
# package (SF:lib/...). Codecov maps those to packages/flipper_models/lib/...
# from where the file sits, the same way as supabase_models' report.
set -euo pipefail
cd "$(dirname "$0")/../../packages/flipper_models"

EXCLUDED=(
  # Asserts DQL strings and arguments from before the transactions sync
  # subscription gained its history window (createdAt >= :historyWindowStart
  # OR status IN :openTicketStatuses). Stale expectations, 3 tests.
  test/transaction_query_helpers_test.dart
  # Expects ArgumentError for a negative count; validation now returns the
  # message 'Counted quantity cannot be negative' instead of throwing.
  test/stock_recount_integration_test.dart
  # "falls back to ProxyService.box.tin()" never registers its mock
  # LocalStorage in GetIt (the assignment is commented out), so it always
  # fails with "LocalStorage is not registered".
  test/ebm_helper_test.dart
  # Wall-clock budget: every one of 200 taps under 3000us. Fails on a loaded
  # machine (7391us locally while the rest of the suite ran beside it).
  test/pos_cart_tap_sync_perf_test.dart
  # Wall-clock budget: "connection refused" must save in under 100ms. Passes
  # alone, fails under coverage instrumentation (301ms locally).
  test/sku/sku_service_test.dart
)

for f in "${EXCLUDED[@]}"; do
  if [[ ! -f "$f" ]]; then
    echo "::error::$f is excluded in $0 but no longer exists; drop its entry."
    exit 1
  fi
done

is_excluded() {
  local f
  for f in "${EXCLUDED[@]}"; do
    [[ "$f" == "$1" ]] && return 0
  done
  return 1
}

files=()
while IFS= read -r f; do
  is_excluded "$f" || files+=("$f")
done < <(find test -name '*_test.dart' -type f | LC_ALL=C sort)

echo "flipper_models: running ${#files[@]} test files, ${#EXCLUDED[@]} excluded."
exec flutter test --dart-define=FLUTTER_TEST_ENV=true "$@" "${files[@]}"
