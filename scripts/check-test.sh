#!/bin/bash
# Tests the counting and baseline functions of scripts/check.sh against output captured from real runs.
set -uo pipefail
source "$(dirname "$0")/check.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/parola-check-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FAILED=0
CASES=0

expect() {
  CASES=$((CASES + 1))
  if [ "$2" != "$3" ]; then
    echo "FAIL: $1: expected '$3', got '$2'"
    FAILED=$((FAILED + 1))
  fi
}

cat >"$WORK/swift-test.log" <<'EOF'
◇ Test run started.
↳ Testing Library Version: 2403
✔ Test run with 220 tests in 18 suites passed after 1.115 seconds.
✔ Test run with 0 tests passed after 0.001 seconds.
✔ Test run with 1 test in 1 suite passed after 0.2 seconds.
✘ Test run with 4110 tests in 469 suites failed after 23.705 seconds with 2 issues.
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.000) seconds
EOF
expect "Swift Testing runs add up, singular and failed ones included" "$(swift_testing_counts "$WORK/swift-test.log")" "4331 488"

printf 'Build complete!\n' >"$WORK/no-run.log"
expect "a log with no finished run counts nothing" "$(swift_testing_counts "$WORK/no-run.log")" ""

cat >"$WORK/unittest-39.log" <<'EOF'
test_case_punctuation (tests.test_normalise.EnglishTests) ... ok
test_fillers_are_dropped (tests.test_normalise.EnglishTests) ... ok
test_identical_text (tests.test_scoring.WordErrorTests) ... FAIL
test_pooled (tests.test_scoring.PooledTests) ... skipped 'no corpus'

----------------------------------------------------------------------
Ran 4 tests in 0.289s
EOF
expect "unittest counts each TestCase class once (Python 3.9 lines)" "$(unittest_counts "$WORK/unittest-39.log")" "4 3"

cat >"$WORK/unittest-312.log" <<'EOF'
test_case_punctuation (tests.test_normalise.EnglishTests.test_case_punctuation) ... ok
test_dashes (tests.test_normalise.EnglishTests.test_dashes) ... ok
test_italian (tests.test_normalise.ItalianTests.test_italian) ... ok

----------------------------------------------------------------------
Ran 3 tests in 0.010s
EOF
expect "unittest counts each TestCase class once (Python 3.11 and later)" "$(unittest_counts "$WORK/unittest-312.log")" "3 2"

cat >"$WORK/app-tests.json" <<'EOF'
                  "nodeIdentifier" : "InterfaceLanguagesTests/shipsFiveLanguages()",
                  "nodeIdentifierURL" : "test://com.apple.xcode/ParolaApp/ParolaAppTests/InterfaceLanguagesTests/shipsFiveLanguages()",
                      "nodeIdentifierURL" : "test://com.apple.xcode/ParolaApp/ParolaAppTests/InterfaceLanguagesTests/everyStringTranslated(table:)?args=c74c",
                  "nodeIdentifier" : "InterfaceLanguagesTests/everyStringTranslated(table:)",
                  "nodeIdentifier" : "TranscriberMockSuites/WatchedFolderOptionsLaneTests/exportOnly()",
                  "nodeIdentifier" : "InterfaceLanguagesTestsExtra/other()",
EOF
expect "a named suite counts its own test cases" "$(suite_case_count "$WORK/app-tests.json" InterfaceLanguagesTests)" "2"
expect "a nested suite is named Parent/Child" "$(suite_case_count "$WORK/app-tests.json" TranscriberMockSuites/WatchedFolderOptionsLaneTests)" "1"
expect "a nested suite named without its parent counts nothing" "$(suite_case_count "$WORK/app-tests.json" WatchedFolderOptionsLaneTests)" "0"

cat >"$WORK/simulators.txt" <<'EOF'
== Devices ==
-- iOS 26.5 --
    Capture iPhone 17 (7C559FA4-FA1B-40C2-BC78-D78108F61509) (Shutdown)
    iPad (A16) (A0D16580-DA74-4BA3-9AAC-6C17B35B8FA4) (Shutdown)
    iPhone SE (3rd generation) (2CB99CA5-6373-43C4-8664-125534D79CB3) (Shutdown)
    iPhone 17 Pro (217D1AA7-6E6F-4798-870F-F2B487B82119) (Booted)
EOF
expect "the first iPhone is picked by its identifier, past other devices and a name in brackets" "$(first_iphone "$WORK/simulators.txt")" "2CB99CA5-6373-43C4-8664-125534D79CB3"
printf -- '-- iOS 26.5 --\n    iPad (A16) (A0D16580-DA74-4BA3-9AAC-6C17B35B8FA4) (Shutdown)\n' >"$WORK/no-iphone.txt"
expect "a list with no iPhone picks nothing" "$(first_iphone "$WORK/no-iphone.txt")" ""

cat >"$WORK/two-runtimes.txt" <<'EOF'
== Devices ==
-- iOS 26.5 --
    iPad (A16) (A0D16580-DA74-4BA3-9AAC-6C17B35B8FA4) (Shutdown)
    iPhone 17 Pro (217D1AA7-6E6F-4798-870F-F2B487B82119) (Booted)
-- iOS 18.2 --
    iPhone 16 (11111111-1111-4111-8111-111111111111) (Shutdown)
-- iOS 26.10 --
    iPhone 18 (22222222-2222-4222-8222-222222222222) (Shutdown)
    iPhone 18 Pro (33333333-3333-4333-8333-333333333333) (Shutdown)
-- watchOS 30.0 --
    Apple Watch Series 12 (44444444-4444-4444-8444-444444444444) (Shutdown)
EOF
expect "the first iPhone of the newest iOS runtime is picked, whatever the order of the list" "$(first_iphone "$WORK/two-runtimes.txt")" "22222222-2222-4222-8222-222222222222"
cat >"$WORK/ipad-only-newest.txt" <<'EOF'
-- iOS 27.0 --
    iPad (A16) (A0D16580-DA74-4BA3-9AAC-6C17B35B8FA4) (Shutdown)
-- iOS 26.5 --
    iPhone 17 Pro (217D1AA7-6E6F-4798-870F-F2B487B82119) (Booted)
EOF
expect "a newer runtime with no iPhone is passed over" "$(first_iphone "$WORK/ipad-only-newest.txt")" "217D1AA7-6E6F-4798-870F-F2B487B82119"

LOGS="$WORK/limited-logs"
mkdir -p "$LOGS"
run_limited 5 "$WORK/limited.log" sh -c 'echo said; exit 3'
expect "a command inside its limit keeps its own status" "$?" "3"
expect "a command inside its limit keeps its output" "$(cat "$WORK/limited.log")" "said"
began=$(date +%s)
run_limited 1 "$WORK/stalled.log" sleep 30
expect "a command past its limit is stopped and reported as 124" "$?" "124"
expect "a command past its limit is stopped within seconds of it" "$(($(date +%s) - began < 10))" "1"

# step_ios with its tools replaced: what it asks of xcodebuild, and when.
ios_step() {
  local developer="$1" devices="$2" test_action="${3:-pass}"
  : >"$WORK/ios-calls"
  (
    LOGS="$WORK/ios-logs"
    mkdir -p "$LOGS"
    DERIVED_DATA="" XCODEBUILD_FLAGS="" BASELINE="$WORK/no-baseline.txt" UPDATE=""
    IOS_TESTS_TIME_LIMIT=1
    DevToolsSecurity() { echo "Developer mode is currently $developer."; }
    xcodegen() { echo "xcodegen" >>"$WORK/ios-calls"; }
    xcrun() { cat "$devices"; }
    xcodebuild() {
      echo "xcodebuild $*" >>"$WORK/ios-calls"
      case " $* " in
        *" test-without-building "*)
          if [ "$test_action" = stall ]; then exec sleep 30; fi
          echo "✔ Test run with 5 tests in 1 suite passed after 0.1 seconds." ;;
      esac
    }
    step_ios
  ) >"$WORK/ios-out" 2>&1
  echo "$?"
}
expect "with developer mode off the step fails" "$(ios_step disabled "$WORK/simulators.txt")" "1"
expect "with developer mode off it says so" "$(grep -c 'developer mode is off' "$WORK/ios-out")" "1"
expect "with developer mode off nothing is built first" "$(wc -c <"$WORK/ios-calls" | tr -d ' ')" "0"
expect "with no iPhone Simulator the step fails" "$(ios_step enabled "$WORK/no-iphone.txt")" "1"
expect "with no iPhone Simulator it says so" "$(grep -c 'no iPhone Simulator is installed' "$WORK/ios-out")" "1"
expect "with no iPhone Simulator nothing is built first" "$(wc -c <"$WORK/ios-calls" | tr -d ' ')" "0"
expect "a Mac that can run the tests passes" "$(ios_step enabled "$WORK/two-runtimes.txt")" "0"
expect "the tests run on the newest runtime's first iPhone" "$(grep 'test-without-building' "$WORK/ios-calls" | grep -c 'id=22222222-2222-4222-8222-222222222222')" "1"
expect "the tests are the last call" "$(tail -1 "$WORK/ios-calls" | grep -c 'test-without-building')" "1"
expect "a test launch past its limit fails the step" "$(ios_step enabled "$WORK/two-runtimes.txt" stall)" "1"
expect "a test launch past its limit says the launch stalled" "$(grep -c 'launch stalled' "$WORK/ios-out")" "1"

E="$(printf '\033')"
cat >"$WORK/build.log" <<EOF
$ROOT/ParolaCore/Sources/ParolaCore/Export/BurnCues.swift:45:13: ${E}[1;33mwarning: ${E}[1;39mvariable 'x' was never used${E}[0;0m [#${E}]8;;https://docs.swift.org/x${E}\\NoUsage${E}]8;;${E}\\]
   ${E}[0;36m|${E}[0;0m             \`- ${E}[1;33mwarning: ${E}[1;39mvariable 'x' was never used${E}[0;0m
$ROOT/ParolaCore/.build/checkouts/Dependency/Sources/A.swift:1:1: warning: from a dependency
$ROOT/ParolaApp/ParolaApp/AppModel.swift:10:5: warning: deprecated call
$ROOT/ParolaApp/ParolaApp/AppModel.swift:10:5: warning: deprecated call
ld: warning: not from a source file
EOF
expect "warnings in Parola's sources are found once each, colours stripped, dependencies left out" "$(own_warnings "$WORK/build.log" | sed "s#$ROOT/##" | tr '\n' '|')" "ParolaApp/ParolaApp/AppModel.swift:10:5: warning: deprecated call|ParolaCore/Sources/ParolaCore/Export/BurnCues.swift:45:13: warning: variable 'x' was never used|"

below_baseline 99 10 100 10 && result=below || result=kept
expect "one test fewer is a drop" "$result" "below"
below_baseline 100 9 100 10 && result=below || result=kept
expect "one suite fewer is a drop" "$result" "below"
below_baseline 100 10 100 10 && result=below || result=kept
expect "the same counts pass" "$result" "kept"
below_baseline 120 12 100 10 && result=below || result=kept
expect "more tests pass" "$result" "kept"

cat >"$WORK/baseline.txt" <<'EOF'
# a comment that stays
core 100 10
app 200 20
EOF
printf 'app 210 21\nbench 38 6\n' >"$WORK/counts"
write_baseline "$WORK/baseline.txt" "$WORK/counts"
expect "an update replaces measured lines, keeps the rest and adds new keys" "$(tr '\n' '|' <"$WORK/baseline.txt")" "# a comment that stays|core 100 10|app 210 21|bench 38 6|"
expect "a baseline line is read by key" "$(baseline_counts "$WORK/baseline.txt" app)" "210 21"
expect "a key with no line reads nothing" "$(baseline_counts "$WORK/baseline.txt" scenarios)" ""

steps_for() { (parse_arguments "$@"; echo "$STEPS"); }
expect "--ios beside --only ios runs the step once" "$(steps_for --only ios --ios)" "ios"
expect "--ios adds its step after the ones --only names" "$(steps_for --only core --ios)" "core ios"
expect "a step named twice runs once" "$(steps_for --only core,bench,core)" "core bench"
expect "a skipped step is left out" "$(steps_for --only core,app --skip app)" "core"

# A fake app whose helpers are shell scripts, for scripts/check-helpers.sh.
helper() {
  mkdir -p "$WORK/Parola.app/Contents/Helpers"
  printf '#!/bin/sh\n%s\n' "$2" >"$WORK/Parola.app/Contents/Helpers/$1"
  chmod +x "$WORK/Parola.app/Contents/Helpers/$1"
}
helpers_check() {
  "$(dirname "$0")/check-helpers.sh" "$WORK/Parola.app" >/dev/null 2>&1 && echo pass || echo fail
}
helper parola 'echo "1.0.0 (build 370, commit 05b916d, 2026-12-08)"'
expect "an app without parola-mcp fails the helpers check" "$(helpers_check)" "fail"
helper parola-mcp 'cat >/dev/null'
expect "a helper that doesn't answer --version fails the helpers check" "$(helpers_check)" "fail"
helper parola-mcp 'echo "1.0.0 (build unknown, commit unknown)"'
expect "two helpers that answer --version pass the helpers check" "$(helpers_check)" "pass"

# A small repository at 1.0.0 with What's New lines for 1.1.0 only, for scripts/bump.sh.
BUMP="$WORK/bump"
mkdir -p "$BUMP/scripts" "$BUMP/ParolaCore/Sources/ParolaCore" "$BUMP/ParolaApp/ParolaApp/WhatsNew"
cp "$(dirname "$0")/bump.sh" "$BUMP/scripts/"
echo 'public static let version = "1.0.0"' >"$BUMP/ParolaCore/Sources/ParolaCore/Parola.swift"
printf 'MARKETING_VERSION: "1.0.0"\nCURRENT_PROJECT_VERSION: "1"\n' >"$BUMP/ParolaApp/project.yml"
echo 'WhatsNewPage(version: "1.1.0", lines: [' >"$BUMP/ParolaApp/ParolaApp/WhatsNew/WhatsNewNotes.swift"
git -C "$BUMP" init -q
git -C "$BUMP" add .
git -C "$BUMP" -c user.name=check -c user.email=check@localhost -c commit.gpgsign=false commit -qm start
bump() {
  "$BUMP/scripts/bump.sh" "$@" --dry-run >"$WORK/bump.log" 2>&1 && echo pass || echo fail
}
expect "a major version without What's New lines is refused" "$(bump 2.0.0)" "fail"
expect "the refusal says where the lines go" "$(grep -c 'WhatsNew/WhatsNewNotes.swift' "$WORK/bump.log")" "1"
expect "a minor version with its lines goes through" "$(bump --level=minor)" "pass"
expect "a patch needs no lines" "$(bump --level=patch)" "pass"

if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED of $CASES cases failed"
  exit 1
fi
echo "$CASES cases passed"
