#!/bin/sh
# Package uniform downscales of the owner's generated, square, transparent source.
set -eu
cd "$(dirname "$0")/.."
SOURCE=Resources/Branding/GlowingApple.png
ICONSET=build/branding/GlowingApple.iconset
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -Z "$size" "$SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" "$SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
sips -Z 128 "$SOURCE" --out Resources/Branding/GlowingApple-Island.png >/dev/null
