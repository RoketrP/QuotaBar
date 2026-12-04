#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$root"
plist=Config/Info.plist
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
minimum=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist")
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
if [ "$(swift scripts/sign_update.swift public-key)" != "$public_key" ]; then
  echo "The local signing key does not match the public key embedded in QuotaBar." >&2
  exit 1
fi
filename="QuotaBar-v$version-macOS-arm64.zip"
archive="dist/$filename"
(cd dist && shasum -a 256 -c "$filename.sha256") >&2
signature=$(swift scripts/sign_update.swift sign "$archive")
length=$(stat -f %z "$archive")

cat <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>QuotaBar Updates</title>
    <link>https://roketrp.github.io/QuotaBar/</link>
    <description>Stable releases of QuotaBar for Apple silicon.</description>
    <item>
      <title>QuotaBar $version</title>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/RoketrP/QuotaBar/releases/tag/v$version</sparkle:releaseNotesLink>
      <enclosure url="https://github.com/RoketrP/QuotaBar/releases/download/v$version/$filename"
                 length="$length" type="application/zip" sparkle:edSignature="$signature" />
    </item>
  </channel>
</rss>
EOF
