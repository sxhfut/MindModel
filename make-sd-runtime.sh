#!/bin/bash
# 编译 stable-diffusion.cpp（生图运行时），产物交给 build.sh 塞进应用包。
#
# 为什么不用 ComfyUI：后者要 Python + torch（约 2.5 GB）外加节点包，启动几十秒，
# 且版本漂移会让「同样的提示词昨天能出图、今天不能」。sd.cpp 是单二进制，
# Apple Silicon 上直接走 Metal，支持 Qwen-Image / 2.1 / MOSS-Image。
set -e
cd "$(dirname "$0")"
V=vendors/stable-diffusion.cpp
BIN=$V/build/bin/sd-cli

if [ ! -d "$V/.git" ]; then
  echo "==> 克隆 stable-diffusion.cpp（含 ggml 子模块）"
  mkdir -p vendors
  git clone --depth 1 https://github.com/leejet/stable-diffusion.cpp "$V"
  git -C "$V" submodule update --init --recursive
fi

if [ ! -x "$BIN" ]; then
  echo "==> 配置（Metal / arm64 / Release）"
  cmake -B "$V/build" -S "$V" -DCMAKE_BUILD_TYPE=Release -DSD_METAL=ON \
        -DCMAKE_OSX_ARCHITECTURES=arm64 > /tmp/mm-sd-cmake.log 2>&1 \
    || { echo "cmake 配置失败，见 /tmp/mm-sd-cmake.log"; exit 1; }
  echo "==> 编译 sd-cli（约 5 分钟）"
  cmake --build "$V/build" --config Release -j "$(sysctl -n hw.ncpu)" > /tmp/mm-sd-build.log 2>&1 \
    || { echo "编译失败，见 /tmp/mm-sd-build.log"; exit 1; }
fi

strip -x "$BIN" 2>/dev/null || true
echo "==> 就绪: $BIN ($(du -h "$BIN" | cut -f1))"
"$BIN" --help 2>&1 | head -1
