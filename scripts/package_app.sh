#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
identity="${SIGN_IDENTITY:--}"
case "${CONFIGURATION:-debug}" in
  debug) configuration=Debug ;;
  release) configuration=Release ;;
  *) echo "CONFIGURATION must be debug or release." >&2; exit 64 ;;
esac
cd "$root"
scripts/vendor_sparkle.sh

staging=$(mktemp -d "${TMPDIR:-/private/tmp}/quotabar-package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
if [ "$identity" = "-" ]; then
  set -- ENABLE_HARDENED_RUNTIME=NO "$@"
fi
xcodebuild -project QuotaBar.xcodeproj -scheme QuotaBar -configuration "$configuration" \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$staging" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" \
  QUOTABAR_CODEX_VERSION="${QUOTABAR_CODEX_VERSION:-0.136.0}" "$@" build >&2

app="$staging/Build/Products/$configuration/QuotaBar.app"
codesign --verify --deep --strict "$app"
test -x "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"
if xattr -p com.apple.quarantine "$app/Contents/Helpers/codex" >/dev/null 2>&1; then
  echo "The bundled Codex executable retained local download metadata." >&2
  exit 1
fi
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
filename="QuotaBar-v$version-macOS-arm64.zip"
mkdir -p dist
ditto -c -k --norsrc --keepParent "$app" "$staging/$filename"
mv -f "$staging/$filename" "dist/$filename"
(cd dist && shasum -a 256 "$filename" > "$filename.sha256")

if [ -n "${LOCAL_INSTALL_PATH:-}" ]; then
  case "$LOCAL_INSTALL_PATH" in
    /*.app) ;;
    *) echo "LOCAL_INSTALL_PATH must be an absolute path ending in .app." >&2; exit 64 ;;
  esac
  if [ -e "$LOCAL_INSTALL_PATH" ]; then
    echo "LOCAL_INSTALL_PATH already exists. Remove or move the previous copy first." >&2
    exit 1
  fi
  mkdir -p "$(dirname "$LOCAL_INSTALL_PATH")"
  ditto "$app" "$LOCAL_INSTALL_PATH"
  codesign --verify --deep --strict "$LOCAL_INSTALL_PATH"
  echo "$LOCAL_INSTALL_PATH"
fi

echo "$root/dist/$filename"
echo "$root/dist/$filename.sha256"
