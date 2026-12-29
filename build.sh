#!/bin/zsh
# 编译并打包 简光.便签.app（默认 Universal 通用二进制：Apple Silicon arm64 + Intel x86_64，macOS 13+）
# 签名策略（自动检测，仓库内不硬编码任何个人证书信息）：
#   1) 环境变量 LUMO_SIGN_IDENTITY（显式指定证书名或 "-"）
#   2) 非 CI 环境下自动选用本机钥匙串首个有效的 "Developer ID Application:" 证书（启用 Hardened Runtime + Apple Timestamp）
#   3) 未检测到正式证书或处于 CI 环境时，自动回退为 "-"（ad-hoc 本地签名）
# 快捷开发单架构编译：BUILD_ARCH=arm64 ./build.sh
# 本机默认安装到 /Applications/简光.便签.app 并清理所有旧副本（始终仅保留唯一最新版）；
# CI 或传 LUMO_NO_OPEN=1 时仅输出到 build/简光.便签.app。
set -euo pipefail
cd "$(dirname "$0")"

if [ -d "/Applications/Xcode.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
elif [ -d "/Applications/Xcode-beta.app" ]; then
    export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
elif [ -d "$HOME/Applications/Xcode-27.3/Xcode.app" ]; then
    export DEVELOPER_DIR="$HOME/Applications/Xcode-27.3/Xcode.app/Contents/Developer"
fi

resolve_sign_identity() {
    if [ -n "${LUMO_SIGN_IDENTITY:-}" ]; then
        printf '%s' "$LUMO_SIGN_IDENTITY"
        return
    fi
    if [ -n "${CI:-}" ]; then
        printf '%s' "-"
        return
    fi
    local detected
    detected="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -v 'CSSMERR_TP_CERT_REVOKED' \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
        | head -n 1 || true)"
    if [ -n "$detected" ]; then
        printf '%s' "$detected"
    else
        printf '%s' "-"
    fi
}

sign_app_bundle() {
    local target="$1"
    local identity="$2"
    xattr -cr "$target"
    if [ "$identity" = "-" ]; then
        codesign --force --deep --sign - "$target"
    else
        codesign --force --deep --options runtime --timestamp --sign "$identity" "$target"
    fi
    codesign --verify --deep --strict "$target"
}

SIGN_IDENTITY="$(resolve_sign_identity)"
BUILD_ARCH="${BUILD_ARCH:-universal}"
APP_NAME="简光.便签.app"
OUT_DIR="build"
OUT_APP="${OUT_DIR}/${APP_NAME}"
INSTALL_APP="/Applications/${APP_NAME}"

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

echo "代码签名: $([ "$SIGN_IDENTITY" = "-" ] && echo "ad-hoc 本地签名 (-)" || echo "$SIGN_IDENTITY (Hardened Runtime + Timestamp)")"
sign_app_bundle "$APP" "$SIGN_IDENTITY"

rm -rf "$OUT_APP"
ditto --norsrc --noextattr --noqtn "$APP" "$OUT_APP"

echo "✅ 打包完成: $PWD/$OUT_APP"
echo "   架构: $(lipo -info "$OUT_APP/Contents/MacOS/LumoNotes")"
echo "   大小: $(du -sh "$OUT_APP" | cut -f1)"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E 'Authority=|TeamIdentifier=|Signature=|Timestamp=' | sed 's/^/   /' || true

# CI 或 release.sh 调用时仅保留 build/ 产物，不动本机 /Applications
if [ -n "${CI:-}" ] || [ -n "${LUMO_NO_OPEN:-}" ]; then
    exit 0
fi

# ---- 本机安装：退出旧版本 → 安装到 /Applications/简光.便签.app → 清理全部旧副本 → 刷新登记并启动 ----
echo "正在更新本地唯一应用: $INSTALL_APP …"
pkill -TERM -f "Contents/MacOS/LumoNotes" 2>/dev/null || true
pkill -TERM -f "Contents/MacOS/DesktopNotes" 2>/dev/null || true
for _ in $(seq 1 16); do
    pgrep -f "Contents/MacOS/LumoNotes" >/dev/null || pgrep -f "Contents/MacOS/DesktopNotes" >/dev/null || break
    sleep 0.5
done

rm -rf "$INSTALL_APP"
ditto --norsrc --noextattr --noqtn "$APP" "$INSTALL_APP"
xattr -cr "$INSTALL_APP"
codesign --verify --deep --strict "$INSTALL_APP"

rm -rf "$OUT_APP"

# 清理全盘其他重复/旧副本（移至废纸篓，始终仅保留 /Applications/简光.便签.app）
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
TS="$(date +%s)"
mdfind "kMDItemCFBundleIdentifier == 'com.lumofyi.lumo-notes' || kMDItemCFBundleIdentifier == 'local.desktopnotes' || kMDItemFSName == 'Lumo Notes.app' || kMDItemFSName == '简光.便签.app'" 2>/dev/null | while IFS= read -r p; do
    case "$p" in
        "$INSTALL_APP"|"$INSTALL_APP"/*|*/.Trash/*|"") continue ;;
    esac
    if [ -e "$p" ]; then
        mv "$p" "$HOME/.Trash/old-${TS}-$(basename "$p")" && echo "旧副本已移至废纸篓: $p" || echo "警告：无法移动旧副本: $p" >&2
    fi
done

[ -x "$LSREG" ] && "$LSREG" -f "$INSTALL_APP" 2>/dev/null || true
open "$INSTALL_APP"
echo "✅ 已安装并启动唯一最新版: $INSTALL_APP"
