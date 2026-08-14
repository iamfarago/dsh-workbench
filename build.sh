#!/bin/bash
# 构建 DSH Workbench.app
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DSH Workbench"
EXE="DSHWorkbench"
BUNDLE_ID="dev.dsh.workbench"
BUILD="build"
DIST="dist"
APP="$DIST/$APP_NAME.app"

rm -rf "$BUILD" "$DIST"
mkdir -p "$BUILD" "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 编译 Swift 源码（Universal: arm64 + x86_64）…"
# 把编译器临时文件（模块缓存等）放到工作区内，避免受系统临时目录限制
mkdir -p "$BUILD/tmp"
export TMPDIR="$PWD/$BUILD/tmp"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 \
  -module-cache-path "$PWD/$BUILD/tmp/module-cache-arm64" \
  -o "$BUILD/$EXE-arm64" src/main.swift src/EnvChecker.swift
xcrun swiftc -O -swift-version 5 -target x86_64-apple-macosx13.0 \
  -module-cache-path "$PWD/$BUILD/tmp/module-cache-x86_64" \
  -o "$BUILD/$EXE-x86_64" src/main.swift src/EnvChecker.swift
lipo -create "$BUILD/$EXE-arm64" "$BUILD/$EXE-x86_64" -output "$BUILD/$EXE"
echo "==> 二进制架构：$(lipo -archs "$BUILD/$EXE")"

echo "==> 生成应用图标…"
ICON_KEY=""
ICON_SRC=""
# 优先使用 assets/dsh-logo.png（1024x1024 源图）；没有时回退到脚本绘制
if [ -f "assets/dsh-logo.png" ]; then
  echo "   使用 assets/dsh-logo.png 作为图标源图…"
  cp assets/dsh-logo.png "$BUILD/icon.png"
  ICON_SRC="$BUILD/icon.png"
elif command -v swift >/dev/null 2>&1; then
  if swift -module-cache-path "$PWD/$BUILD/tmp/module-cache" scripts/make_icon.swift "$BUILD/icon.png"; then
    ICON_SRC="$BUILD/icon.png"
  else
    echo "    (图标生成失败，跳过)"
  fi
fi
if [ -n "$ICON_SRC" ]; then
  echo "==> 组装 .icns…"
  ICONSET="$BUILD/AppIcon.iconset"
  mkdir -p "$ICONSET"
  sips -z 16 16   "$ICON_SRC" --out "$ICONSET/icon_16x16.png"        >/dev/null
  sips -z 32 32   "$ICON_SRC" --out "$ICONSET/icon_16x16@2x.png"     >/dev/null
  sips -z 32 32   "$ICON_SRC" --out "$ICONSET/icon_32x32.png"        >/dev/null
  sips -z 64 64   "$ICON_SRC" --out "$ICONSET/icon_32x32@2x.png"     >/dev/null
  sips -z 128 128 "$ICON_SRC" --out "$ICONSET/icon_128x128.png"      >/dev/null
  sips -z 256 256 "$ICON_SRC" --out "$ICONSET/icon_128x128@2x.png"   >/dev/null
  sips -z 256 256 "$ICON_SRC" --out "$ICONSET/icon_256x256.png"      >/dev/null
  sips -z 512 512 "$ICON_SRC" --out "$ICONSET/icon_256x256@2x.png"   >/dev/null
  sips -z 512 512 "$ICON_SRC" --out "$ICONSET/icon_512x512.png"      >/dev/null
  sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
  if iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
    ICON_KEY='<key>CFBundleIconFile</key><string>AppIcon</string>'
  else
    echo "    (icns 生成失败，尝试重试一次…)"
    sleep 1
    if iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
      ICON_KEY='<key>CFBundleIconFile</key><string>AppIcon</string>'
    else
      echo "    (图标生成失败，跳过)"
    fi
  fi
fi

echo "==> 组装 .app 包…"
cp "$BUILD/$EXE" "$APP/Contents/MacOS/$EXE"
chmod +x "$APP/Contents/MacOS/$EXE"
cp resources/env-check.html "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
  </dict>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>(c) 2026 iamfarago@gmail.com</string>
  ${ICON_KEY:-}
</dict>
</plist>
PLIST

echo "==> 签名（ad-hoc）…"
codesign --force --deep -s - "$APP"

echo ""
echo "✅ 构建完成：$APP"
echo "   运行：open \"$APP\""
echo "   日志：~/Library/Logs/DSHWorkbench.log"
