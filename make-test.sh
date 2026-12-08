#!/bin/bash
# 遮罩链路与画布交互的回归测试。不依赖 Xcode 工程，只要 swiftc。
#
# 为什么要单独一个脚本：改图的核心风险（遮罩方向翻转、通道数、单点笔迹、坐标归一化）
# 在界面上表现为「好像改了，但改的不是那儿」，靠人眼看缩略图很难发现。
# 这些项必须每次改 MaskCanvas.swift 后自动跑一遍，失败时以非零码退出。
set -e
cd "$(dirname "$0")"

OUT=build/tests
mkdir -p "$OUT"

echo "==> 编译测试（Sources/MaskCanvas.swift + Tools/MaskTests）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/MaskCanvas.swift Tools/MaskTests/main.swift \
  -o "$OUT/masktests"

echo "==> 运行"
"$OUT/masktests"
