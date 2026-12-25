#!/bin/bash
# Builds and tests from the command line. Warnings are errors. Prints only problems and the summary.
#   tools/test.sh          build once, then run the test bundles at the same time
#   tools/test.sh build    build only
set -u
cd "$(dirname "$0")/.."
xcodegen generate -q || exit 1
run() {
    xcodebuild -project Gliese.xcodeproj -scheme Gliese -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath build/dd "$@" 2>&1 | grep -E 'error:|warning:|Test Case.*failed|Executed [0-9]+|\*\* ' \
        | grep -v appintentsmetadataprocessor | sed "s#$PWD/##" | sort -u
}
if [ "${1:-test}" = build ]; then run build; exit; fi
BUILD="$(run build-for-testing)"
echo "$BUILD"
grep -q 'SUCCEEDED' <<< "$BUILD" || exit 1
# Separate result bundles, so the runs share nothing they write.
RESULTS="$(mktemp -d)"
trap 'rm -rf "$RESULTS"' EXIT
# The slow classes of the app's tests get runs of their own: some wait for a helper, some run the real install scripts.
SLOW=(FanStateTests InstallScriptTests InstallCommandTests)
SKIPPED=()
part() {
    local name="$1"
    shift
    PARTS+=("$name")
    run test-without-building "$@" -resultBundlePath "$RESULTS/$name" > "$RESULTS/$name.txt" &
}
PARTS=()
part CoreTests -only-testing:CoreTests
part HelperTests -only-testing:HelperTests
for class in "${SLOW[@]}"; do
    part "$class" -only-testing:"AppTests/$class"
    SKIPPED+=(-skip-testing:"AppTests/$class")
done
part AppTests -only-testing:AppTests "${SKIPPED[@]}"
wait
STATUS=0
for bundle in "${PARTS[@]}"; do
    echo "$bundle:"
    grep -E 'error:|failed' "$RESULTS/$bundle.txt" | grep -v ' 0 failures'
    grep -E 'Executed' "$RESULTS/$bundle.txt" | sort -t ' ' -k 3 -n | tail -1
    if grep -q '\*\* TEST EXECUTE SUCCEEDED' "$RESULTS/$bundle.txt"; then echo "** $bundle SUCCEEDED **"; else echo "** $bundle FAILED **"; STATUS=1; fi
done
exit $STATUS
