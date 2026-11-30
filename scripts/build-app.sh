#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache"
swift build -c release --product Sidefade -debug-info-format none --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security"
dist="$PWD/dist"
# Assemble and sign outside File Provider folders, which can attach Finder metadata.
staging=$(mktemp -d "${TMPDIR:-/tmp}/sidefade-build.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/Sidefade.app"
sparkle="$PWD/.build/artifacts/sparkle/Sparkle"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp .build/release/Sidefade "$app/Contents/MacOS/Sidefade"
/usr/bin/ditto --norsrc --noextattr --noacl "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
cp -X RELEASE_NOTES.md "$app/Contents/Resources/ReleaseNotes.md"
copy_strings() {
    mkdir -p "$app/Contents/Resources/$2.lproj"
    cp -X "Resources/Localizations/$1.lproj/Localizable.strings" "$app/Contents/Resources/$2.lproj/Localizable.strings"
}
for directory in Resources/Localizations/*.lproj; do
    locale=${directory##*/}
    copy_strings "${locale%.lproj}" "${locale%.lproj}"
done
while read -r locale source; do
    copy_strings "$source" "$locale"
done < Resources/locale-aliases.txt
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>Sidefade</string>
    <key>CFBundleIdentifier</key><string>local.sidefade.app</string>
    <key>CFBundleName</key><string>Sidefade</string>
    <key>CFBundleDisplayName</key><string>Sidefade</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.9.2</string>
    <key>CFBundleVersion</key><string>14</string>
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
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
/usr/bin/ditto -c -k --keepParent --norsrc "$app" "$staging/Sidefade.zip"
mkdir -p "$dist"
if [[ -e "$dist/Sidefade.app" ]]; then
    mv "$dist/Sidefade.app" "$staging/previous.app"
fi
if ! mv "$app" "$dist/Sidefade.app"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$dist/Sidefade.app"
    fi
    exit 1
fi
mv -f "$staging/Sidefade.zip" "$dist/Sidefade.zip"
printf 'Built %s\n' "$dist/Sidefade.app"
