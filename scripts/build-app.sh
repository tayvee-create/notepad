#!/bin/zsh
# Builds Notepad.app into ./build.
#   --run      then open it
#   --install  then replace /Applications/Notepad.app
#   --dist     universal (Apple silicon + Intel) build, packed as build/Notepad-<version>.dmg for download.
#              With a "Developer ID Application" certificate in the keychain, the app and disk image are
#              signed with it and notarised by Apple (credentials saved once with
#              `xcrun notarytool store-credentials notepad-notary ...`), so downloads open with no warning.
#              NOTEPAD_SIGN_ID / NOTEPAD_NOTARY_PROFILE override the certificate / credentials profile.
set -e
cd "$(dirname "$0")/.."
VERSION="1.1"
BUILD_DIR="$HOME/Library/Caches/NotepadBuild"
if [[ "$1" == "--dist" ]]; then
  swift build -c release --arch arm64 --arch x86_64 --scratch-path "$BUILD_DIR-universal"
  BINARY="$(swift build -c release --arch arm64 --arch x86_64 --scratch-path "$BUILD_DIR-universal" --show-bin-path)/Notepad"
else
  swift build -c release --scratch-path "$BUILD_DIR"
  BINARY="$BUILD_DIR/release/Notepad"
fi
APP="build/Notepad.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Notepad"
cp Icon/Notepad.icns "$APP/Contents/Resources/Notepad.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Notepad</string>
  <key>CFBundleDisplayName</key><string>Notepad</string>
  <key>CFBundleIdentifier</key><string>wales.rowlands.notepad</string>
  <key>CFBundleExecutable</key><string>Notepad</string>
  <key>CFBundleIconFile</key><string>Notepad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Text Document</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>public.plain-text</string><string>net.daringfireball.markdown</string><string>public.text</string><string>public.data</string></array>
      <key>NSDocumentClass</key><string>Notepad.NotepadDocument</string>
    </dict>
  </array>
</dict>
</plist>
PLIST
SIGN_ID=""
if [[ "$1" == "--dist" ]]; then
  SIGN_ID="${NOTEPAD_SIGN_ID:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ { print $2; exit }')}"
fi
if [[ -n "$SIGN_ID" ]]; then
  # Hardened runtime and a secure timestamp: both required for notarisation.
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
  codesign --verify --strict --deep "$APP"
  echo "Signed with $SIGN_ID"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true   # ad hoc: fine on this Mac
  if [[ "$1" == "--dist" ]]; then
    echo "WARNING: no Developer ID Application certificate found, so this download isn't notarised:"
    echo "         macOS will say it can't verify Notepad until people click Open Anyway."
  fi
fi
echo "Built $PWD/$APP"
if [[ "$1" == "--run" ]]; then open "$APP"; fi
if [[ "$1" == "--install" ]]; then
  # Quit any running copy, replace /Applications/Notepad.app, register it with Launch Services.
  osascript -e 'quit app id "wales.rowlands.notepad"' >/dev/null 2>&1 || true
  sleep 1
  rm -rf /Applications/Notepad.app
  ditto "$APP" /Applications/Notepad.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Notepad.app
  echo "Installed /Applications/Notepad.app"
  open /Applications/Notepad.app
fi
if [[ "$1" == "--dist" ]]; then
  # Disk image: the app plus a shortcut to Applications to drag it onto.
  DMG="build/Notepad-$VERSION.dmg"
  STAGE="$(mktemp -d)"
  ditto "$APP" "$STAGE/Notepad.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -volname "Notepad $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "Packed $PWD/$DMG"
  if [[ -n "$SIGN_ID" ]]; then
    PROFILE="${NOTEPAD_NOTARY_PROFILE:-notepad-notary}"
    codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
    echo "Sending to Apple for notarisation (usually a minute or two)…"
    xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait | tee /dev/stderr | grep -q "status: Accepted" \
      || { echo "Notarisation failed: see the log with xcrun notarytool log <id> --keychain-profile $PROFILE"; exit 1; }
    xcrun stapler staple "$DMG"                     # so it checks out even offline
    spctl --assess --type open --context context:primary-signature --verbose "$DMG"
    echo "Notarised $PWD/$DMG"
  fi
  # Same file under a name that never changes, so the README's link to
  # releases/latest/download/Notepad.dmg always gets the newest version.
  cp "$DMG" build/Notepad.dmg
  echo "Attach both to the release: gh release upload v$VERSION $DMG build/Notepad.dmg"
fi
