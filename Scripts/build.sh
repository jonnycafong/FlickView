#!/bin/zsh
# FlickView 构建脚本（CLT 路线，无 Xcode 依赖）
# 用法: Scripts/build.sh → 本地签名的沙箱构建
#       SKIP_QLE=1                  → 跳过 QuickLook 扩展（调试主 app 用）
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$ROOT/build/FlickView.app"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
ENT="$ROOT/FlickView.entitlements"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cd "$ROOT"
# -D FLICKVIEW_SELFTEST：本脚本产物服务于自测/验收脚本，编入 SelfTest harness（Xcode Release/Archive 不含）
find Core macOS -name '*.swift' -print0 | xargs -0 swiftc \
  -O -swift-version 5 -parse-as-library -D FLICKVIEW_SELFTEST \
  -sdk "$SDK" -target arm64-apple-macos14.0 \
  -o "$APP/Contents/MacOS/FlickView"

ditto Resources "$APP/Contents/Resources"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"

# QuickLook 预览扩展（appex）
if [[ "${SKIP_QLE:-0}" != "1" ]]; then
  QLE="$APP/Contents/PlugIns/FlickViewQuickLook.appex"
  mkdir -p "$QLE/Contents/MacOS" "$QLE/Contents/Resources"
  swiftc -O -swift-version 5 -parse-as-library \
    -sdk "$SDK" -target arm64-apple-macos14.0 \
    -Xlinker -e -Xlinker _NSExtensionMain \
    QuickLookExtension/PreviewViewController.swift \
    -o "$QLE/Contents/MacOS/FlickViewQuickLook"
  cp QuickLookExtension/Info.plist "$QLE/Contents/Info.plist"
  # 渲染资源随扩展自带（模板引用相对路径，且拍平布局与主 app 一致）
  ditto Resources "$QLE/Contents/Resources"
  codesign --force --sign - --entitlements "$ROOT/QuickLook.entitlements" "$QLE"
fi

codesign --force --sign - --entitlements "$ENT" "$APP"
echo "built: $APP (sandbox enabled)"
codesign --verify --deep --strict "$APP"
