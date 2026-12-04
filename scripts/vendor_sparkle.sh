#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
version=2.10.1
checksum=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
destination="$root/.build/Sparkle-$version"

if [ -f "$destination/LICENSE" ] && [ -f "$destination/Sparkle.framework/Versions/B/Sparkle" ]; then
  exit 0
fi

mkdir -p "$root/.build"
staging=$(mktemp -d "$root/.build/sparkle.XXXXXX")
trap 'rm -rf "$staging"' EXIT
archive="${SPARKLE_ARCHIVE_PATH:-$staging/Sparkle.tar.xz}"
if [ -z "${SPARKLE_ARCHIVE_PATH:-}" ]; then
  curl --fail --silent --show-error --location \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" \
    --output "$archive"
fi
actual=$(shasum -a 256 "$archive")
if [ "${actual%% *}" != "$checksum" ]; then
  echo "Sparkle archive checksum does not match version $version." >&2
  exit 1
fi
mkdir "$staging/vendor"
tar -xf "$archive" -C "$staging/vendor" ./Sparkle.framework ./LICENSE
mv "$staging/vendor" "$destination"
