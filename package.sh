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
UDRW="$BUILD/DSH-Workbench-udrw.dmg"
MOUNT_OUT="$BUILD/dmg-mount.txt"
rm -rf "$STAGING"
rm -f "$UDRW" "$MOUNT_OUT"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
# 卷图标：把 app 图标复制为卷根目录的 .VolumeIcon.icns
ICON_READY=""
if [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then
  cp "$APP/Contents/Resources/AppIcon.icns" "$STAGING/.VolumeIcon.icns"
  ICON_READY="yes"
fi
# 1) 先创建可读写 UDRW，挂载后在卷上写入 kHasCustomIcon 标志（hdiutil 直接 srcfolder
#    会丢掉卷根的 FinderInfo，导致 Finder 不显示卷图标），2) 再压缩为最终 UDZO
hdiutil create -volname "DSH Workbench" -srcfolder "$STAGING" -ov -format UDRW "$UDRW" >/dev/null
hdiutil attach "$UDRW" -nobrowse > "$MOUNT_OUT"
VOL=$(sed -n 's|.*\(/Volumes/.*\)$|\1|p' "$MOUNT_OUT" | head -1)
if [ -n "$VOL" ]; then
  if [ -n "$ICON_READY" ] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$VOL" && echo "    (已设置 DMG 卷图标：.VolumeIcon.icns + kHasCustomIcon)"
  else
    echo "    (卷图标文件已就位；未设置 FinderInfo 标志)"
  fi
  hdiutil detach "$VOL" >/dev/null
else
  echo "    (警告：未能挂载临时卷，跳过卷图标设置)"
  hdiutil detach "$(sed -n 's|.*\(/dev/disk[0-9]*\).*|\1|p' "$MOUNT_OUT" | tail -1)" >/dev/null 2>&1 || true
fi
hdiutil convert "$UDRW" -format UDZO -o "$DMG" >/dev/null
rm -f "$UDRW" "$MOUNT_OUT"

echo ""
echo "✅ 打包完成："
echo "   $ZIP"
echo "   $DMG"
echo ""
echo "提示：本应用为 ad-hoc 签名，同事首次打开若被 Gatekeeper 拦截，"
echo "请参考 INSTALL.md 中的处理方法。"
