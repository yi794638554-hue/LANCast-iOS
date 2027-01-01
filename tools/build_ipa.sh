#!/usr/bin/env bash
# 在 macOS 上一键打包 IPA。
#
#   ./tools/build_ipa.sh                # 自动签名导出（development，装到自己的 iPhone）
#   ./tools/build_ipa.sh --unsigned     # 未签名 ipa，交给 Sideloadly / AltStore / 爱思助手重签
#
# 前提：
#   1. 已安装 Xcode（App Store 里装，首次要跑一次 `sudo xcodebuild -license accept`）
#   2. Xcode 里已登录 Apple ID：Settings → Accounts
#   3. 可选：export TEAM_ID=XXXXXXXXXX 指定开发者团队（不填会自动取第一张签名证书）
set -euo pipefail
cd "$(dirname "$0")/.."

SCHEME="LANCast"
PROJECT="LANCast.xcodeproj"
ROOT="$PWD"
ARCHIVE="$ROOT/build/LANCast.xcarchive"
OUT_DIR="$ROOT/build/ipa"
MODE="signed"
[[ "${1:-}" == "--unsigned" ]] && MODE="unsigned"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "找不到 xcodebuild，请先安装 Xcode。" >&2
  exit 1
fi

rm -rf "$ROOT/build"
mkdir -p "$OUT_DIR"

if [[ "$MODE" == "unsigned" ]]; then
  echo "==> 编译（不签名）"
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    CONFIGURATION_BUILD_DIR="$ROOT/build/unsigned" \
    build

  APP="$ROOT/build/unsigned/LANCast.app"
  rm -rf "$ROOT/build/unsigned/Payload"
  mkdir -p "$ROOT/build/unsigned/Payload"
  cp -R "$APP" "$ROOT/build/unsigned/Payload/"
  ( cd build/unsigned && zip -qry "$OUT_DIR/LANCast-unsigned.ipa" Payload )
  echo "==> 完成: $OUT_DIR/LANCast-unsigned.ipa"
  echo "    这个包不能直接装，需要 Sideloadly / AltStore / 爱思助手用 Apple ID 重签后再装。"
  exit 0
fi

TEAM="${TEAM_ID:-}"
if [[ -z "$TEAM" ]]; then
  TEAM=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*) \([0-9A-Z]\{10\}\) ".*/\1/p' | head -1 || true)
fi
if [[ -z "$TEAM" ]]; then
  echo "没找到签名证书。先打开 Xcode → Settings → Accounts 登录 Apple ID，" >&2
  echo "把工程打开一次让 Xcode 自动生成证书，再回来跑这个脚本；" >&2
  echo "或者用 ./tools/build_ipa.sh --unsigned 出未签名包。" >&2
  exit 1
fi
echo "==> 使用开发团队 $TEAM"

echo "==> 归档"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  DEVELOPMENT_TEAM="$TEAM" -allowProvisioningUpdates \
  archive

cat > "$ROOT/build/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>development</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM</string>
  <key>compileBitcode</key><false/>
  <key>stripSwiftSymbols</key><true/>
  <key>destination</key><string>export</string>
</dict>
</plist>
PLIST

echo "==> 导出 ipa"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT_DIR" \
  -exportOptionsPlist "$ROOT/build/ExportOptions.plist" -allowProvisioningUpdates

echo "==> 完成:"
ls -lh "$OUT_DIR"/*.ipa
