#!/usr/bin/env bash
# =============================================================================
#  快速路：用 Kwrt 官方 ImageBuilder 出包（约 5~10 分钟）
#
#  这就是 openwrt.ai 网站在 VIP 定制时背后干的事：
#  下载 kwrt-imagebuilder-<target> → make image PROFILE=<设备> PACKAGES="..."
#  只是我们自己加上了 luci-app-easytier。
# =============================================================================
set -euo pipefail

TARGET="${TARGET:-ramips_mt7621}"
DEVICE="${DEVICE:-jdcloud_re-sp-01b}"
ARCH_DIR="${TARGET%_*}"     # ramips
SUB_DIR="${TARGET#*_}"      # mt7621
BASE="https://dl.openwrt.ai/releases/targets/${ARCH_DIR}/${SUB_DIR}"

PKGS="${PKGS:-luci-app-easytier easytier kmod-tun luci-compat unzip curl wget-ssl ca-bundle}"

WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$WS"
log() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }

log "1/5 在 $BASE 中查找 ImageBuilder"
IB=""
INDEX="$(curl -fsSL --retry 3 --max-time 120 "$BASE/" || true)"
if [ -n "$INDEX" ]; then
  IB="$(printf '%s' "$INDEX" | grep -oE 'kwrt-imagebuilder-[^"<>]+\.tar\.(zst|xz|gz)' | sort -u | head -n1 || true)"
fi
if [ -z "$IB" ]; then
  echo "目录索引里没找到，尝试常规命名…"
  for cand in \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.zst" \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.xz" \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.gz" ; do
    code="$(curl -o /dev/null -sS -w '%{http_code}' -I "$BASE/$cand" || true)"
    echo "  $cand -> $code"
    if [ "$code" = "200" ]; then IB="$cand"; break; fi
  done
fi
[ -n "$IB" ] || { echo "!! 找不到 ImageBuilder，请改用 source 模式"; exit 1; }
echo "ImageBuilder = $IB"

log "2/5 下载 ($BASE/$IB)"
rm -rf ib ib.*.zip ib.zst ib.xz ib.gz
IB_FILE="ib.${IB##*.tar.}"
curl -fL --retry 3 --max-time 900 -o "$IB_FILE" "$BASE/$IB"
ls -lh "$IB_FILE"

log "3/5 解包"
rm -rf ib && mkdir -p ib
if ! tar -xf "$IB_FILE" -C ib --strip-components=1 2>/dev/null || [ ! -f ib/Makefile ]; then
  echo "带 --strip-components=1 解包没拿到 Makefile，改按原样解包"
  rm -rf ib && mkdir -p ib
  tar -xf "$IB_FILE" -C ib
  top="$(find ib -maxdepth 1 -mindepth 1 -type d | head -n1)"
  [ -n "$top" ] && { shopt -s dotglob; mv "$top"/* ib/; shopt -u dotglob; rmdir "$top"; }
fi
cd ib
[ -f Makefile ] || { echo "!! 解包后没有 Makefile"; ls -la; exit 1; }

log "4/5 检查软件源"
if [ -f repositories.conf ]; then
  echo "--- 原始 repositories.conf ---"; cat repositories.conf
  if ! grep -q 'dl.openwrt.ai' repositories.conf; then
    echo "源不是 dl.openwrt.ai，替换为 Kwrt 源"
    sed -i 's|https://downloads\.openwrt\.org|https://dl.openwrt.ai|g' repositories.conf
  fi
  echo "--- 最终 repositories.conf ---"; cat repositories.conf
fi
echo "--- 可用 profile 中的 jdcloud ---"
make info 2>/dev/null | grep -iE 'jdcloud|re-sp-01b' || true

log "5/5 make image  PROFILE=$DEVICE"
set +e
make image PROFILE="$DEVICE" PACKAGES="$PKGS" -j"$(nproc)" 2>&1 | tee "$WS/ib-build.log"
rc="${PIPESTATUS[0]}"
set -e
if [ "$rc" -ne 0 ]; then
  echo "!! ImageBuilder 构建失败（exit $rc），日志尾部："
  tail -100 "$WS/ib-build.log"
  exit "$rc"
fi

mkdir -p "$WS/out"
find bin/targets -type f \( -name '*.bin' -o -name '*.manifest' -o -name '*.tar.gz' \) \
  -exec cp -v {} "$WS/out/" \;
log "完成"; ls -lh "$WS/out"
