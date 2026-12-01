#!/bin/sh
# Builds build/LogoLight.app directly without compiling/deleting unused upstream extensions.
#
# Environment overrides:
#   VERSION                   marketing version (default: 0.1.0)
#   BUILD_NUMBER              bundle build number (default: previous + 1)
#   BUNDLE_ID                 bundle identifier (default: local.logolight.Study)
#   LOGOLIGHT_NATIVE_ACTIVITY set to 1 (with macOS 27.3+ SDK) to embed Live Activity extension
set -eu

cd "$(dirname "$0")/.."

if [ "${SIGN_IDENTITY:--}" != "-" ]; then
    echo "build-local-app.sh creates an ad-hoc build; use scripts/sign-local-development.sh for a development Team ID." >&2
    exit 1
fi

APP="build/LogoLight.app"
BUNDLE_ID="${BUNDLE_ID:-local.logolight.Study}"
VERSION="${VERSION:-0.1.0}"

PREVIOUS_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || echo 0)"
case "$PREVIOUS_BUILD" in *[!0-9]*|'') PREVIOUS_BUILD=0 ;; esac
BUILD_NUMBER="${BUILD_NUMBER:-$((PREVIOUS_BUILD + 1))}"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
set --
if [ "${LOGOLIGHT_NATIVE_ACTIVITY:-0}" = 1 ]; then
    set -- -Xswiftc -DLOGOLIGHT_NATIVE_ACTIVITY
fi

echo "==> Building release binary"
swift build -c release --product LogoLight \
    "$@" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION"
BIN="$(swift build -c release --product LogoLight --show-bin-path)/LogoLight"
vtool -show-build "$BIN" | grep -q "sdk $SDK_VERSION" || {
    echo "error: $BIN doesn't record SDK $SDK_VERSION" >&2
    exit 1
}

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LogoLight"

sed -e "s/\$(BUNDLE_ID)/$BUNDLE_ID/g" \
    -e "s/\$(VERSION)/$VERSION/g" \
    -e "s/\$(BUILD_NUMBER)/$BUILD_NUMBER/g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :LogoLightStepsAsideForCodeman' "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName LogoLight 本地版' "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [ -d Resources/Branding ]; then
    mkdir -p "$APP/Contents/Resources/Branding"
    cp Resources/Branding/GlowingApple-Island.png "$APP/Contents/Resources/Branding/GlowingApple-Island.png"
fi

if ACTOOL="$(xcrun --find actool 2>/dev/null)"; then
    ASSETS="build/assets/Assets.xcassets"
    rm -rf build/assets
    mkdir -p "$ASSETS/AppIcon.appiconset"
    iconutil -c iconset Resources/AppIcon.icns -o build/assets/AppIcon.iconset
    cp build/assets/AppIcon.iconset/*.png "$ASSETS/AppIcon.appiconset/"
    {
        printf '{ "images": [\n'
        sep=""
        for size in 16 32 128 256 512; do
            for scale in 1 2; do
                [ "$scale" = 1 ] && file="icon_${size}x${size}.png" || file="icon_${size}x${size}@2x.png"
                printf '%s  { "idiom": "mac", "size": "%sx%s", "scale": "%sx", "filename": "%s" }' "$sep" "$size" "$size" "$scale" "$file"
                sep=",
"
            done
        done
        printf '\n], "info": { "version": 1, "author": "xcode" } }\n'
    } > "$ASSETS/AppIcon.appiconset/Contents.json"
    printf '{ "info": { "version": 1, "author": "xcode" } }\n' > "$ASSETS/Contents.json"
    "$ACTOOL" --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
        --app-icon AppIcon --output-partial-info-plist build/assets/partial.plist \
        --output-format human-readable-text --errors "$ASSETS" > build/assets/actool.log 2>&1 \
        || { cat build/assets/actool.log >&2; exit 1; }
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP/Contents/Info.plist"
fi

if [ "${LOGOLIGHT_NATIVE_ACTIVITY:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Add :NSSupportsLiveActivities bool true' "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :LSUIElement false' "$APP/Contents/Info.plist"
    sh scripts/build-live-activity.sh
fi

echo "==> Signing $APP (ad-hoc, hardened runtime)"
codesign --force --sign - --options runtime --timestamp=none "$APP"
codesign --verify --strict --deep "$APP"
echo "==> Built $APP ($VERSION, build $BUILD_NUMBER)"
