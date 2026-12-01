#!/bin/sh
# Stage and verify locally, then keep one canonical runnable app. Never publishes.
set -eu
cd "$(dirname "$0")/.."
IDENTITY="${1:?Usage: sh scripts/sign-local-development.sh SHA1-of-Apple-Development-identity}"
case "$IDENTITY" in *[!0-9A-Fa-f]*|'') echo 'Expected identity SHA1 fingerprint' >&2; exit 2 ;; esac
[ "${#IDENTITY}" -eq 40 ] || exit 2
security find-identity -v -p codesigning | awk -v wanted="$IDENTITY" '
    toupper($2) == toupper(wanted) && /"Apple Development:/ { found=1 }
    END { exit !found }' || { echo 'A valid Apple Development identity is required.' >&2; exit 1; }
# Refuse to replace any running main app, including another LogoLight checkout.
if pgrep -x LogoLight >/dev/null; then
    echo 'Quit LogoLight normally before replacing its signed bundle.' >&2
    exit 1
fi
SOURCE=build/LogoLight.app
TARGET=build/.development-signing/LogoLight.app
EXT=Contents/PlugIns/LogoLightActivities.appex
[ -d "$SOURCE/$EXT" ] || { echo 'Build the native activity candidate first.' >&2; exit 1; }
mkdir -p build/.development-signing build/rollback
ditto "$SOURCE" "$TARGET"
codesign --force --sign "$IDENTITY" --options runtime --timestamp=none \
    --entitlements LiveActivity/Activities.entitlements "$TARGET/$EXT"
codesign --force --sign "$IDENTITY" --options runtime --timestamp=none "$TARGET"
codesign --verify --strict --deep "$TARGET"
team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
APP_TEAM="$(team "$TARGET")"
[ -n "$APP_TEAM" ] && [ "$APP_TEAM" != 'not set' ] && [ "$APP_TEAM" = "$(team "$TARGET/$EXT")" ]
# Preserve the old signature without leaving a second launchable bundle registered.
BACKUP="build/rollback/LogoLight-before-development-$(date +%Y%m%d-%H%M%S)-$$.zip"
ditto -c -k --keepParent "$SOURCE" "$BACKUP"
ditto "$TARGET" "$SOURCE"
codesign --verify --strict --deep "$SOURCE"
rm -rf "$TARGET"
echo "Local development candidate: $SOURCE (Team ID verified). Not launched."
echo "Rollback archive: $BACKUP"
