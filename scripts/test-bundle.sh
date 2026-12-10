#!/bin/bash
# Runs the MurahCore tests against the dylibs inside dist-mac/Murah Player.app instead of Homebrew's,
# and fails if the test process loads any library from Homebrew. Run scripts/bundle.sh first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FRAMEWORKS="$ROOT/dist-mac/Murah Player.app/Contents/Frameworks"
BREW="${HOMEBREW_PREFIX:-/opt/homebrew}"
HELPER="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"

[ -d "$FRAMEWORKS" ] || { echo "no bundle at $FRAMEWORKS (run scripts/bundle.sh)" >&2; exit 1; }
[ -x "$HELPER" ] || { echo "swiftpm-testing-helper not found at $HELPER" >&2; exit 1; }

cd "$ROOT"
nice -n 19 swift build --build-tests -j 2
TESTS="$(swift build --show-bin-path)/MurahPlayerPackageTests.xctest"

# Same layout as the app, so @executable_path/../Frameworks resolves to a copy of the bundled dylibs.
WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/MacOS"
cp "$HELPER" "$WORK/MacOS/"
cp -R "$FRAMEWORKS" "$WORK/Frameworks"
cp -R "$TESTS" "$WORK/"
TEST_BIN="$WORK/$(basename "$TESTS")/Contents/MacOS/MurahPlayerPackageTests"

for dep in $(otool -L "$TEST_BIN" | tail -n +2 | awk '{print $1}' | grep "^$BREW/"); do
    bundled="$(basename "$(realpath "$dep")")"
    [ -f "$WORK/Frameworks/$bundled" ] || { echo "$bundled is not in the bundle" >&2; exit 1; }
    install_name_tool -change "$dep" "@executable_path/../Frameworks/$bundled" "$TEST_BIN" 2> >(grep -v "invalidate the code signature" >&2)
done
# Under Xcode, swift test finds Testing.framework through the platform folder, not an rpath the copy keeps.
PLATFORM="$(xcrun --sdk macosx --show-sdk-platform-path 2>/dev/null || true)"
for dir in "$PLATFORM/Developer/Library/Frameworks" /Library/Developer/CommandLineTools/Library/Developer/Frameworks; do
    if [ -d "$dir/Testing.framework" ]; then
        otool -l "$TEST_BIN" | grep -qF "path $dir " || install_name_tool -add_rpath "$dir" "$TEST_BIN" 2> >(grep -v "invalidate the code signature" >&2)
        break
    fi
done
codesign --force --sign - "$TEST_BIN" 2> >(grep -v "replacing existing signature" >&2)

# env sets the variable after nice, since SIP strips DYLD_ variables when launching a system binary.
nice -n 19 env DYLD_PRINT_LIBRARIES=1 "$WORK/MacOS/swiftpm-testing-helper" \
    --test-bundle-path "$TEST_BIN" "$TEST_BIN" --testing-library swift-testing "$@" > "$WORK/log" 2>&1 &
pid=$!
status=0
wait "$pid" || status=$?
grep -v '^dyld\[' "$WORK/log" || true
[ "$status" -eq 0 ] || exit "$status"

# Fixture generation runs Homebrew's ffmpeg in child processes whose dyld lines can land mid-line,
# so each load is attributed to the pid of the last "dyld[" on its line and only the test process counts.
loaded="$(awk -v pid="$pid" '{
    n = split($0, part, "dyld\\[")
    if (index(part[n], pid "]: <") == 1) { sub(/^[^ ]+ [^ ]+ /, "", part[n]); print part[n] }
}' "$WORK/log")"
if grep -F "$BREW/" <<< "$loaded"; then
    echo "the tests loaded the Homebrew libraries above instead of the bundled ones" >&2
    exit 1
fi
echo "Tests passed with $(grep -cF "$WORK/Frameworks/" <<< "$loaded") of $(find "$FRAMEWORKS" -name '*.dylib' | wc -l | tr -d ' ') bundled dylibs loaded and none from $BREW"
