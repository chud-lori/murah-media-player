#!/bin/bash
# Builds dist-mac/Murah Player.app with libmpv and its dylibs bundled, then signs it.
#
# Signs with SIGN_IDENTITY when that certificate is in the keychain (scripts/macos-signing-cert.sh),
# otherwise ad-hoc. VERSION sets CFBundleShortVersionString and CFBundleVersion (the release workflow passes the tag).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist-mac/Murah Player.app"
CONTENTS="$APP/Contents"
BREW="${HOMEBREW_PREFIX:-/opt/homebrew}"
SIGN_IDENTITY="${SIGN_IDENTITY:-Murah Player Local Signing}"

for tool in dylibbundler rsvg-convert codesign iconutil install_name_tool; do
    command -v "$tool" >/dev/null || { echo "missing $tool (brew install dylibbundler librsvg)" >&2; exit 1; }
done

cd "$ROOT"
nice -n 19 swift build -c release -j 2 --product MurahPlayer
BIN="$(swift build -c release --show-bin-path)/MurahPlayer"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$CONTENTS/Frameworks"
cp "$BIN" "$CONTENTS/MacOS/MurahPlayer"
cp Packaging/Info.plist "$CONTENTS/Info.plist"
if [ -n "${VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$CONTENTS/Info.plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$CONTENTS/Info.plist"
fi
strip -x "$CONTENTS/MacOS/MurahPlayer"

ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    rsvg-convert -w "$size" -h "$size" build/icon.svg -o "$ICONSET/icon_${size}x${size}.png"
    rsvg-convert -w $((size * 2)) -h $((size * 2)) build/icon.svg -o "$ICONSET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

dylibbundler -cd -of -b -ns \
    -x "$CONTENTS/MacOS/MurahPlayer" \
    -d "$CONTENTS/Frameworks" \
    -p "@executable_path/../Frameworks/" \
    -s "$BREW/lib" > /dev/null 2> >(grep -v "invalidate the code signature" >&2)

quiet() { "$@" 2> >(grep -v -e "invalidate the code signature" -e "replacing existing signature" >&2); }
rpaths() { otool -l "$1" | awk '$2 == "LC_RPATH" {r = 1} r && $1 == "path" {print $2; r = 0}'; }

# dylibbundler adds its rpath twice to some files, and dyld refuses to load a file with a duplicate LC_RPATH.
while IFS= read -r -d '' file; do
    for rpath in $(rpaths "$file" | sort | uniq -d); do
        quiet install_name_tool -delete_rpath "$rpath" "$file"
    done
done < <(find "$CONTENTS/MacOS" "$CONTENTS/Frameworks" -type f -print0)

# Homebrew dylibs keep their local symbols; dropping them shrinks the bundle and changes no code.
quiet find "$CONTENTS/Frameworks" -name '*.dylib' -exec strip -x {} +

if security find-identity -p codesigning 2>/dev/null | grep -qF "\"$SIGN_IDENTITY\""; then
    identity="$SIGN_IDENTITY"
    signer="$SIGN_IDENTITY"
else
    echo "signing identity '$SIGN_IDENTITY' not found, signing ad-hoc; macOS asks for folder access again after each update (run scripts/macos-signing-cert.sh)" >&2
    identity="-"
    signer="ad-hoc"
fi
# Sign inside-out: every dylib first, then the app.
# Hardened runtime is left off; it only matters for notarization, which needs a Developer ID.
quiet find "$CONTENTS/Frameworks" -name '*.dylib' -exec codesign --force --sign "$identity" --timestamp=none {} +
quiet codesign --force --sign "$identity" --timestamp=none "$APP"

leaks=0
while IFS= read -r -d '' file; do
    if otool -L "$file" | tail -n +2 | grep -E "$BREW|/usr/local/" ; then
        echo "unbundled dependency in $file" >&2
        leaks=1
    fi
    for dep in $(otool -L "$file" | tail -n +2 | awk '{print $1}' | grep '^@executable_path/../Frameworks/'); do
        [ -f "$CONTENTS/Frameworks/${dep#@executable_path/../Frameworks/}" ] || { echo "missing $dep for $file" >&2; leaks=1; }
    done
    if [ -n "$(rpaths "$file" | sort | uniq -d)" ]; then
        echo "duplicate LC_RPATH in $file" >&2
        leaks=1
    fi
done < <(find "$CONTENTS/MacOS" "$CONTENTS/Frameworks" -type f -print0)
[ "$leaks" -eq 0 ] || exit 1

codesign --verify --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | awk '{print $1}'), $(find "$CONTENTS/Frameworks" -name '*.dylib' | wc -l | tr -d ' ') dylibs, signed $signer)"
