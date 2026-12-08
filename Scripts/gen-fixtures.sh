#!/bin/zsh
# 生成测试 fixture：05-long.md（滚动用长文）与 media/big.png（8000×6000 大图）
set -euo pipefail
ROOT="${0:A:h:h}"
MD="$ROOT/Fixtures/markdown"
MEDIA="$ROOT/Fixtures/media"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

# 05-long.md：60 段落，确保可滚动
{
  echo "# 长文（滚动测试）"
  echo
  for i in $(seq 1 60); do
    echo "## 第 $i 段"
    echo
    echo "这是一段用于滚动位置保持测试的正文内容。FlickView 是一个只读查看器，Tab 键在渲染视图与原始文本之间切换，←/→ 在同目录同类文件之间翻阅。第 $i 段。"
    echo
  done
} > "$MD/05-long.md"
echo "fixture: $MD/05-long.md"

# big.png
mkdir -p "$MEDIA"
if [[ ! -f "$MEDIA/big.png" ]]; then
  swiftc -O -sdk "$SDK" -target arm64-apple-macos14.0 "$ROOT/Scripts/gen-big-image.swift" -o /tmp/gen-big-image
  /tmp/gen-big-image "$MEDIA/big.png"
fi
echo "fixture: $MEDIA/big.png ($(du -h "$MEDIA/big.png" | cut -f1))"
