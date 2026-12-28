#!/bin/zsh
# 打包发版产物：./release.sh
# 生成：
#   build/简光.便签-<版本>.dmg
#   build/Lumo-Notes-<版本>-macOS-universal.zip
# 签名策略：自动使用环境变量 LUMO_SIGN_IDENTITY 或本机钥匙串首个有效 Developer ID Application 证书；
#          未配置证书或 CI 环境自动降级为 ad-hoc (-) 签名。
# 可选公证：若设置了 LUMO_NOTARY_PROFILE（通过 xcrun notarytool store-credentials 预先存入钥匙串），
#          将自动对 .app / .dmg 执行 Apple 公证与装订（stapler staple）。
# 非 CI 本机运行时：自动安装至 /Applications/简光.便签.app 并清理 build/ 与其他旧副本，始终仅保留唯一最新版。
set -euo pipefail
cd "$(dirname "$0")"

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

SIGN_IDENTITY="$(resolve_sign_identity)"
LUMO_NO_OPEN=1 ./build.sh

APP="build/简光.便签.app"
INSTALL_APP="/Applications/简光.便签.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="build/简光.便签-${VERSION}.dmg"
ZIP="build/Lumo-Notes-${VERSION}-macOS-universal.zip"

STAGE="$(mktemp -d /tmp/lumo-notes-dmg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/简光.便签.app"
xattr -cr "$STAGE/简光.便签.app"
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$STAGE/简光.便签.app"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$STAGE/简光.便签.app"
fi
codesign --verify --deep --strict "$STAGE/简光.便签.app"

# 先生成 ZIP（供自动更新或公证提交）
rm -f "$ZIP"
ditto -c -k --keepParent --norsrc "$STAGE/简光.便签.app" "$ZIP"

# 可选：对 .app 执行 Apple 公证与装订（staple），再重新打 ZIP
if [ -n "${LUMO_NOTARY_PROFILE:-}" ] && [ "$SIGN_IDENTITY" != "-" ]; then
    echo "提交 .app 进行 Apple 公证（profile: $LUMO_NOTARY_PROFILE）…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$LUMO_NOTARY_PROFILE" --wait
    xcrun stapler staple "$STAGE/简光.便签.app"
    xcrun stapler validate "$STAGE/简光.便签.app"
    rm -f "$ZIP"
    ditto -c -k --keepParent --norsrc "$STAGE/简光.便签.app" "$ZIP"
    echo "✅ .app 公证并装订完成"
fi

ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<'EOF'
【安装说明】
将「简光.便签.app」拖入旁边的 Applications（应用程序）文件夹即可。

【首次打开提示】
若版本尚未完成 Apple 公证，首次打开时系统可能提示“无法验证开发者”，任选一种方式放行（只需一次）：

方式一：右键点击「简光.便签.app」→ 打开 → 弹窗中再点「打开」。
方式二：双击后前往「系统设置 → 隐私与安全性」拉到底部点击「仍要打开」。
方式三（终端）：
        xattr -cr "/Applications/简光.便签.app"

【系统要求】
macOS 13+（支持 Apple Silicon M1–M5 与 Intel 通用架构）

【隐私与开源】
由 简光（https://lumofyi.com）出品 · MIT 开源协议
源码仓库：https://github.com/lumofyi/lumo-notes
数据仅保存在本机或你的 iCloud Drive；AI 周报 API Key 仅存本机钥匙串。
EOF

rm -f "$DMG"
hdiutil create -volname "简光.便签" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" > /dev/null
hdiutil verify "$DMG" > /dev/null

if [ "$SIGN_IDENTITY" != "-" ]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
    codesign --verify "$DMG"
    if [ -n "${LUMO_NOTARY_PROFILE:-}" ]; then
        echo "提交 DMG 进行 Apple 公证（profile: $LUMO_NOTARY_PROFILE）…"
        xcrun notarytool submit "$DMG" --keychain-profile "$LUMO_NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
        xcrun stapler validate "$DMG"
        echo "✅ DMG 公证并装订完成"
    fi
fi

echo "✅ DMG 安装包: $PWD/$DMG ($(du -h "$DMG" | cut -f1))"
echo "   SHA-256: $(shasum -a 256 "$DMG" | awk '{print $1}')"
echo "✅ ZIP 更新包: $PWD/$ZIP ($(du -h "$ZIP" | cut -f1))"
echo "   SHA-256: $(shasum -a 256 "$ZIP" | awk '{print $1}')"

if [ -n "${CI:-}" ] || [ -n "${LUMO_NO_OPEN:-}" ]; then
    exit 0
fi

# 同步更新本地唯一应用并清理 build/简光.便签.app 及其他旧副本
pkill -TERM -f "Contents/MacOS/LumoNotes" 2>/dev/null || true
pkill -TERM -f "Contents/MacOS/DesktopNotes" 2>/dev/null || true
for _ in $(seq 1 16); do
    pgrep -f "Contents/MacOS/LumoNotes" >/dev/null || pgrep -f "Contents/MacOS/DesktopNotes" >/dev/null || break
    sleep 0.5
done

rm -rf "$INSTALL_APP"
ditto --norsrc --noextattr --noqtn "$STAGE/简光.便签.app" "$INSTALL_APP"
xattr -cr "$INSTALL_APP"
codesign --verify --deep --strict "$INSTALL_APP"
rm -rf "$APP"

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
