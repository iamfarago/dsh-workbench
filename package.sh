#!/bin/bash
# 打包 DSH Workbench.app 为 zip 和 dmg
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/DSH Workbench.app"
ZIP="dist/DSH Workbench.zip"
DMG="dist/DSH Workbench.dmg"
BUILD="build"

if [ ! -d "$APP" ]; then
  echo "未找到 $APP，请先运行 bash build.sh"
  exit 1
fi

echo "==> 打包 zip…"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> 打包 dmg…"
rm -f "$DMG"
STAGING="$BUILD/dmg-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "DSH Workbench" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null

echo ""
echo "✅ 打包完成："
echo "   $ZIP"
echo "   $DMG"
echo ""
echo "提示：本应用为 ad-hoc 签名，同事首次打开若被 Gatekeeper 拦截，"
echo "请参考 INSTALL.md 中的处理方法。"
