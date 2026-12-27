#!/bin/zsh
# 打包发版产物：./release.sh
# 生成：
#   build/简光.便签-<版本>.dmg
#   build/Lumo-Notes-<版本>-macOS-universal.zip
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

APP="build/简光.便签.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="build/简光.便签-${VERSION}.dmg"
ZIP="build/Lumo-Notes-${VERSION}-macOS-universal.zip"

STAGE="$(mktemp -d /tmp/lumo-notes-dmg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/简光.便签.app"
xattr -cr "$STAGE/简光.便签.app"
codesign --force --deep --sign - "$STAGE/简光.便签.app"
codesign --verify --deep --strict "$STAGE/简光.便签.app"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<'EOF'
【安装说明】
将「简光.便签.app」拖入旁边的 Applications（应用程序）文件夹即可。

【首次打开（重要）】
本开源版本采用 ad-hoc 本地签名（未购买 Apple 开发者公证证书），首次打开可能提示
“无法验证开发者”。任选一种方式放行（只需一次）：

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

rm -f "$DMG" "$ZIP"
hdiutil create -volname "简光.便签" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" > /dev/null
hdiutil verify "$DMG" > /dev/null

ditto -c -k --keepParent --norsrc "$STAGE/简光.便签.app" "$ZIP"

echo "✅ DMG 安装包: $PWD/$DMG ($(du -h "$DMG" | cut -f1))"
echo "   SHA-256: $(shasum -a 256 "$DMG" | awk '{print $1}')"
echo "✅ ZIP 更新包: $PWD/$ZIP ($(du -h "$ZIP" | cut -f1))"
echo "   SHA-256: $(shasum -a 256 "$ZIP" | awk '{print $1}')"
