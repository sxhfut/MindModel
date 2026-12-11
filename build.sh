#!/bin/bash
set -e
cd "$(dirname "$0")"

APP="build/MindModel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
# 转成二进制 plist：CFBundle 只认 XML/二进制两种格式，JSON 写的 Info.plist
# 会让系统读不到 CFBundleIdentifier / CFBundleIconFile（签名时 Identifier 退化成哈希、
# 图标退回通用占位图），而且在 plutil 里看着一切正常，极难排查。
plutil -convert binary1 "$APP/Contents/Info.plist"

echo "==> 图标"
# 图标由 Tools/IconGen.swift 生成：改设计后跑 ./make-icon.sh 重建 AppIcon.icns
if [ -f AppIcon.icns ]; then
  cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
else
  echo "（缺 AppIcon.icns，先运行 ./make-icon.sh）"
fi

echo "==> 编译"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Probe.swift Sources/Catalog.swift Sources/GGUF.swift Sources/Advisor.swift \
  Sources/ChatStore.swift Sources/Agent.swift Sources/HFSearch.swift Sources/MSDownload.swift Sources/App.swift Sources/Views.swift \
  Sources/ModelNameDecoder.swift Sources/ModelNameViews.swift Sources/OnlineFit.swift \
  Sources/LabInfo.swift Sources/Report.swift Sources/AboutView.swift \
  Sources/ImageGen.swift Sources/ImageGenView.swift Sources/MaskCanvas.swift \
  Sources/Backends.swift Sources/DSHBridge.swift Sources/CitationAudit.swift \
  Sources/ResearchSkills.swift Sources/OllamaCaps.swift \
  Sources/Animation.swift \
  -o "$APP/Contents/MacOS/MindModel"

echo "==> 动画命令行（mm-anim）"
# 智能体在 bash 里调的就是它，经 ~/.mindmodel/bin/mindmodel-anim 转手。
# 单独编一个可执行文件：这条命令要同步跑几十秒，不该把 SwiftUI 窗口拉起来。
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Animation.swift tools/AnimCLI/main.swift \
  -o "$APP/Contents/MacOS/mm-anim"
chmod +x "$APP/Contents/MacOS/mm-anim"
echo "    $(du -h "$APP/Contents/MacOS/mm-anim" | cut -f1)"

echo "==> 生图运行时"
# sd-cli 随包分发：用户拿到 .app 不需要装任何东西就能出图。
# 源码树（vendors/）只在本机，不入库；没有就先 ./make-sd-runtime.sh。
SD=vendors/stable-diffusion.cpp/build/bin/sd-cli
if [ -x "$SD" ]; then
  cp "$SD" "$APP/Contents/Resources/sd-cli"
  chmod +x "$APP/Contents/Resources/sd-cli"
  echo "    已内置 $(du -h "$APP/Contents/Resources/sd-cli" | cut -f1)"
else
  echo "    （缺 sd-cli，先运行 ./make-sd-runtime.sh；应用仍可使用，生图页会提示未就绪）"
fi

echo "==> 签名（ad-hoc）"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "（跳过签名）"

echo "==> 完成: $(pwd)/$APP"
