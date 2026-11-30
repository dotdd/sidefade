#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
swift build -c release --product Sidefade -debug-info-format none --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security"
app="$PWD/dist/Sidefade.app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/Sidefade "$app/Contents/MacOS/Sidefade"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Sidefade</string>
    <key>CFBundleIdentifier</key><string>local.sidefade.app</string>
    <key>CFBundleName</key><string>Sidefade</string>
    <key>CFBundleDisplayName</key><string>Sidefade</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.5.0</string>
    <key>CFBundleVersion</key><string>7</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# File Provider folders can attach Finder metadata to newly signed bundles.
# Remove it on both sides of signing so rebuilding the bundle also works.
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --verify --strict "$app"
/usr/bin/ditto -c -k --keepParent --norsrc "$app" "$PWD/dist/Sidefade.zip"
printf 'Built %s\n' "$app"
