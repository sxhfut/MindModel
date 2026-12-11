#!/bin/bash
# 回归测试总入口。不依赖 Xcode 工程，只要 swiftc。
#
# 为什么要自成一套：这里有两条风险最高的链路，错法都很隐蔽。
#   1. 遮罩链路：遮罩方向翻转、通道数、单点笔迹、坐标归一化——界面上表现为
#      「好像改了，但改的不是那儿」，靠人眼看缩略图很难发现。
#   2. 后端协议：URL 少一层 /v1 是 404（看得见），但把 Ollama 的 NDJSON 喂给
#      OpenAI 解析器是**静默返回空**或**拼出乱码**（看不见），表现为「模型不回话」。
# 任何一条改过就必须整套跑一遍，失败时以非零码退出。
set -e
cd "$(dirname "$0")"

OUT=build/tests
mkdir -p "$OUT"

echo "==> 遮罩与画布（Sources/MaskCanvas.swift）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/MaskCanvas.swift tools/MaskTests/main.swift \
  -o "$OUT/masktests"
"$OUT/masktests"

echo
echo "==> 推理后端抽象（Sources/Backends.swift）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Backends.swift tools/BackendTests/main.swift \
  -o "$OUT/backendtests"
"$OUT/backendtests"

echo
echo "==> 对话会话存储（Sources/ChatStore.swift）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/ChatStore.swift tools/ChatTests/main.swift \
  -o "$OUT/chattests"
"$OUT/chattests"

echo
echo "==> dsh 桥（Sources/DSHBridge.swift）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Backends.swift Sources/Agent.swift Sources/DSHBridge.swift Sources/ResearchSkills.swift Sources/OllamaCaps.swift tools/DSHTests/main.swift \
  -o "$OUT/dshtests"
"$OUT/dshtests"

echo
echo "==> 重建跨后端基准工具"
mkdir -p build/tools
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Backends.swift tools/BackendBench/main.swift \
  -o build/tools/backendbench 2>/dev/null
echo "    build/tools/backendbench"

echo
echo "==> 重建 dsh 跑批工具（验证 Swift 侧桥，不是验证协议）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Backends.swift Sources/Agent.swift Sources/DSHBridge.swift Sources/ResearchSkills.swift Sources/OllamaCaps.swift Sources/Animation.swift tools/DSHRun/main.swift \
  -o build/tools/dshrun 2>/dev/null
echo "    build/tools/dshrun"
echo
echo "==> 重建智能体生图执行器验证工具"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  -framework SwiftUI -framework AppKit \
  Sources/MaskCanvas.swift Sources/ImageGen.swift Sources/MSDownload.swift Sources/HFSearch.swift \
  Sources/Agent.swift Sources/Backends.swift tools/ImgToolRun/main.swift \
  -o build/tools/imagent 2>/dev/null
echo "    build/tools/imagent"

echo
echo "==> 生图注入文案（Sources/ImageGen.swift · cliHint）"
build/tools/imagent --selftest

echo
echo "==> 重建引用核验工具"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/CitationAudit.swift tools/CiteAudit/main.swift \
  -o build/tools/citeaudit 2>/dev/null
echo "    build/tools/citeaudit"

echo
echo "==> 引用核验（Sources/CitationAudit.swift）"
build/tools/citeaudit --selftest

echo
echo "==> 覆盖层机器校验（交给 dsh 自己的 YAML 解析器）"
build/tools/dshrun --validate-patch

echo
echo "==> 重建科研技能接入工具"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/ResearchSkills.swift tools/SkillLink/main.swift \
  -o build/tools/skilllink 2>/dev/null
echo "    build/tools/skilllink"

echo
echo "==> 科研技能接入（Sources/ResearchSkills.swift）"
build/tools/skilllink --selftest

echo
echo "==> 动画链路（Sources/Animation.swift）"
swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.0 \
  Sources/Animation.swift tools/AnimTests/main.swift \
  -o build/tools/animtests 2>/dev/null
build/tools/animtests --selftest
