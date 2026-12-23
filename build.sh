#!/bin/bash
# Builds "LARGAN Chameleon.app" (native macOS app) from source.
# Needs Apple's free Command Line Tools:  xcode-select --install
# Usage:  bash build.sh        (output: build/LARGAN Chameleon.app, log: build/build.log)
set -o pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
OUT="$ROOT/build"
LOG="$OUT/build.log"
APPNAME="LARGAN Chameleon"
APP="$OUT/$APPNAME.app"

rm -rf "$OUT"
mkdir -p "$OUT/obj"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
fail() { say ""; say "BUILD FAILED: $1"; say "The lines above and build/build.log say why."; exit 1; }

command -v clang >/dev/null 2>&1 && command -v swiftc >/dev/null 2>&1 || {
    echo "Apple's Command Line Tools are needed. A window will open to install them;"
    echo "when it finishes, run this script again."
    xcode-select --install 2>/dev/null
    exit 1
}

ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos12.0"
CFLAGS=(-O2 -target "$TARGET" -I "$ROOT/third_party/libusb" -I "$ROOT/third_party/libusb/os" -I "$ROOT/core")
say "Building $APPNAME for $TARGET"
say "  swiftc: $(swiftc --version 2>&1 | head -1)"

say "[1/4] libusb (USB support, compiled into the app)"
for f in core descriptor hotplug io strerror sync os/darwin_usb os/events_posix os/threads_posix; do
    o="$OUT/obj/libusb_$(basename "$f").o"
    clang "${CFLAGS[@]}" -w -c "$ROOT/third_party/libusb/$f.c" -o "$o" >>"$LOG" 2>&1 || fail "libusb $f.c"
done

say "[2/4] camera core (decoder + USB protocol)"
clang "${CFLAGS[@]}" -Wall -c "$ROOT/core/chameleon_core.c" -o "$OUT/obj/chameleon_core.o" 2>&1 | tee -a "$LOG" \
    || fail "chameleon_core.c"
[ -f "$OUT/obj/chameleon_core.o" ] || fail "chameleon_core.c"
FRAMEWORKS=(-framework IOKit -framework CoreFoundation -framework Security -lobjc)
clang "${CFLAGS[@]}" "$ROOT/tools/chameleon-cli.c" "$OUT"/obj/*.o "${FRAMEWORKS[@]}" -o "$OUT/chameleon-cli" \
    >>"$LOG" 2>&1 || say "  (command-line tool skipped)"

say "[3/4] app (Swift)"
swiftc -O -swift-version 5 -target "$TARGET" -module-name LarganChameleon \
    -import-objc-header "$ROOT/core/Bridging.h" -I "$ROOT/core" \
    "$ROOT"/app/*.swift "$OUT"/obj/*.o \
    "${FRAMEWORKS[@]}" -framework AppKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    -framework QuartzCore -framework UniformTypeIdentifiers \
    -o "$OUT/$APPNAME" 2>&1 | grep -v "warning:" | grep -v "^\s*$" | tee -a "$LOG"
[ -x "$OUT/$APPNAME" ] || fail "Swift compile (errors above)"

say "[4/4] app bundle"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$OUT/$APPNAME" "$APP/Contents/MacOS/$APPNAME"
ICONSET="$OUT/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/resources/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null 2>&1
    d=$((s * 2))
    sips -z $d $d "$ROOT/resources/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null 2>&1
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1 || say "  (icon skipped)"
cp "$ROOT"/resources/tb_*.png "$APP/Contents/Resources/"
# optional: your own copy of the start-up logo
[ -f "$ROOT/resources/chlogo.jpg" ] && cp "$ROOT/resources/chlogo.jpg" "$APP/Contents/Resources/"
# ArcSoft PhotoImpression frames / cards / fantasy (made by tools/make_templates.py)
rm -rf "$APP/Contents/Resources/Templates"
if [ -f "$ROOT/templates/manifest.json" ]; then
    cp -R "$ROOT/templates" "$APP/Contents/Resources/Templates"
    say "  ArcSoft templates: $(ls "$ROOT/templates" | grep -c _thumb) included"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APPNAME</string>
  <key>CFBundleDisplayName</key><string>$APPNAME</string>
  <key>CFBundleExecutable</key><string>$APPNAME</string>
  <key>CFBundleIdentifier</key><string>local.largan-chameleon</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.5</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Unofficial app for the LARGAN Chameleon (USB 0851:1544 / 1543). Not made or endorsed by LARGAN.</string>
</dict></plist>
PLIST
codesign --force --deep -s - "$APP" >>"$LOG" 2>&1 || say "  (codesign warning, see log)"

say ""
say "Done:  $APP"
say "Double-click it, or drag it into your Applications folder."
open -R "$APP" 2>/dev/null
exit 0
