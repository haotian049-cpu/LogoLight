#!/bin/sh
# Invoked only for the explicit local native-activity candidate, with SDK 27.3+.
set -eu
cd "$(dirname "$0")/.."
APP=build/LogoLight.app
APPEX="$APP/Contents/PlugIns/LogoLightActivities.appex"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
OBJ=build/activities
mkdir -p "$OBJ"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
xcrun swiftc -module-name LogoLightActivities -O -whole-module-optimization -swift-version 6 \
    -DLOGOLIGHT_NATIVE_ACTIVITY -DLOGOLIGHT_ACTIVITY_EXTENSION -sdk "$SDK" -target arm64-apple-macos27.3 \
    -emit-const-values-path "$OBJ/LogoLightActivities.swiftconstvalues" \
    -const-gather-protocols-list LiveActivity/const_extract_protocols.json \
    -application-extension -parse-as-library \
    -Xlinker -application_extension -Xlinker -e -Xlinker _NSExtensionMain \
    Sources/LogoLightCore/IslandConsole.swift Sources/LogoLight/FocusActivityAttributes.swift \
    Sources/LogoLight/IslandConsoleIntent.swift LiveActivity/FocusWidget.swift \
    -o "$APPEX/Contents/MacOS/LogoLightActivities"
cp LiveActivity/Info.plist "$APPEX/Contents/Info.plist"
cp Resources/Branding/GlowingApple-Island.png "$APPEX/Contents/Resources/GlowingApple-Island.png"
ASSETS="$OBJ/Branding.xcassets"
mkdir -p "$ASSETS/GlowingApple.imageset"
cp Resources/Branding/GlowingApple-Island.png "$ASSETS/GlowingApple.imageset/GlowingApple.png"
printf '%s\n' '{"info":{"version":1,"author":"xcode"}}' > "$ASSETS/Contents.json"
printf '%s\n' '{"images":[{"idiom":"universal","filename":"GlowingApple.png","scale":"1x"}],"info":{"version":1,"author":"xcode"}}' > "$ASSETS/GlowingApple.imageset/Contents.json"
xcrun actool --compile "$APPEX/Contents/Resources" --platform macosx --minimum-deployment-target 27.3 \
    --output-format human-readable-text --errors "$ASSETS" > "$OBJ/assets.log" 2>&1 \
    || { cat "$OBJ/assets.log" >&2; exit 1; }
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APPEX/Contents/Info.plist"
# Reuse upstream metadata extraction so the OS resolves LiveActivityIntent in the host app.
PROCESSOR="$(xcrun --find appintentsmetadataprocessor)"
TOOLCHAIN="$(cd "$(dirname "$PROCESSOR")/../.." && pwd)"
: > "$OBJ/none.txt"
printf '%s\n' Sources/LogoLightCore/IslandConsole.swift Sources/LogoLight/FocusActivityAttributes.swift \
    Sources/LogoLight/IslandConsoleIntent.swift LiveActivity/FocusWidget.swift > "$OBJ/extension-sources.txt"
printf '%s\n' "$OBJ/LogoLightActivities.swiftconstvalues" > "$OBJ/extension-values.txt"
find Sources/LogoLight -name '*.swift' > "$OBJ/app-sources.txt"
find .build/out/Intermediates.noindex/LogoLight.build/Release/LogoLight-p.build -name '*.swiftconstvalues' > "$OBJ/app-values.txt"
extract() {
    "$PROCESSOR" --toolchain-dir "$TOOLCHAIN" --module-name "$1" --sdk-root "$SDK" \
        --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
        --platform-family macOS --deployment-target "$5" --target-triple "arm64-apple-macos$5" \
        --bundle-identifier "$2" --output "$3/Contents/Resources" \
        --binary-file "$3/Contents/MacOS/$1" --source-file-list "$OBJ/$4-sources.txt" \
        --swift-const-vals-list "$OBJ/$4-values.txt" --metadata-file-list "$OBJ/none.txt" \
        --static-metadata-file-list "$OBJ/none.txt" --compile-time-extraction --deployment-aware-processing \
        --no-app-shortcuts-localization
    test -d "$3/Contents/Resources/Metadata.appintents"
}
extract LogoLight local.logolight.Study "$APP" app 14.0
extract LogoLightActivities local.logolight.Study.ConsoleActivities "$APPEX" extension 27.3
codesign --force --sign - --options runtime --timestamp=none \
    --entitlements LiveActivity/Activities.entitlements "$APPEX"
/usr/libexec/PlistBuddy -c 'Set :NSSupportsLiveActivities true' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes array' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0 dict' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLName string local.logolight.Study.timer' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLSchemes array' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string logolight-local' "$APP/Contents/Info.plist"
