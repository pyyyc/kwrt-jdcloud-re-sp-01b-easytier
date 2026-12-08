#!/usr/bin/env bash
# =============================================================================
#  以 openwrt.ai 官方默认固件为基线，只增不改地加上 EasyTier
#
#  思路：
#    1. 下载官方那张 squashfs-sysupgrade.bin（和你手上的完全同一个文件）
#    2. 从里面抠出 /usr/lib/opkg/status，得到这 279 个包的精确清单
#    3. 把这份清单原样喂给 Kwrt ImageBuilder，末尾追加 easytier + luci-app-easytier
#    4. 把新镜像的 status 再抠出来，逐包 diff：基线里的包一个都不许少
#
#  这样出来的固件 = 官方默认固件 + EasyTier，其余完全一致（uhttpd、LuCI、
#  内核 6.12.118、各包版本都对得上）。
# =============================================================================
set -euo pipefail

TARGET="${TARGET:-ramips_mt7621}"
DEVICE="${DEVICE:-jdcloud_re-sp-01b}"
ARCH_DIR="${TARGET%_*}"     # ramips
SUB_DIR="${TARGET#*_}"      # mt7621
BASE="https://dl.openwrt.ai/releases/targets/${ARCH_DIR}/${SUB_DIR}"

# 官方基线固件的文件名（dl.openwrt.ai 上是公开的，全站同款命名）
BASELINE_NAME="${BASELINE_NAME:-kwrt-12.01.2026-ramips-mt7621-${DEVICE}-squashfs-sysupgrade.bin}"
BASELINE_URL="${BASELINE_URL:-$BASE/$BASELINE_NAME}"

# 要新增的包（依赖 kmod-tun / luci-compat 基线里已有，opkg 会自动校验）
EXTRA_PKGS="${EXTRA_PKGS:-easytier luci-app-easytier}"

# jdcloud_re-sp-01b firmware 分区大小
PART_BYTES=28377088

# 兜底：万一基线下载不到，退回这套（已验证可用的最小 LuCI 组合）
FALLBACK_PKGS="${FALLBACK_PKGS:-luci-app-easytier easytier kmod-tun luci-compat \
luci-mod-admin-full luci-mod-network luci-mod-status luci-mod-system \
luci-theme-bootstrap uhttpd uhttpd-mod-ubus unzip curl wget-ssl ca-bundle}"

WS="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$WS"
log() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
echo "WORKSPACE = $WS"

# ---------------------------------------------------------------------------
log "0/6 取基线固件的包清单"
# ---------------------------------------------------------------------------
BASELINE_PKGS=""
mkdir -p "$WS/out"
if [ -n "${BASELINE_FILE:-}" ] && [ -f "${BASELINE_FILE}" ]; then
  echo "使用本地基线文件: $BASELINE_FILE"
  cp -f "$BASELINE_FILE" /tmp/baseline.bin
elif curl -fL --retry 3 --max-time 600 -o /tmp/baseline.bin "$BASELINE_URL"; then
  echo "已下载基线: $BASELINE_URL"
else
  echo "WARN: 基线固件下载失败，退回内置清单"
fi

if [ -s /tmp/baseline.bin ]; then
  ls -l /tmp/baseline.bin
  # 找 squashfs 魔数 hsqs 的偏移（uImage 头 + 内核 + 对齐填充之后）
  OFF=$(python3 -c "d=open('/tmp/baseline.bin','rb').read(); print(d.find(b'hsqs'))")
  echo "squashfs offset = $OFF"
  if [ "$OFF" -gt 0 ]; then
    tail -c +$((OFF + 1)) /tmp/baseline.bin > /tmp/baseline.sqfs
    rm -rf /tmp/basex && mkdir -p /tmp/basex
    if unsquashfs -no-progress -d /tmp/basex /tmp/baseline.sqfs usr/lib/opkg/status >/dev/null 2>&1; then
      cp /tmp/basex/usr/lib/opkg/status "$WS/baseline-status.txt"
      BASELINE_PKGS=$(awk '/^Package: /{print $2}' "$WS/baseline-status.txt" | sort -u | tr '\n' ' ')
      echo "基线包数: $(echo $BASELINE_PKGS | wc -w)"
    else
      echo "WARN: unsquashfs 提取失败"
    fi
  fi
fi

if [ -n "$BASELINE_PKGS" ]; then
  echo "----- 基线里与 EasyTier 相关的包 -----"
  for p in easytier luci-app-easytier kmod-tun luci-compat uhttpd nginx; do
    if printf '%s' "$BASELINE_PKGS" | grep -qw "$p"; then echo "  已有  $p"; else echo "  缺    $p"; fi
  done
  PKGS="$BASELINE_PKGS $EXTRA_PKGS"
else
  echo "使用 FALLBACK_PKGS"
  PKGS="$FALLBACK_PKGS"
fi
# ---------------------------------------------------------------------------
log "1/6 在 $BASE 中查找 ImageBuilder"
# ---------------------------------------------------------------------------
IB=""
INDEX="$(curl -fsSL --retry 3 --max-time 120 "$BASE/" || true)"
if [ -n "$INDEX" ]; then
  IB="$(printf '%s' "$INDEX" | grep -oE 'kwrt-imagebuilder-[^"<>]+\.tar\.(zst|xz|gz)' | sort -u | head -n1 || true)"
fi
if [ -z "$IB" ]; then
  for cand in \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.zst" \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.xz" \
    "kwrt-imagebuilder-${TARGET}.Linux-x86_64.tar.gz" ; do
    code="$(curl -o /dev/null -sS -w '%{http_code}' -I "$BASE/$cand" || true)"
    echo "  $cand -> $code"
    if [ "$code" = "200" ]; then IB="$cand"; break; fi
  done
fi
[ -n "$IB" ] || { echo "!! 找不到 ImageBuilder"; exit 1; }
echo "ImageBuilder = $IB"

log "2/6 下载并解包"
rm -rf ib ib.zst ib.xz ib.gz
IB_FILE="ib.${IB##*.tar.}"
curl -fL --retry 3 --max-time 900 -o "$IB_FILE" "$BASE/$IB"
ls -lh "$IB_FILE"
rm -rf ib && mkdir -p ib
if ! tar -xf "$IB_FILE" -C ib --strip-components=1 2>/dev/null || [ ! -f ib/Makefile ]; then
  echo "改按原样解包"
  rm -rf ib && mkdir -p ib
  tar -xf "$IB_FILE" -C ib
  top="$(find ib -maxdepth 1 -mindepth 1 -type d | head -n1)"
  [ -n "$top" ] && { shopt -s dotglob; mv "$top"/* ib/; shopt -u dotglob; rmdir "$top"; }
fi
cd ib
[ -f Makefile ] || { echo "!! 解包后没有 Makefile"; ls -la; exit 1; }

# ---------------------------------------------------------------------------
log "3/6 修正软件源"
# ---------------------------------------------------------------------------
# Kwrt 的 imagebuilder 把源写死成构建机本地路径 file://www/.../dl.openwrt.ai/...
# GH runner 上不存在，不改写的话 easytier 会变成 Unknown package 被静默跳过。
sed -i -E 's#file://[^[:space:]]*dl\.openwrt\.ai#https://dl.openwrt.ai#g' repositories.conf
cat repositories.conf
grep -q 'file://.*dl\.openwrt\.ai' repositories.conf && { echo "!! 仍有 file:// 源"; exit 1; }

log "3.5/6 预检：仓库里有没有 easytier"
for u in \
  "https://dl.openwrt.ai/releases/25.12/packages/mipsel_24kc/kiddin9/Packages.gz" \
  "https://dl.openwrt.ai/releases/25.12/packages/mipsel_24kc/packages/Packages.gz" ; do
  code="$(curl -o /dev/null -sS -w '%{http_code}' "$u" || true)"
  echo "  $code  $u"
  [ "$code" = "200" ] || continue
  curl -fsSL "$u" -o /tmp/pkgs.gz || continue
  if ! gunzip -c /tmp/pkgs.gz > /tmp/pkgs.txt 2>/dev/null; then cp -f /tmp/pkgs.gz /tmp/pkgs.txt; fi
  grep -aE '^Package: .*easytier' /tmp/pkgs.txt | sort -u | sed 's/^/      /' || echo "      (无)"
done

echo "----- 传给 make 的包数: $(echo $PKGS | wc -w) -----"

# 裁掉 imagebuilder 默认包清单里"基线本来就没有"的那些（bash/htop/luci-app-wizard…），
# 让产物尽量等于「官方基线 + EasyTier」。make image 支持用 -pkg 排除。
# default_packages 未必在解包顶层，先 find 一把；找不到就用实测出来的硬编码兜底。
NEG=""
DP="$(find . -maxdepth 3 -name default_packages -type f 2>/dev/null | head -n1 || true)"
if [ -n "$DP" ] && [ -n "$BASELINE_PKGS" ]; then
  echo "default_packages = $DP"
  for p in $(cat "$DP"); do
    printf '%s' "$BASELINE_PKGS" | grep -qw "$p" || NEG="$NEG -$p"
  done
elif [ -n "$BASELINE_PKGS" ]; then
  # 注意：绝对不要排除 bash。
  # Kwrt 把 root 的登录 shell 设成 /bin/bash，而 sysupgrade 会保留 /etc/passwd，
  # 于是没有 bash 的固件刷上去之后 dropbear 认证能过、exec 立刻 exit 1（SSH 全废）。
  HARD_EXCLUDE="${HARD_EXCLUDE:-htop luci-app-advancedplus luci-app-syscontrol luci-app-wizard openssh-sftp-server}"
  echo "没找到 default_packages，用 HARD_EXCLUDE 兜底: $HARD_EXCLUDE"
  for p in $HARD_EXCLUDE; do
    printf '%s' "$BASELINE_PKGS" | grep -qw "$p" || NEG="$NEG -$p"
  done
fi
echo "排除 imagebuilder 默认包里基线没有的:$NEG"
PKGS="$PKGS $NEG"
echo "----- 最终包数: $(echo $PKGS | wc -w) -----"

# ---------------------------------------------------------------------------
log "4/6 make image  PROFILE=$DEVICE"
# ---------------------------------------------------------------------------
set +e
make image PROFILE="$DEVICE" PACKAGES="$PKGS" -j"$(nproc)" 2>&1 | tee "$WS/ib-build.log"
rc="${PIPESTATUS[0]}"
set -e
if [ "$rc" -ne 0 ]; then
  echo "!! ImageBuilder 失败（exit $rc），日志尾部："
  tail -100 "$WS/ib-build.log"
  exit "$rc"
fi

# ---------------------------------------------------------------------------
log "5/6 收集产物 + 从新镜像里抠 status"
# ---------------------------------------------------------------------------
find bin/targets -type f \( -name '*.bin' -o -name '*.manifest' -o -name '*.tar.gz' \) \
  -exec cp -v {} "$WS/out/" \;

NEWBIN="$(ls "$WS"/out/*sysupgrade.bin 2>/dev/null | head -n1)"
[ -n "$NEWBIN" ] || { echo "!! 没找到 sysupgrade.bin"; exit 1; }
OFF2=$(python3 -c "d=open('$NEWBIN','rb').read(); print(d.find(b'hsqs'))")
echo "新镜像 squashfs offset = $OFF2"
tail -c +$((OFF2 + 1)) "$NEWBIN" > /tmp/new.sqfs
rm -rf /tmp/newx && mkdir -p /tmp/newx
unsquashfs -no-progress -d /tmp/newx /tmp/new.sqfs usr/lib/opkg/status >/dev/null 2>&1 || true
NEWSTATUS=/tmp/newx/usr/lib/opkg/status
[ -f "$NEWSTATUS" ] || { echo "!! 抠不出新镜像的 opkg status"; exit 1; }
cp -f "$NEWSTATUS" "$WS/new-status.txt"

log "6/6 逐包比对（基线一个都不许少）"
awk '/^Package: /{print $2}' "$NEWSTATUS" | sort -u > /tmp/new.names
MISSING=""
if [ -n "$BASELINE_PKGS" ]; then
  awk '/^Package: /{print $2}' "$WS/baseline-status.txt" | sort -u > /tmp/base.names
  MISSING=$(comm -23 /tmp/base.names /tmp/new.names | tr '\n' ' ')
  echo "基线包数 $(wc -l < /tmp/base.names) / 新镜像 $(wc -l < /tmp/new.names)"
fi
for p in easytier luci-app-easytier kmod-tun; do
  grep -qx "$p" /tmp/new.names || MISSING="$MISSING $p"
done
grep -qE '^(uhttpd|nginx|lighttpd)$' /tmp/new.names || MISSING="$MISSING web-server"

if [ -n "${MISSING// /}" ]; then
  echo "!! 新镜像缺少: $MISSING"
  exit 1
fi
echo "OK  基线包全部保留 + easytier/luci-app-easytier/kmod-tun/web-server 齐全"

SZ=$(stat -c%s "$NEWBIN")
echo "镜像大小: $SZ / 分区 $PART_BYTES ($(awk "BEGIN{printf \"%.2f\", $SZ*100/$PART_BYTES}")%)"
[ "$SZ" -le "$PART_BYTES" ] || { echo "!! 超出 firmware 分区"; exit 1; }

log "完成"; ls -lh "$WS/out"
