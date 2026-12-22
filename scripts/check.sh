#!/bin/bash
# Runs what a change has to pass before it is merged. `scripts/check.sh --help` lists the steps and options.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASELINE="$ROOT/scripts/test-baseline.txt"
ALL_STEPS="selftest project core app scenarios bench ios"
SLOW_CORE_SUITES="MemoryFootprintTests"

usage() {
  cat <<'EOF'
usage: scripts/check.sh [options]

Runs the checks a change has to pass before it is merged, one step at a time,
and stops at the first step that fails.

Steps:
  selftest   test this script's own test counting
  project    regenerate the Xcode project with XcodeGen
  core       build ParolaCore and run its whole test suite
  app        build the Mac app and run its whole test suite (15 to 20 minutes)
  scenarios  run scripts/scenarios.sh --mock against a test-mode build of the app
  bench      run the accuracy bench's Python tests
  ios        build ParolaCore and ParolaDictation for iOS, then the iPhone and
             iPad app, and run its tests on an iPhone Simulator (only with --ios);
             a Mac that can't run them stops it before the builds, and a test
             launch still running after 10 minutes (IOS_TESTS_TIME_LIMIT, in
             seconds) fails it

Options:
  --quick             build ParolaCore and run its tests without the slow suites;
                      the pre-commit hook runs this
  --only STEPS        run only these steps, comma-separated: --only core,app
  --skip STEPS        leave these steps out: --skip scenarios
  --suites "A B"      run only these app test suites; a nested one is Parent/Child
  --ios               add the ios step
  --derived-data DIR  build the app in DIR instead of Xcode's default place
  --update-baseline   write the test counts of the steps that ran to
                      scripts/test-baseline.txt instead of comparing them
  -h, --help          show this help

A step fails on a compiler warning in Parola's own sources, on a failing test,
and when it runs fewer tests or suites than scripts/test-baseline.txt records.
Swift files changed since the branch left main are recompiled, so their
warnings show again in an incremental build.

XCODEBUILD_FLAGS in the environment is passed to every xcodebuild of the app
and of the iOS step, for example XCODEBUILD_FLAGS=CODE_SIGNING_ALLOWED=NO.
EOF
}

# MARK: - Counting

# Prints "<tests> <suites>" summed over every Swift Testing run in the log, or nothing if none finished.
swift_testing_counts() {
  awk 'match($0, /Test run with [0-9]+ tests?( in [0-9]+ suites?)?/) {
         split(substr($0, RSTART, RLENGTH), word, " ")
         tests += word[4]; suites += word[7]; runs++
       }
       END { if (runs) print tests, suites + 0 }' "$1"
}

# Prints "<tests> <suites>" for a verbose unittest run, counting each TestCase class as a suite.
unittest_counts() {
  awk '/^Ran [0-9]+ tests? in / { tests += $2; runs++ }
       / \.\.\. / && match($0, /^[A-Za-z0-9_]+ \([A-Za-z0-9_.]+\)/) {
         name = substr($0, RSTART, RLENGTH); sub(/^[^(]*\(/, "", name); sub(/\)$/, "", name)
         sub("\\." $1 "$", "", name)
         if (!(name in seen)) { seen[name] = 1; suites++ }
       }
       END { if (runs) print tests, suites + 0 }' "$1"
}

# Prints how many test cases of one suite, named as -only-testing names it, are in the JSON that
# `xcresulttool get test-results tests` prints.
suite_case_count() {
  awk -v prefix="\"nodeIdentifier\" : \"$2/" 'index($0, prefix) { n++ } END { print n + 0 }' "$1"
}

# Prints the identifier of the first iPhone of the newest iOS runtime in the list `xcrun simctl list devices available` prints, or nothing.
first_iphone() {
  awk 'BEGIN { best = -1 }
       /^-- / { runtime = ($0 ~ /^-- iOS [0-9]/) ? $3 : ""; next }
       runtime != "" && /^ +iPhone / && match($0, /\([0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+-[0-9A-F]+\)/) {
         split(runtime, version, ".")
         rank = version[1] * 1000000 + version[2] * 1000 + version[3]
         if (rank > best) { best = rank; id = substr($0, RSTART + 1, RLENGTH - 2) }
       }
       END { if (best >= 0) print id }' "$1"
}

# Runs a command with its output in a file and stops it once it has run for `limit` seconds: returns 124 then, else the command's own status.
run_limited() {
  local limit="$1" log="$2" pid watcher status marker
  shift 2
  marker="$(mktemp "${TMPDIR:-/tmp}/parola-limit.XXXXXX")"
  rm -f "$marker"
  "$@" >"$log" 2>&1 &
  pid=$!
  (
    exec 2>/dev/null
    sleep "$limit"
    kill -0 "$pid" 2>/dev/null || exit 0
    : >"$marker"
    pkill -TERM -P "$pid" 2>/dev/null
    kill "$pid" 2>/dev/null
  ) &
  watcher=$!
  { wait "$pid"; status=$?; } 2>/dev/null
  pkill -P "$watcher" 2>/dev/null
  kill "$watcher" 2>/dev/null
  { wait "$watcher"; } 2>/dev/null
  if [ -e "$marker" ]; then
    rm -f "$marker"
    return 124
  fi
  return "$status"
}

# Prints "<tests> <suites>" from the baseline line for a key, or nothing.
baseline_counts() {
  [ -f "$1" ] && awk -v key="$2" '$1 == key { print $2, $3; exit }' "$1"
}

# Succeeds when either count is below its baseline.
below_baseline() {
  [ "$1" -lt "$3" ] || [ "$2" -lt "$4" ]
}

# Rewrites the baseline file with the "<key> <tests> <suites>" lines in the counts file, keeping every other line.
write_baseline() {
  local baseline="$1" counts="$2" merged
  merged="$(mktemp)"
  touch "$baseline"
  awk 'NR == FNR { if (!($1 in line)) order[++n] = $1; line[$1] = $0; next }
       ($1 in line) { print line[$1]; done[$1] = 1; next }
       { print }
       END { for (i = 1; i <= n; i++) if (!(order[i] in done)) print line[order[i]] }' "$counts" "$baseline" >"$merged"
  mv "$merged" "$baseline"
}

# MARK: - Output

say() { printf '   %s\n' "$*"; }

elapsed() {
  local seconds=$(($(date +%s) - $1))
  if [ "$seconds" -lt 60 ]; then echo "${seconds} s"; else echo "$((seconds / 60)) min $((seconds % 60)) s"; fi
}

ESC="$(printf '\033')"

# The log without the colours and links swift build writes even into a file.
plain() {
  sed -e "s/${ESC}\][^${ESC}]*${ESC}\\\\//g" -e "s/${ESC}\[[0-9;]*[A-Za-z]//g" "$1"
}

show_problems() {
  local found
  found="$(plain "$1" | grep -E '(error|warning): |✘|^(FAIL|ERROR): |^Traceback|\*\* .*FAILED \*\*' | grep -v '^◇' | awk '!seen[$0]++ { print; if (++shown == 40) exit }')"
  if [ -n "$found" ]; then printf '%s\n' "$found"; else plain "$1" | tail -25; fi
  say "full log: $1"
}

own_warnings() {
  plain "$1" |
    awk -v root="$ROOT/" '(index($0, root) == 1 || /^macro expansion /) && index($0, ": warning:") &&
                          !index($0, "/.build/") && !index($0, "/SourcePackages/") && !index($0, "/DerivedData/")' |
    sed -E 's/ \[#[A-Za-z]+\]$//' | sort -u
}

fails_on_warnings() {
  local warnings
  warnings="$(own_warnings "$1")"
  [ -z "$warnings" ] && return 1
  printf '%s\n' "$warnings"
  say "$(printf '%s\n' "$warnings" | wc -l | tr -d ' ') compiler warning(s) in Parola's sources"
}

fails_on_failed_run() {
  grep -q 'Test run with .* failed after' "$1" || return 1
  show_problems "$1"
}

fails_on_traceback() {
  grep -q '^Traceback (most recent call last)' "$1" || return 1
  show_problems "$1"
}

# Prints the counts, records them for --update-baseline, and fails when they drop below the baseline.
check_counts() {
  local key="$1" label="$2" tests suites expected_tests expected_suites
  read -r tests suites <<<"$3"
  tests="${tests:-0}" suites="${suites:-0}"
  say "$label: $tests tests in $suites suites"
  if [ "$tests" -eq 0 ]; then
    say "no tests ran"
    return 1
  fi
  echo "$key $tests $suites" >>"$LOGS/counts"
  [ -n "$UPDATE" ] && return 0
  read -r expected_tests expected_suites <<<"$(baseline_counts "$BASELINE" "$key")"
  [ -z "$expected_tests" ] && return 0
  if below_baseline "$tests" "$suites" "$expected_tests" "$expected_suites"; then
    say "the baseline is $expected_tests tests in $expected_suites suites (scripts/test-baseline.txt): some tests no longer run"
    say "if you removed them on purpose, run scripts/check.sh --update-baseline"
    return 1
  fi
  if [ "$tests" -gt "$expected_tests" ] || [ "$suites" -gt "$expected_suites" ]; then
    echo "$key $tests $suites" >>"$LOGS/rose"
  fi
  return 0
}

# MARK: - Steps

xcodebuild_app() {
  local derived=() extra=()
  [ -n "$DERIVED_DATA" ] && derived=(-derivedDataPath "$DERIVED_DATA")
  read -r -a extra <<<"${XCODEBUILD_FLAGS:-}"
  xcodebuild -project "$ROOT/ParolaApp/ParolaApp.xcodeproj" -scheme ParolaApp -configuration Debug \
    -destination 'platform=macOS' ${derived[@]+"${derived[@]}"} ${extra[@]+"${extra[@]}"} "$@"
}

app_derived_data() {
  if [ -n "$DERIVED_DATA" ]; then
    echo "$DERIVED_DATA"
    return
  fi
  xcodebuild_app -showBuildSettings 2>/dev/null |
    awk -F ' = ' '$1 ~ / BUILD_DIR$/ { sub(/\/Build\/Products$/, "", $2); print $2; exit }'
}

check_strings() {
  local log="$LOGS/strings-$1.log"
  python3 -I "$ROOT/scripts/check-strings.py" "$1" "$2" >"$log" 2>&1 || { say "texts without a translation:"; cat "$log"; return 1; }
  say "$(tail -1 "$log")"
}

step_selftest() {
  local log="$LOGS/selftest.log"
  bash "$ROOT/scripts/check-test.sh" >"$log" 2>&1 || { show_problems "$log"; return 1; }
  say "$(tail -1 "$log")"
}

step_project() {
  local log="$LOGS/project.log"
  (cd "$ROOT/ParolaApp" && xcodegen generate) >"$log" 2>&1 || { show_problems "$log"; return 1; }
}

step_core() {
  local build="$LOGS/core-build.log" tests="$LOGS/core-tests.log" slow="$LOGS/core-slow.log" skip=()
  for suite in $SLOW_CORE_SUITES; do skip+=(--skip "$suite"); done
  (cd "$ROOT/ParolaCore" && swift build --build-tests) >"$build" 2>&1 || { show_problems "$build"; return 1; }
  fails_on_warnings "$build" && return 1
  (cd "$ROOT/ParolaCore" && swift test --skip-build ${skip[@]+"${skip[@]}"}) >"$tests" 2>&1 || { show_problems "$tests"; return 1; }
  fails_on_failed_run "$tests" && return 1
  check_counts core "core" "$(swift_testing_counts "$tests")" || return 1
  [ -n "$QUICK" ] && return 0
  (cd "$ROOT/ParolaCore" && swift test --skip-build --filter "$(echo $SLOW_CORE_SUITES | tr ' ' '|')") >"$slow" 2>&1 ||
    { show_problems "$slow"; return 1; }
  fails_on_failed_run "$slow" && return 1
  check_counts core-slow "core, slow suites" "$(swift_testing_counts "$slow")"
}

step_app() {
  local log="$LOGS/app.log" results="$LOGS/app.xcresult" only=() tests suites n
  for suite in $SUITES; do only+=("-only-testing:ParolaAppTests/$suite"); done
  xcodebuild_app test -resultBundlePath "$results" ${only[@]+"${only[@]}"} >"$log" 2>&1
  local status=$?
  fails_on_warnings "$log" && return 1
  if [ $status -ne 0 ] || ! grep -q '\*\* TEST SUCCEEDED \*\*' "$log"; then
    show_problems "$log"
    return 1
  fi
  check_strings mac "$(app_derived_data)" || return 1
  if [ -z "$SUITES" ]; then
    check_counts app "app" "$(swift_testing_counts "$log")"
    return
  fi
  read -r tests suites <<<"$(swift_testing_counts "$log")"
  say "app, named suites only: ${tests:-0} tests in ${suites:-0} suites"
  xcrun xcresulttool get test-results tests --path "$results" >"$LOGS/app-tests.json" 2>&1 ||
    { show_problems "$LOGS/app-tests.json"; return 1; }
  for suite in $SUITES; do
    n="$(suite_case_count "$LOGS/app-tests.json" "$suite")"
    say "$suite: $n tests"
    [ "$n" -gt 0 ] || { say "no tests ran in $suite: check the name (a nested suite is Parent/Child)"; return 1; }
  done
}

step_scenarios() {
  local log="$LOGS/scenarios.log" derived
  derived="$(app_derived_data)"
  [ -n "$derived" ] || { say "could not find the app's DerivedData folder"; return 1; }
  "$ROOT/scripts/scenarios.sh" --mock --derived-data "$derived" >"$log" 2>&1 || { show_problems "$log"; return 1; }
  fails_on_failed_run "$log" && return 1
  check_counts scenarios "scenarios" "$(swift_testing_counts "$log")"
}

step_bench() {
  local log="$LOGS/bench.log"
  (cd "$ROOT" && python3 -I -m unittest discover -s bench/tests -t bench -v) >"$log" 2>&1 || { show_problems "$log"; return 1; }
  fails_on_traceback "$log" && return 1
  check_counts bench "bench" "$(unittest_counts "$log")"
}

# Sets SIMULATOR to the iPhone the tests run on, or says why this Mac can't run them.
ios_test_device() {
  # With developer mode off a Simulator test launch waits on a password dialog and never returns.
  if ! DevToolsSecurity -status 2>&1 | grep -q enabled; then
    say "the iOS tests can't start while developer mode is off: turn it on once with sudo DevToolsSecurity -enable"
    return 1
  fi
  xcrun simctl list devices available >"$LOGS/ios-simulators.txt" 2>&1
  SIMULATOR="$(first_iphone "$LOGS/ios-simulators.txt")"
  [ -n "$SIMULATOR" ] || { say "no iPhone Simulator is installed: add one in Xcode's Settings, under Components"; return 1; }
}

step_ios() {
  local derived=() app_derived=() extra=() log limit="${IOS_TESTS_TIME_LIMIT:-600}" status
  ios_test_device || return 1
  if [ -n "$DERIVED_DATA" ]; then
    derived=(-derivedDataPath "$DERIVED_DATA-iOS")
    app_derived=(-derivedDataPath "$DERIVED_DATA-iOSApp")
  fi
  read -r -a extra <<<"${XCODEBUILD_FLAGS:-}"
  for scheme in ParolaCore ParolaDictation; do
    log="$LOGS/ios-$scheme.log"
    (cd "$ROOT/ParolaCore" && xcodebuild -scheme "$scheme" -destination 'generic/platform=iOS' \
      ${derived[@]+"${derived[@]}"} ${extra[@]+"${extra[@]}"} build) >"$log" 2>&1 || { show_problems "$log"; return 1; }
    say "$scheme builds for iOS"
  done
  log="$LOGS/ios-project.log"
  (cd "$ROOT/ParolaiOS" && xcodegen generate) >"$log" 2>&1 || { show_problems "$log"; return 1; }
  log="$LOGS/ios-app.log"
  xcodebuild -project "$ROOT/ParolaiOS/ParolaiOS.xcodeproj" -scheme ParolaiOS -configuration Debug \
    -destination 'generic/platform=iOS Simulator' ARCHS=arm64 \
    ${app_derived[@]+"${app_derived[@]}"} ${extra[@]+"${extra[@]}"} build-for-testing >"$log" 2>&1 ||
    { show_problems "$log"; return 1; }
  fails_on_warnings "$log" && return 1
  say "the iPhone and iPad app and its tests build for the Simulator"
  if [ -n "$DERIVED_DATA" ]; then check_strings ios "$DERIVED_DATA-iOSApp" || return 1; fi
  log="$LOGS/ios-tests.log"
  run_limited "$limit" "$log" xcodebuild -project "$ROOT/ParolaiOS/ParolaiOS.xcodeproj" -scheme ParolaiOS -configuration Debug \
    -destination "id=$SIMULATOR" ARCHS=arm64 \
    ${app_derived[@]+"${app_derived[@]}"} ${extra[@]+"${extra[@]}"} test-without-building
  status=$?
  if [ $status -eq 124 ]; then
    say "the test launch stalled: the tests had not finished after $limit s (a Simulator that won't boot, or a dialog waiting for an answer)"
    plain "$log" | tail -10
    say "full log: $log"
    return 1
  fi
  [ $status -eq 0 ] || { show_problems "$log"; return 1; }
  fails_on_failed_run "$log" && return 1
  check_counts ios "ios" "$(swift_testing_counts "$log")"
}

# MARK: - Main

touch_changed_sources() {
  local base
  base="$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null || git -C "$ROOT" merge-base HEAD main 2>/dev/null)" || return 0
  { git -C "$ROOT" diff --name-only "$base" -- '*.swift'; git -C "$ROOT" ls-files --others --exclude-standard -- '*.swift'; } |
    while IFS= read -r file; do [ -f "$ROOT/$file" ] && touch "$ROOT/$file"; done
}

finish() {
  local status=$?
  if [ -n "${RESOLVED_COPY:-}" ] && ! cmp -s "$RESOLVED_COPY" "$ROOT/ParolaCore/Package.resolved"; then
    cp "$RESOLVED_COPY" "$ROOT/ParolaCore/Package.resolved"
  fi
  if [ $status -eq 0 ] && [ -n "${LOGS:-}" ] && [ -d "$LOGS" ]; then rm -rf "$LOGS"; fi
}

parse_arguments() {
  QUICK="" ONLY="" SKIP="" SUITES="" IOS="" DERIVED_DATA="" UPDATE=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --quick) QUICK=1 ;;
      --only) ONLY="${2:?--only needs a list of steps}"; shift ;;
      --skip) SKIP="${2:?--skip needs a list of steps}"; shift ;;
      --suites) SUITES="${2:?--suites needs suite names}"; shift ;;
      --ios) IOS=1 ;;
      --derived-data) DERIVED_DATA="${2:?--derived-data needs a folder}"; shift ;;
      --update-baseline) UPDATE=1 ;;
      -h|--help) usage; exit 0 ;;
      *) echo "check.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
  done
  if [ -n "$ONLY" ]; then
    STEPS="${ONLY//,/ }"
  elif [ -n "$QUICK" ]; then
    STEPS="core"
  else
    STEPS="selftest project core app scenarios bench"
  fi
  if [ -n "$IOS" ]; then STEPS="$STEPS ios"; fi
  local skipped=" ${SKIP//,/ } " kept=""
  for step in $STEPS $skipped; do
    case " $ALL_STEPS " in
      *" $step "*) ;;
      *) echo "check.sh: no step called $step (steps: $ALL_STEPS)" >&2; exit 2 ;;
    esac
  done
  for step in $STEPS; do
    case "$skipped$kept " in
      *" $step "*) ;;
      *) kept="$kept $step" ;;
    esac
  done
  STEPS="${kept# }"
}

main() {
  parse_arguments "$@"
  local temporary="${TMPDIR:-/tmp}"
  LOGS="$(mktemp -d "${temporary%/}/parola-check.XXXXXX")"
  RESOLVED_COPY="$LOGS/Package.resolved"
  cp "$ROOT/ParolaCore/Package.resolved" "$RESOLVED_COPY"
  trap finish EXIT
  touch_changed_sources

  local started passed=0 began
  began=$(date +%s)
  for step in $STEPS; do
    echo "== $step"
    started=$(date +%s)
    if ! "step_$step"; then
      say "FAILED after $(elapsed "$started")"
      echo "check.sh: $step failed, $passed step(s) passed before it, $(elapsed "$began") in all (logs in $LOGS)"
      exit 1
    fi
    say "ok ($(elapsed "$started"))"
    passed=$((passed + 1))
  done

  if [ -n "$UPDATE" ] && [ -f "$LOGS/counts" ]; then
    write_baseline "$BASELINE" "$LOGS/counts"
    echo "Wrote these counts to scripts/test-baseline.txt:"
    sed 's/^/   /' "$LOGS/counts"
  elif [ -f "$LOGS/rose" ]; then
    echo "More tests ran than scripts/test-baseline.txt records; scripts/check.sh --update-baseline records them:"
    sed 's/^/   /' "$LOGS/rose"
  fi
  echo "check.sh: all $passed step(s) passed in $(elapsed "$began") (${STEPS// /,})"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; exit; fi
