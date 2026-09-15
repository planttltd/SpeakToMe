#!/bin/bash
# Build SpeakToMe.app straight into /Applications (overwrites in place, like a 3rd-party app).
# Renders icons, compiles the Swift sources, injects the daemon paths, ad-hoc signs.
# Re-run any time after editing the app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/SpeakToMe.app"
SDK="$(xcrun --show-sdk-path --sdk macosx)"

echo "== icons =="
ICONS="$ROOT/build/icons"; rm -rf "$ICONS"; mkdir -p "$ICONS"
swift "$ROOT/make_icons.swift" "$ICONS"

echo "== bundle =="
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
iconutil -c icns "$ICONS/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"   # legacy fallback (< macOS 26)
cp "$ICONS/menubar.png" "$APP/Contents/Resources/menubar.png"                         # thick-bar menu-bar template

# Liquid-glass icon: refresh the speaker layer, compile the authored .icon into Assets.car.
echo "== liquid-glass .icon =="
mkdir -p "$ROOT/AppIcon.icon/Assets"
cp "$ICONS/speaker-layer.png" "$ROOT/AppIcon.icon/Assets/speaker.png"
actool "$ROOT/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon \
  --target-device mac --minimum-deployment-target 26.0 --platform macosx \
  --output-partial-info-plist "$ROOT/build/icon-partial.plist" \
  --output-format human-readable-text --errors --warnings --notices

echo "== bundle sidecar + uv =="
cp "$ROOT/sidecar/serve.py" "$APP/Contents/Resources/serve.py"
cp "$ROOT/sidecar/requirements.txt" "$APP/Contents/Resources/requirements.txt"
UV_VERSION="0.12.15"
UVBIN="$ROOT/build/uv-$UV_VERSION"
if [ ! -x "$UVBIN/uv" ]; then
  mkdir -p "$UVBIN"
  echo "downloading uv ${UV_VERSION}…"
  curl -fsSL "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz" \
    | tar xz -C "$UVBIN" --strip-components=1
fi
cp "$UVBIN/uv" "$APP/Contents/Resources/uv"
chmod +x "$APP/Contents/Resources/uv"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>SpeakToMe</string>
    <key>CFBundleDisplayName</key><string>SpeakToMe</string>
    <key>CFBundleIdentifier</key><string>com.speaktome.app</string>
    <key>CFBundleExecutable</key><string>SpeakToMe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.1</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "== compile =="
swiftc \
  -swift-version 5 \
  -target arm64-apple-macosx26.0 \
  -sdk "$SDK" \
  -O -parse-as-library \
  -framework SwiftUI -framework AppKit -framework AVFoundation \
  -framework ApplicationServices -framework ServiceManagement -framework Combine \
  "$ROOT/app/"*.swift \
  -o "$APP/Contents/MacOS/SpeakToMe"

# Sign with a stable local identity so macOS keeps the Accessibility grant across rebuilds
# (run setup-signing.sh once to create it); fall back to ad-hoc "-" if it's not set up.
KC="$HOME/Library/Keychains/speaktome-signing.keychain-db"
[ -f "$KC" ] && security unlock-keychain -p speaktome "$KC" 2>/dev/null || true
SIGN="${SPEAKTOME_SIGN_IDENTITY:-}"
if [ -z "$SIGN" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "SpeakToMe Local Signing"; then
    SIGN="SpeakToMe Local Signing"
  else
    SIGN="-"
  fi
fi
codesign --force --sign "$SIGN" "$APP/Contents/Resources/uv"
codesign --force --sign "$SIGN" "$APP"
echo "BUILT_OK -> $APP (signed: $SIGN)"
