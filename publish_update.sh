#!/bin/bash
# 一键发布简光.便签（Lumo Notes）到简光自有服务器（app-admin.lumofyi.com, product=notes）：
# 上传 zip（自动更新用）和 dmg（官网首次下载用），增量合并并校验版本清单。
#
# 用法：
#   ./publish_update.sh 1.2.1 [--publish] [--dry-run] [--force]
#
# 令牌来源（绝不要把令牌提交到 git 仓库）：
#   1) 环境变量 LUMO_ADMIN_TOKEN
#   2) ~/.config/lumo/admin-token（文件权限必须是 600）
# 更新日志自动读取顺序：release-notes/<版本>.txt -> CHANGELOG.md 对应 ## v<版本> 区块。
set -euo pipefail
cd "$(dirname "$0")"

VER="${1:-}"
[ -n "$VER" ] || { sed -n '5,12p' "$0"; exit 2; }
shift

PUBLISH=0; DRY=0; FORCE=0
for a in "$@"; do
  case "$a" in
    --publish) PUBLISH=1 ;;
    --dry-run) DRY=1 ;;
    --force) FORCE=1 ;;
    *) echo "未知参数：$a" >&2; exit 2 ;;
  esac
done

[[ "$VER" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || { echo "版本号格式不对（例：1.2.1）" >&2; exit 2; }

LUMO_ADMIN_URL="${LUMO_ADMIN_URL:-https://app-admin.lumofyi.com}"
PUBLIC_UPDATE_URL="${LUMO_PUBLIC_UPDATE_URL:-https://app.lumofyi.com/api/v1/release/notes/update.json}"

if [ -z "${LUMO_ADMIN_TOKEN:-}" ]; then
  TOKEN_FILE="${LUMO_TOKEN_FILE:-$HOME/.config/lumo/admin-token}"
  [ -f "$TOKEN_FILE" ] || { echo "没有令牌：请设置 LUMO_ADMIN_TOKEN 或创建 $TOKEN_FILE（权限 600）" >&2; exit 1; }
  PERM="$(stat -f '%Lp' "$TOKEN_FILE")"
  [ "$PERM" = "600" ] || { echo "令牌文件权限过宽（当前 $PERM）：请执行 chmod 600 $TOKEN_FILE" >&2; exit 1; }
  LUMO_ADMIN_TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
  case "$LUMO_ADMIN_TOKEN" in
    \"*\") LUMO_ADMIN_TOKEN="${LUMO_ADMIN_TOKEN#\"}"; LUMO_ADMIN_TOKEN="${LUMO_ADMIN_TOKEN%\"}" ;;
    \'*\') LUMO_ADMIN_TOKEN="${LUMO_ADMIN_TOKEN#\'}"; LUMO_ADMIN_TOKEN="${LUMO_ADMIN_TOKEN%\'}" ;;
  esac
  [ -n "$LUMO_ADMIN_TOKEN" ] || { echo "令牌文件为空：$TOKEN_FILE" >&2; exit 1; }
fi

URL="${LUMO_ADMIN_URL%/}"
BUILD="${LUMO_BUILD_DIR:-build}"
APP="$BUILD/简光.便签.app"
ZIP="$BUILD/Lumo-Notes-${VER}-macOS-universal.zip"
DMG="$BUILD/简光.便签-${VER}.dmg"
[ -f "$DMG" ] || DMG="$BUILD/Lumo-Notes-${VER}-macOS-universal.dmg"
NOTES_FILE="release-notes/${VER}.txt"

[ -f "$ZIP" ] || { echo "找不到 $ZIP，请先运行 ./release.sh" >&2; exit 1; }
HAVE_DMG=0; [ -f "$DMG" ] && HAVE_DMG=1

PLIST="$APP/Contents/Info.plist"
if [ ! -f "$PLIST" ] && [ -f "/Applications/简光.便签.app/Contents/Info.plist" ]; then
  PLIST="/Applications/简光.便签.app/Contents/Info.plist"
fi
[ -f "$PLIST" ] || { echo "找不到 $APP 或 /Applications/简光.便签.app 的 Info.plist，无法核对版本号" >&2; exit 1; }
APPVER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
[ "$APPVER" = "$VER" ] || { echo "版本不一致：app 是 $APPVER，你要发布的是 $VER" >&2; exit 1; }
BUILDNO="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
MINOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST" 2>/dev/null || echo 13.0)"
ZIP_SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 提取更新日志（优先 release-notes/<VER>.txt，其次从 CHANGELOG.md 提取）
python3 -I - "$VER" "$NOTES_FILE" "$TMP/notes.json" <<'PY'
import json, os, re, sys
ver, notes_file, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
lines = []
if os.path.exists(notes_file):
    lines = [l.strip() for l in open(notes_file, encoding="utf-8") if l.strip()]
elif os.path.exists("CHANGELOG.md"):
    text = open("CHANGELOG.md", encoding="utf-8").read()
    m = re.search(rf"## v{re.escape(ver)}\b.*?\n(.*?)(?=\n## v|\Z)", text, re.S)
    if m:
        for raw in m.group(1).splitlines():
            s = raw.strip()
            if not s or s.startswith("###"):
                continue
            if s.startswith("- "):
                s = s[2:].strip()
            lines.append(s)
json.dump(lines, open(out_path, "w", encoding="utf-8"), ensure_ascii=False)
PY

api() {
  local out code
  out="$(curl -sS -w $'\n%{http_code}' -H "Authorization: Bearer $LUMO_ADMIN_TOKEN" -H "X-Requested-With: lumo" "$@")" || return 1
  code="${out##*$'\n'}"
  out="${out%$'\n'*}"
  if [ "$code" -ge 400 ]; then
    echo "服务器返回 $code：$out" >&2
    return 1
  fi
  printf '%s' "$out"
}

api "$URL/admin/api/app-release?product=notes" > "$TMP/cur.json" || { echo "读取线上版本列表失败" >&2; exit 1; }

PLAN="$(python3 -I - "$TMP/cur.json" "$VER" "$ZIP_SHA" "$FORCE" "$HAVE_DMG" "$TMP/notes.json" <<'PY'
import json, sys
cur_path, ver, zsha, force, have_dmg, notes_path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1", sys.argv[5] == "1", sys.argv[6]
releases = json.load(open(cur_path, encoding="utf-8")).get("releases", [])
notes = json.load(open(notes_path, encoding="utf-8"))
rel = next((r for r in releases if r.get("version") == ver), None)
plan = {
    "exists": bool(rel),
    "published": bool(rel and rel.get("published")),
    "up_zip": True,
    "up_dmg": have_dmg,
    "refuse": "",
    "prev_count": len(releases),
}
if rel:
    same = rel.get("sha256") == zsha
    if same and not force:
        plan["up_zip"] = False
    if not same and rel.get("published") and not force:
        plan["refuse"] = f"版本 {ver} 已发布且本地 zip 与线上 SHA-256 不同；如需替换请加 --force"
    if have_dmg and rel.get("dmg_sha256") and not force:
        plan["up_dmg"] = False
if not rel and len(notes) == 0:
    plan["refuse"] = f"新版本 {ver} 缺少更新日志，请提供 release-notes/{ver}.txt 或更新 CHANGELOG.md"
print(json.dumps(plan, ensure_ascii=False))
PY
)"

field() { python3 -I -c "import json,sys;v=json.loads(sys.argv[1])[sys.argv[2]];print(('1' if v else '0') if isinstance(v,bool) else v)" "$PLAN" "$1"; }
REFUSE="$(field refuse)"
[ -z "$REFUSE" ] || { echo "$REFUSE" >&2; exit 1; }
EXISTS="$(field exists)"
UP_ZIP="$(field up_zip)"
UP_DMG="$(field up_dmg)"
WAS_PUB="$(field published)"
PREV_COUNT="$(field prev_count)"

if [ "$PUBLISH" = 1 ]; then STATE='并立即发布'; elif [ "$EXISTS" = 1 ]; then STATE="保持原状态（$([ "$WAS_PUB" = 1 ] && echo 已发布 || echo 草稿)）"; else STATE='存为草稿'; fi
echo "简光.便签 v${VER}（build ${BUILDNO}）→ $([ "$EXISTS" = 1 ] && echo '更新已有版本' || echo '新增版本')，${STATE}（线上原有 ${PREV_COUNT} 条历史）"
echo "  zip：$([ "$UP_ZIP" = 1 ] && echo "上传 $(basename "$ZIP") ($(du -h "$ZIP" | cut -f1))" || echo '线上已有且内容一致，跳过')"
echo "  dmg：$([ "$HAVE_DMG" = 0 ] && echo '无，跳过' || { [ "$UP_DMG" = 1 ] && echo "上传 $(basename "$DMG") ($(du -h "$DMG" | cut -f1))" || echo '线上已有，跳过'; })"
[ "$DRY" = 1 ] && { echo "（--dry-run：仅演示，未上传也未修改线上数据）"; exit 0; }

echo '{}' > "$TMP/zip.json"
echo '{}' > "$TMP/dmg.json"
if [ "$UP_ZIP" = 1 ]; then
  api -X POST -H "Content-Type: application/zip" --data-binary @"$ZIP" \
    "$URL/admin/api/app-release/upload?product=notes&version=${VER}&kind=zip" > "$TMP/zip.json"
  echo "  ✓ zip 上传完成"
fi
if [ "$UP_DMG" = 1 ]; then
  api -X POST -H "Content-Type: application/x-apple-diskimage" --data-binary @"$DMG" \
    "$URL/admin/api/app-release/upload?product=notes&version=${VER}&kind=dmg" > "$TMP/dmg.json"
  echo "  ✓ dmg 上传完成"
fi

# 增量合并：保留全部线上历史记录（绝不覆盖丢失旧版本）
python3 -I - "$TMP" "$VER" "$BUILDNO" "$MINOS" "$PUBLISH" <<'PY'
import datetime, json, sys
tmp, ver, build, minos, publish = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5] == "1"
cur = json.load(open(f"{tmp}/cur.json", encoding="utf-8")).get("releases", [])
z = json.load(open(f"{tmp}/zip.json", encoding="utf-8"))
d = json.load(open(f"{tmp}/dmg.json", encoding="utf-8"))
notes = json.load(open(f"{tmp}/notes.json", encoding="utf-8"))

rel = next((r for r in cur if r.get("version") == ver), None)
if rel is None:
    rel = {
        "version": ver,
        "build": build,
        "date": datetime.date.today().isoformat(),
        "url": "",
        "sha256": "",
        "size": 0,
        "min_os": minos,
        "notes": [],
        "mandatory": False,
        "published": False,
    }
    cur.insert(0, rel)
else:
    rel["build"] = build
    rel["min_os"] = minos
if z:
    rel.update(url=z["url"], sha256=z["sha256"], size=z["size"])
if d:
    rel.update(dmg_url=d["url"], dmg_sha256=d["sha256"], dmg_size=d["size"])
if notes:
    rel["notes"] = notes
if publish:
    rel["published"] = True
json.dump({"releases": cur}, open(f"{tmp}/put.json", "w", encoding="utf-8"), ensure_ascii=False)
PY

api -X PUT -H "Content-Type: application/json" --data-binary @"$TMP/put.json" \
  "$URL/admin/api/app-release?product=notes" > /dev/null
echo "  ✓ 版本记录已保存"

# 写后立即回读校验：条数不得减少、版本号与 SHA-256 必须完全匹配
api "$URL/admin/api/app-release?product=notes" > "$TMP/after.json"
python3 -I - "$TMP/after.json" "$VER" "$ZIP_SHA" "$PREV_COUNT" <<'PY'
import json, sys
after = json.load(open(sys.argv[1], encoding="utf-8")).get("releases", [])
ver, zsha, prev_count = sys.argv[2], sys.argv[3].lower(), int(sys.argv[4])
assert len(after) >= prev_count, f"条数异常减少：{prev_count} -> {len(after)}"
rel = next((r for r in after if r.get("version") == ver), None)
assert rel is not None, f"回读未找到版本 {ver}"
assert (rel.get("sha256") or "").lower() == zsha, f"SHA-256 不一致：{rel.get('sha256')} vs {zsha}"
print(f"回读校验通过：共 {len(after)} 条版本；v{ver} {'已发布' if rel.get('published') else '草稿'}；url={rel.get('url')}；sha256={zsha[:16]}…")
PY

if [ "$PUBLISH" = 1 ]; then
  echo "公开清单校验 (${PUBLIC_UPDATE_URL})："
  curl -sS -m 10 "$PUBLIC_UPDATE_URL"
  echo ""
fi
