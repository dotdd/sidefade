#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
swift build -c release --product Sidefade -debug-info-format none --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security"
app="$PWD/dist/Sidefade.app"
sparkle="$PWD/.build/artifacts/sparkle/Sparkle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp .build/release/Sidefade "$app/Contents/MacOS/Sidefade"
/usr/bin/ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Sidefade</string>
    <key>CFBundleIdentifier</key><string>local.sidefade.app</string>
    <key>CFBundleName</key><string>Sidefade</string>
    <key>CFBundleDisplayName</key><string>Sidefade</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.8.0</string>
    <key>CFBundleVersion</key><string>10</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>SUFeedURL</key><string>https://github.com/dotdd/sidefade/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key><string>3jclUuwINV30vjOlgjZt5nJJo2uiWeECvq1tX/kQzRc=</string>
    <key>SUEnableAutomaticChecks</key><false/>
    <key>SUAutomaticallyUpdate</key><false/>
    <key>SUAllowsAutomaticUpdates</key><true/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SURequireSignedFeed</key><true/>
    <key>SUSignedFeedFailureExpirationInterval</key><integer>0</integer>
</dict></plist>
PLIST
# File Provider folders can attach Finder metadata to app bundles and nested helpers.
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --verify --deep --strict "$app"
/usr/bin/ditto -c -k --keepParent --norsrc "$app" "$PWD/dist/Sidefade.zip"
printf 'Built %s\n' "$app"
