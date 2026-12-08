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

# ImageBuilder 不读 .config，DEFAULT_PACKAGES 里又没有 web server，
# 所以必须在这里显式给全 LuCI 前端 + HTTP 服务，否则出来的是"能路由但没界面"的固件：
#   ping 10.0.0.1 通、浏览器打不开。
PKGS="${PKGS:-luci-app-easytier easytier kmod-tun luci-compat unzip curl wget-ssl ca-bundle \
luci-mod-admin-full luci-theme-bootstrap uhttpd uhttpd-mod-ubus \
luci-i18n-base-zh-cn}"

WS="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$WS"
log() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
echo "WORKSPACE = $WS"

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
  # Kwrt 的 imagebuilder 把源写死成构建机本地路径：
  #   file://www/wwwroot/dl.openwrt.ai/releases/25.12/...
  # 在 GH runner 上不存在，必须改回公网 https，否则 luci-app-easytier 会
  # 变成 Unknown package 被静默跳过。
  sed -i -E 's#file://[^[:space:]]*dl\.openwrt\.ai#https://dl.openwrt.ai#g' repositories.conf
  echo "--- 改写后 repositories.conf ---"; cat repositories.conf
  if grep -q 'file://.*dl\.openwrt\.ai' repositories.conf; then
    echo "!! 仍有 file:// 源没改写成功"; exit 1
  fi
fi
echo "--- 可用 profile 中的 jdcloud ---"
make info 2>/dev/null | grep -iE 'jdcloud|re-sp-01b' || true

log "4.5/5 预检：仓库里到底有没有 easytier"
# 注意：不要写 `curl | gunzip | grep -q`。set -o pipefail 下 grep -q 提前退出
# 会给上游发 SIGPIPE，整条流水线返回 141，看起来像"没找到"。
FOUND=0
for u in \
  "https://dl.openwrt.ai/releases/25.12/packages/mipsel_24kc/kiddin9/Packages.gz" \
  "https://dl.openwrt.ai/releases/25.12/packages/mipsel_24kc/packages/Packages.gz" ; do
  code="$(curl -o /dev/null -sS -w '%{http_code}' "$u" || true)"
  echo "  $code  $u"
  [ "$code" = "200" ] || continue
  curl -fsSL "$u" -o /tmp/pkgs.gz || continue
  if ! gunzip -c /tmp/pkgs.gz > /tmp/pkgs.txt 2>/dev/null; then
    cp -f /tmp/pkgs.gz /tmp/pkgs.txt
  fi
  echo "    索引行数: $(wc -l < /tmp/pkgs.txt)"
  echo "    easytier 相关 Package 条目:"
  grep -aE '^Package: .*easytier' /tmp/pkgs.txt | sort -u | sed 's/^/      /' || echo "      (无)"
  if grep -aqE '^Package: (luci-app-)?easytier$' /tmp/pkgs.txt; then
    FOUND=$((FOUND+1))
  fi
done
[ "$FOUND" -gt 0 ] || { echo "!! 所有仓库索引里都没有 easytier 包，ImageBuilder 这条路走不通"; exit 1; }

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

log "校验：固件 manifest 里必须同时有 easytier 和可用的 Web 管理界面"
MAN="$(ls "$WS"/out/*.manifest 2>/dev/null | head -n1)"
if [ -z "$MAN" ]; then echo "!! 没找到 .manifest"; exit 1; fi
echo "manifest = $MAN"
MISSING=""
# EasyTier 本体
grep -qE '^luci-app-easytier[[:space:]]' "$MAN" || MISSING="$MISSING luci-app-easytier"
grep -qE '^easytier[[:space:]]'          "$MAN" || MISSING="$MISSING easytier"
grep -qE '^kmod-tun[[:space:]]'          "$MAN" || MISSING="$MISSING kmod-tun"
# Web 服务器（少这个就是 ping 通但浏览器打不开）
grep -qE '^(uhttpd|nginx|lighttpd)[[:space:]]' "$MAN" || MISSING="$MISSING web-server"
# LuCI 前端入口
grep -qE '^luci-mod-[^[:space:]]*-full[[:space:]]' "$MAN" || MISSING="$MISSING luci-mod-*-full"
if [ -n "$MISSING" ]; then
  echo "!! 固件里缺少：$MISSING"
  echo "----- 实际 manifest -----"; cat "$MAN"
  exit 1
fi
echo "OK  easytier / luci-app-easytier / kmod-tun / web-server / luci-mod-*-full 都在"

# 分区上限：jdcloud_re-sp-01b 的 firmware 分区 = 0x1ab0000 = 28377088 字节
PART=28377088
BIN="$(ls "$WS"/out/*sysupgrade.bin 2>/dev/null | head -n1)"
if [ -n "$BIN" ]; then
  SZ=$(stat -c%s "$BIN")
  echo "镜像大小: $SZ 字节 / 分区 $PART 字节 ($(awk "BEGIN{printf \"%.2f\", $SZ*100/$PART}")%)"
  [ "$SZ" -le "$PART" ] || { echo "!! 镜像超过 firmware 分区，刷不进去"; exit 1; }
fi

log "完成"; ls -lh "$WS/out"
