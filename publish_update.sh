#!/bin/zsh
# 可选：用于自托管服务器的更新发布脚本（开源默认使用 GitHub Releases CI 自动发布）。
#
# 用法：
#   LUMO_DEPLOY_HOST="user@your-server" \
#   LUMO_DEPLOY_DIR="/opt/lumo-notes/dl" \
#   LUMO_PUBLIC_BASE="https://notes-api.example.com/dl" \
#   ./publish_update.sh "这次更新了什么"
set -euo pipefail
cd "$(dirname "$0")"

SERVER_HOST="${LUMO_DEPLOY_HOST:-}"
SERVER_DL_DIR="${LUMO_DEPLOY_DIR:-/opt/lumo-notes/dl}"
PUBLIC_BASE="${LUMO_PUBLIC_BASE:-}"
NOTES="${1:-}"

if [ -z "$SERVER_HOST" ] || [ -z "$PUBLIC_BASE" ] || [ -z "$NOTES" ]; then
    echo "用法: LUMO_DEPLOY_HOST=user@host LUMO_PUBLIC_BASE=https://example.com/dl ./publish_update.sh \"更新说明\""
    exit 1
fi

./release.sh

APP="build/简光.便签.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="build/Lumo-Notes-${VERSION}-macOS-universal.zip"
ZIP_NAME="$(basename "$ZIP")"
SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')

NOTES_JSON=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1], ensure_ascii=False))' "$NOTES")
UPDATE_JSON=$(mktemp)
trap 'rm -f "$UPDATE_JSON"' EXIT

cat > "$UPDATE_JSON" <<EOF
{"version":"${VERSION}","notes":${NOTES_JSON},"downloadURL":"${PUBLIC_BASE%/}/${ZIP_NAME}","sha256":"${SHA}"}
EOF

echo "上传到 ${SERVER_HOST}:${SERVER_DL_DIR}/ …"
scp "$ZIP" "${SERVER_HOST}:${SERVER_DL_DIR}/${ZIP_NAME}"
scp "$UPDATE_JSON" "${SERVER_HOST}:${SERVER_DL_DIR}/update.json"

echo "✅ v${VERSION} 已发布: ${PUBLIC_BASE%/}/update.json"
