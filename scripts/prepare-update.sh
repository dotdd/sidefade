#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

sparkle_tools="$PWD/.build/artifacts/sparkle/Sparkle/bin"
archive="$PWD/dist/Sidefade.zip"
scratch=$(mktemp -d "$PWD/.build/sidefade-update.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
plist="$scratch/Info.plist"
unzip -p "$archive" Sidefade.app/Contents/Info.plist > "$plist"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
account=$(plutil -extract CFBundleIdentifier raw -o - "$plist")
expected_key=$(plutil -extract SUPublicEDKey raw -o - "$plist")
signing_key=$("$sparkle_tools/generate_keys" --account "$account" -p)
if [[ "$signing_key" != "$expected_key" ]]; then
    echo 'The Keychain signing key must match the public key in Sidefade.app.' >&2
    exit 1
fi

releases="https://github.com/dotdd/sidefade/releases"
cp "$archive" "$scratch/Sidefade.zip"
cp RELEASE_NOTES.md "$scratch/Sidefade.md"
"$sparkle_tools/generate_appcast" --account "$account" \
    --download-url-prefix "$releases/download/v$version/" \
    --link "$releases/tag/v$version" --full-release-notes-url "$releases" \
    --embed-release-notes --maximum-deltas 0 "$scratch"
"$sparkle_tools/sign_update" --account "$account" --verify "$scratch/appcast.xml"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$scratch/appcast.xml")
"$sparkle_tools/sign_update" --account "$account" --verify "$scratch/Sidefade.zip" "$signature"
cp "$scratch/appcast.xml" "$PWD/dist/appcast.xml"
printf 'Prepared dist/appcast.xml for v%s\n' "$version"
