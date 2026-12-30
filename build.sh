#!/bin/bash
# Builds build/DiskMap.app
set -euo pipefail
cd "$(dirname "$0")"

app=build/DiskMap.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  Sources/*.swift -o "$app/Contents/MacOS/DiskMap"

cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.jiceher.diskmap</string>
  <key>CFBundleName</key><string>DiskMap</string>
  <key>CFBundleExecutable</key><string>DiskMap</string>
  <key>CFBundleIconFile</key><string>DiskMap</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

icons=build/DiskMap.iconset
mkdir -p "$icons"
"$app/Contents/MacOS/DiskMap" --icon build/icon.png
for size in 16 32 128 256 512; do
  sips -z $size $size build/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) build/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/DiskMap.icns"

codesign --force --sign - "$app"
echo "Built $app"
