#!/bin/bash
# Build gist.  ./build.sh          -> build/release/gist.app
#             ./build.sh install  -> and copy it to /Applications
#             ./build.sh test     -> build/test/gist Test.app (can be pointed at a pretend engine)
set -euo pipefail
cd "$(dirname "$0")"
if [ "${1:-}" = test ]; then
  APP="build/test/gist Test.app"; NAME="gist Test"; ID="local.gist.test"; FLAGS=(-D TESTHOOKS)
else
  APP="build/release/gist.app"; NAME="gist"; ID="local.gist.app"; FLAGS=()
fi
mkdir -p build
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 ${FLAGS[@]+"${FLAGS[@]}"} \
  Sources/*.swift -o build/gist -lsqlite3
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/gist "$APP/Contents/MacOS/gist"
cp Resources/AppIcon.icns Resources/MenuBar.png Resources/MenuBar@2x.png "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/Fonts"
cp Resources/Fonts/*.ttf Resources/Fonts/OFL.txt "$APP/Contents/Resources/Fonts/"
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>gist</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Meetings and notes on this Mac.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "built: $APP"
if [ "${1:-}" = install ]; then
  rm -rf "/Applications/gist.app"
  ditto "$APP" "/Applications/gist.app"
  codesign --verify --strict "/Applications/gist.app"
  echo "installed: /Applications/gist.app"
fi
