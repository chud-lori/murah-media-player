#!/bin/bash
# Builds dist-mac/Murah Player.app with libmpv and its dylibs bundled, then ad-hoc signs it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist-mac/Murah Player.app"
CONTENTS="$APP/Contents"
BREW="${HOMEBREW_PREFIX:-/opt/homebrew}"

for tool in dylibbundler codesign iconutil; do
    command -v "$tool" >/dev/null || { echo "missing $tool (brew install dylibbundler)" >&2; exit 1; }
done

cd "$ROOT"
nice -n 19 swift build -c release -j 2 --product MurahPlayer
BIN="$(swift build -c release --show-bin-path)/MurahPlayer"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN" "$CONTENTS/MacOS/MurahPlayer"
cp Packaging/Info.plist "$CONTENTS/Info.plist"
strip -x "$CONTENTS/MacOS/MurahPlayer"

if command -v rsvg-convert >/dev/null; then
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        rsvg-convert -w "$size" -h "$size" build/icon.svg -o "$ICONSET/icon_${size}x${size}.png"
        rsvg-convert -w $((size * 2)) -h $((size * 2)) build/icon.svg -o "$ICONSET/icon_${size}x${size}@2x.png"
    done
    iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
    rm -rf "$(dirname "$ICONSET")"
else
    echo "rsvg-convert not found; bundling without an icon" >&2
fi

dylibbundler -cd -of -b -ns \
    -x "$CONTENTS/MacOS/MurahPlayer" \
    -d "$CONTENTS/Frameworks" \
    -p "@executable_path/../Frameworks/" \
    -s "$BREW/lib" > /dev/null 2> >(grep -v "invalidate the code signature" >&2)

# Sign inside-out: every dylib first, then the app.
# Hardened runtime is left off; it only matters for notarization, which needs a Developer ID.
quiet() { "$@" 2> >(grep -v "replacing existing signature" >&2); }
quiet find "$CONTENTS/Frameworks" -name '*.dylib' -exec codesign --force --sign - --timestamp=none {} +
quiet codesign --force --sign - --timestamp=none "$APP"

leaks=0
while IFS= read -r -d '' file; do
    if otool -L "$file" | tail -n +2 | grep -E "$BREW|/usr/local/" ; then
        echo "unbundled dependency in $file" >&2
        leaks=1
    fi
    for dep in $(otool -L "$file" | tail -n +2 | awk '{print $1}' | grep '^@executable_path/../Frameworks/'); do
        [ -f "$CONTENTS/Frameworks/${dep#@executable_path/../Frameworks/}" ] || { echo "missing $dep for $file" >&2; leaks=1; }
    done
done < <(find "$CONTENTS/MacOS" "$CONTENTS/Frameworks" -type f -print0)
[ "$leaks" -eq 0 ] || exit 1

codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1), $(find "$CONTENTS/Frameworks" -name '*.dylib' | wc -l | tr -d ' ') dylibs)"
