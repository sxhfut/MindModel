#!/bin/bash
# 细节指数测量。用法：
#   ./make-detailindex.sh 图1.png 图2.png 图3.png
# 首行为基线，其余给出相对倍率。定义见 Tools/DetailIndex/main.swift 顶部。
set -e
cd "$(dirname "$0")"
OUT=build/tools
mkdir -p "$OUT"
if [ ! -x "$OUT/detailindex" ] || [ Sources/../Tools/DetailIndex/main.swift -nt "$OUT/detailindex" ]; then
  echo "==> 编译 detailindex" >&2
  swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
    Tools/DetailIndex/main.swift -o "$OUT/detailindex"
fi
exec "$OUT/detailindex" "$@"
