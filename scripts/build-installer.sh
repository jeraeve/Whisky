#!/bin/bash
# Builds a universal (Apple Silicon + Intel) Whisky.app and wraps it in a .pkg for macOS 14+.
# Needs only the Command Line Tools. Usage: scripts/build-installer.sh [work dir]
#
# Optional environment, for a build that opens without Gatekeeper warnings after notarization:
#   APP_IDENTITY="Developer ID Application: ..."   PKG_IDENTITY="Developer ID Installer: ..."
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
WORK=${1:-$(mktemp -d)}
PROJ="$REPO/Whisky.xcodeproj/project.pbxproj"
VERSION=$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' "$PROJ" | head -1)
BUILD=$(sed -n 's/.*CURRENT_PROJECT_VERSION = \(.*\);/\1/p' "$PROJ" | head -1)
APP_IDENTITY=${APP_IDENTITY:--}
mkdir -p "$WORK"

python3 "$REPO/scripts/stage.py" "$REPO" "$WORK" "$VERSION" "$BUILD"

# SwiftPM can only do multi-arch builds with Xcode, so build each slice and lipo them
JOBS=$(( $(sysctl -n hw.ncpu) / 3 + 1 ))
swift package --package-path "$WORK/pkg" --scratch-path "$WORK/build-arm64" resolve
pids=()
for arch in arm64 x86_64; do
    swift build -c release --arch $arch -j "$JOBS" --package-path "$WORK/pkg" \
        --scratch-path "$WORK/build-$arch" >"$WORK/build-$arch.log" 2>&1 &
    pids+=($!)
done
ok=1
for pid in "${pids[@]}"; do wait "$pid" || ok=0; done
if [ $ok = 0 ]; then
    grep -hE 'error' "$WORK"/build-*.log | sort -u
    exit 1
fi

# A fresh root each run, so nothing stale ends up in the package
ROOT=$(mktemp -d "$WORK/root.XXXXXX")
APP="$ROOT/Whisky.app"; C="$APP/Contents"; EXT="$C/PlugIns/WhiskyThumbnail.appex/Contents"
mkdir -p "$C/MacOS" "$C/Resources" "$C/Frameworks" "$EXT/MacOS" "$EXT/Resources"
slice() {
    lipo -create "$WORK/build-arm64/release/$1" "$WORK/build-x86_64/release/$1" -output "$2"
    # Drop the toolchain rpath SwiftPM adds
    install_name_tool -delete_rpath /Library/Developer/CommandLineTools/Library/Developer/Frameworks "$2" 2>/dev/null || true
    strip -Sx "$2"
}
slice Whisky "$C/MacOS/Whisky"
slice WhiskyCmd "$C/Resources/WhiskyCmd"
slice WhiskyThumbnail "$EXT/MacOS/WhiskyThumbnail"
cp "$REPO/Libraries/cabextract" "$C/Resources/"
cp -R "$WORK/resources/" "$C/Resources/"
cp "$WORK/App-Info.plist" "$C/Info.plist"
cp "$WORK/Ext-Info.plist" "$EXT/Info.plist"
printf 'APPL????' > "$C/PkgInfo"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$C/Resources/AppIcon.icns"
cp "$REPO/WhiskyThumbnail/Icons.xcassets/Icon.imageset/512R512x1.png" "$EXT/Resources/Icon.png"
ditto "$WORK/build-arm64/release/Sparkle.framework" "$C/Frameworks/Sparkle.framework"

# Hardened runtime only with a real identity: ad-hoc code can't satisfy its library validation
SIGN=(codesign --force --sign "$APP_IDENTITY")
[ "$APP_IDENTITY" = - ] || SIGN+=(--options runtime --timestamp)
xattr -cr "$APP"
S="$C/Frameworks/Sparkle.framework/Versions/B"
for nested in "$S"/XPCServices/*.xpc "$S/Autoupdate" "$S/Updater.app"; do
    "${SIGN[@]}" --preserve-metadata=entitlements "$nested"
done
"${SIGN[@]}" "$C/Frameworks/Sparkle.framework"
"${SIGN[@]}" "$C/Resources/cabextract"
"${SIGN[@]}" "$C/Resources/WhiskyCmd"
"${SIGN[@]}" --entitlements "$REPO/WhiskyThumbnail/WhiskyThumbnail.entitlements" "$C/PlugIns/WhiskyThumbnail.appex"
"${SIGN[@]}" --entitlements "$REPO/Whisky/Whisky.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

# Not relocatable, or Installer would "update" any other copy of Whisky it finds instead of /Applications
pkgbuild --analyze --root "$ROOT" "$WORK/components.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$WORK/components.plist"
pkgbuild --root "$ROOT" --component-plist "$WORK/components.plist" --install-location /Applications \
    --identifier com.isaacmarovitz.Whisky.pkg --version "$VERSION" "$WORK/Whisky-component.pkg" >/dev/null
cat > "$WORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Whisky $VERSION</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="14.0"/></allowed-os-versions></volume-check>
    <choices-outline><line choice="default"/></choices-outline>
    <choice id="default"><pkg-ref id="com.isaacmarovitz.Whisky.pkg"/></choice>
    <pkg-ref id="com.isaacmarovitz.Whisky.pkg" version="$VERSION">Whisky-component.pkg</pkg-ref>
</installer-gui-script>
XML
mkdir -p "$REPO/dist"
OUT="$REPO/dist/Whisky-$VERSION-universal.pkg"
productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" \
    ${PKG_IDENTITY:+--sign "$PKG_IDENTITY"} "$OUT" >/dev/null
echo "App: $APP"
echo "Installer: $OUT"
