#!/bin/zsh
# 编译并打包 简光.便签.app（默认 Universal 通用二进制：Apple Silicon arm64 + Intel x86_64，macOS 13+）
# 快捷开发单架构编译：BUILD_ARCH=arm64 ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

if [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
elif [ -d "/Applications/Xcode-beta.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
fi

BUILD_ARCH="${BUILD_ARCH:-universal}"
APP_NAME="简光.便签.app"
OUT_DIR="build"
OUT_APP="${OUT_DIR}/${APP_NAME}"

# 在不会被 iCloud/Finder 同步污染的 /tmp 目录里组装与签名，防止 detritus 导致 codesign 失败
STAGE="$(mktemp -d /tmp/lumo-notes-build.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p .build "$OUT_DIR"

# 图标不存在时，从源设计稿 assets/AppIcon-source.png 生成 .icns
if [ ! -f "AppIcon.icns" ]; then
    echo "生成图标…"
    ICONSET="${STAGE}/AppIcon.iconset"
    mkdir -p "$ICONSET"
    SRC="assets/AppIcon-source.png"
    for spec in \
        "16:icon_16x16" "32:icon_16x16@2x" \
        "32:icon_32x32" "64:icon_32x32@2x" \
        "128:icon_128x128" "256:icon_128x128@2x" \
        "256:icon_256x256" "512:icon_256x256@2x" \
        "512:icon_512x512" "1024:icon_512x512@2x"
    do
        px="${spec%%:*}"
        name="${spec##*:}"
        sips -z "$px" "$px" "$SRC" --out "$ICONSET/$name.png" > /dev/null
    done
    iconutil -c icns "$ICONSET" -o AppIcon.icns
fi

BIN_PATH="${STAGE}/LumoNotes"
if [ "$BUILD_ARCH" = "universal" ]; then
    echo "编译 arm64…"
    xcrun swiftc -O -swift-version 5 -target arm64-apple-macos13.0 Sources/*.swift -o "${STAGE}/LumoNotes-arm64"
    echo "编译 x86_64…"
    xcrun swiftc -O -swift-version 5 -target x86_64-apple-macos13.0 Sources/*.swift -o "${STAGE}/LumoNotes-x86_64"
    echo "合并 Universal 通用二进制…"
    lipo -create "${STAGE}/LumoNotes-arm64" "${STAGE}/LumoNotes-x86_64" -output "$BIN_PATH"
elif [ "$BUILD_ARCH" = "arm64" ]; then
    echo "编译 arm64…"
    xcrun swiftc -O -swift-version 5 -target arm64-apple-macos13.0 Sources/*.swift -o "$BIN_PATH"
elif [ "$BUILD_ARCH" = "x64" ] || [ "$BUILD_ARCH" = "x86_64" ]; then
    echo "编译 x86_64…"
    xcrun swiftc -O -swift-version 5 -target x86_64-apple-macos13.0 Sources/*.swift -o "$BIN_PATH"
else
    echo "不支持的 BUILD_ARCH: $BUILD_ARCH（可选: universal / arm64 / x64）" >&2
    exit 1
fi

APP="${STAGE}/${APP_NAME}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/zh-Hans.lproj" "$APP/Contents/Resources/en.lproj"
cp "$BIN_PATH" "$APP/Contents/MacOS/LumoNotes"
chmod +x "$APP/Contents/MacOS/LumoNotes"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp zh-Hans.lproj/InfoPlist.strings "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
cp en.lproj/InfoPlist.strings "$APP/Contents/Resources/en.lproj/InfoPlist.strings"

if [ -n "${APP_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION}" "$APP/Contents/Info.plist"
fi

xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

rm -rf "$OUT_APP"
ditto --norsrc --noextattr --noqtn "$APP" "$OUT_APP"

echo "✅ 打包完成: $PWD/$OUT_APP"
echo "   架构: $(lipo -info "$OUT_APP/Contents/MacOS/LumoNotes")"
echo "   大小: $(du -sh "$OUT_APP" | cut -f1)"
