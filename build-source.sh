#!/usr/bin/env bash
# =============================================================================
#  Kwrt / OpenWrt 25.12 全源码编译 —— ramips/mt7621  JDCloud RE-SP-01B
#  内置 luci-app-easytier + 全部依赖
#
#  这套步骤严格复刻 https://github.com/kiddin9/Kwrt 的
#  .github/workflows/Openwrt-AutoBuild.yml，只是把变量写死成一台设备，
#  并去掉所有需要 secrets 的步骤（推送镜像 / TG 通知 / 上传服务器）。
# =============================================================================
set -euo pipefail

TARGET="${TARGET:-ramips_mt7621}"
DEVICE="${DEVICE:-jdcloud_re-sp-01b}"
OPENWRT_BRANCH="${OPENWRT_BRANCH:-openwrt-25.12}"
KWRT_REPO="${KWRT_REPO:-https://github.com/kiddin9/Kwrt}"
OPENWRT_REPO="${OPENWRT_REPO:-https://github.com/openwrt/openwrt}"
# easytier 的 Makefile 默认版本是 2.7.0，但上游从未发布过 2.7.0 的 release，
# 不覆盖就会 404。实测存在的 mipsel 资产版本是 2.6.4。
EASYTIER_VERSION="${EASYTIER_VERSION:-2.6.4}"

WS="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$WS"
echo "WORKSPACE = $WS"

log() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }

# ---------------------------------------------------------------------------
# git_clone_path —— 原样抄自 Kwrt workflow，devices/common/diy.sh 里会调用
#   git_clone_path <branch> <repo> [mv] <path>...
# ---------------------------------------------------------------------------
function git_clone_path() {
  trap 'rm -rf "${tmpdir:-}"' EXIT
  local branch="$1" rurl="$2" mv="$3"
  [[ "$mv" != "mv" ]] && shift 2 || shift 3
  local back_dir="$PWD"
  tmpdir="$(mktemp -d)" || exit 1
  if [ ${#branch} -lt 10 ]; then
    git clone -b "$branch" --depth 1 --filter=blob:none --sparse "$rurl" "$tmpdir"
    cd "$tmpdir"
  else
    git clone --filter=blob:none --sparse "$rurl" "$tmpdir"
    cd "$tmpdir"
    git checkout "$branch"
  fi
  if [ "$?" != 0 ]; then
    echo "error on $rurl"
    exit 1
  fi
  git sparse-checkout init --cone
  git sparse-checkout set "$@"
  [[ "$mv" != "mv" ]] && cp -rn ./* "$back_dir"/ || mv -n "$@"/* "$back_dir"/"$@"/
  cd "$back_dir"
}
export -f git_clone_path
export REPO_TOKEN="${REPO_TOKEN:-}"

# ---------------------------------------------------------------------------
log "1/9 拉取 Kwrt devices 目录"
# ---------------------------------------------------------------------------
rm -rf kwrt-src
git clone --depth 1 --filter=blob:none --sparse "$KWRT_REPO" kwrt-src
git -C kwrt-src sparse-checkout set devices
echo "Kwrt commit: $(git -C kwrt-src rev-parse --short HEAD)"
test -f "kwrt-src/devices/common/diy.sh" || { echo "!! devices/common/diy.sh 不存在"; exit 1; }

# ---------------------------------------------------------------------------
log "2/9 克隆 OpenWrt ($OPENWRT_BRANCH)"
# ---------------------------------------------------------------------------
rm -rf openwrt
git clone --depth 1 -b "$OPENWRT_BRANCH" "$OPENWRT_REPO" openwrt
cd openwrt
echo "OpenWrt: $(git log -1 --format='%h %ad %s' --date=short)"

# ---------------------------------------------------------------------------
log "3/9 应用 devices 覆盖层"
# ---------------------------------------------------------------------------
cp -rf "$WS/kwrt-src/devices/common/."   ./
cp -rf "$WS/kwrt-src/devices/$TARGET/."  ./
cp -rf "$WS/kwrt-src/devices"            ./devices
cp -rf devices/common/diy/.  ./
cp -rf "devices/$TARGET/diy/." ./

# ---------------------------------------------------------------------------
log "4/9 运行 devices/common/diy.sh（feeds + 补丁，这一步最慢）"
# ---------------------------------------------------------------------------
#  会做：改 feeds.conf、装 kiddin9 的 op-packages 全量 feed、
#        打 immortalwrt / lede 的补丁、改 DEFAULT_PACKAGES、改 vermagic 等
chmod +x devices/common/diy.sh
export TARGET
/bin/bash devices/common/diy.sh

# ---------------------------------------------------------------------------
log "5/9 生成 .config（common → 设备 → easytier 片段）"
# ---------------------------------------------------------------------------
cp -f devices/common/.config .config
echo >> .config
cat "devices/$TARGET/.config" >> .config
echo >> .config
cat "$WS/config/easytier.config" >> .config

# 设备 DIY（mt7621.mk 里 HC5962/B70 改名、max-leb-cnt 等）
if [ -f "devices/$TARGET/diy.sh" ]; then
  chmod +x "devices/$TARGET/diy.sh"
  /bin/bash "devices/$TARGET/diy.sh"
fi

# ---------------------------------------------------------------------------
log "6/9 应用设备补丁"
# ---------------------------------------------------------------------------
mkdir -p "devices/$TARGET/patches"
cp -rn devices/common/patches/. "devices/$TARGET/patches/" 2>/dev/null || true
if compgen -G "devices/$TARGET/patches/*.bin.patch" >/dev/null; then
  git apply devices/"$TARGET"/patches/*.bin.patch || echo "WARN: bin.patch 应用失败，跳过"
fi
while IFS= read -r -d '' p; do
  patch -d ./ -R --no-backup-if-mismatch -p1 -F 1 -i "$p" || echo "WARN: revert 补丁失败 $p"
done < <(find "devices/$TARGET/patches" -maxdepth 1 -type f -name '*.revert.patch' -print0 | sort -z)
while IFS= read -r -d '' p; do
  patch -d ./ --no-backup-if-mismatch -p1 -F 1 -i "$p" || echo "WARN: 补丁失败 $p"
done < <(find "devices/$TARGET/patches" -maxdepth 1 -type f -name '*.patch' \
         ! -name '*.revert.patch' ! -name '*.bin.patch' -print0 | sort -z)

# ---------------------------------------------------------------------------
log "7/9 make defconfig"
# ---------------------------------------------------------------------------
# Kwrt 的 diy.sh 里有一句 `sed -i '/refresh_config();/d' scripts/feeds`，
# 把 feeds 安装后刷新 .config 的那步删掉了。结果是第一遍 defconfig 时
# tmp/.config-target.in 里还没有我们的设备符号，写进去的 =y 会被 kconfig
# 静默丢弃（不报错）。所以必须：先 defconfig 建好符号表，再追加一次，再 defconfig。
make prepare-tmpinfo || true
make defconfig

cat >> .config <<'CFGEOF'

CONFIG_TARGET_DEVICE_ramips_mt7621_DEVICE_jdcloud_re-sp-01b=y
CONFIG_PACKAGE_easytier=y
CONFIG_PACKAGE_luci-app-easytier=y
CONFIG_PACKAGE_kmod-tun=y
CONFIG_PACKAGE_luci-compat=y
CFGEOF
make defconfig

echo "----- 诊断：目标与设备 -----"
grep -nE 'DEVICE_jdcloud|^CONFIG_TARGET_(ramips|ramips_mt7621|MULTI_PROFILE|ALL_PROFILES)' .config || echo "  (无匹配)"
echo "----- 诊断：easytier -----"
grep -nE 'easytier' .config || echo "  (无匹配)"

echo "----- 关键配置确认 -----"
grep -qE '^CONFIG_TARGET_DEVICE_ramips_mt7621_DEVICE_jdcloud_re-sp-01b=y' .config || {
  echo "!! 设备符号没选中，中止"; exit 1; }
for s in CONFIG_PACKAGE_easytier CONFIG_PACKAGE_luci-app-easytier CONFIG_PACKAGE_kmod-tun; do
  grep -qE "^${s}=y" .config || { echo "!! $s 未启用，中止"; exit 1; }
  echo "OK  $s=y"
done
cp -f .config "$WS/out-config.config"

# ---------------------------------------------------------------------------
log "8/9 make download"
# ---------------------------------------------------------------------------
make -j"$(nproc)" download || echo "WARN: 部分源码下载失败，继续尝试编译"

# ---------------------------------------------------------------------------
log "9/9 make -j$(( $(nproc) + 1 )) —— 正式编译，约 2~3 小时"
# ---------------------------------------------------------------------------
export EASYTIER_VERSION
set +e
make -j"$(( $(nproc) + 1 ))" 2>&1 | tee "$WS/build.log"
rc="${PIPESTATUS[0]}"
set -e
if [ "$rc" -ne 0 ]; then
  echo "!! 编译失败（exit $rc），日志尾部："
  tail -120 "$WS/build.log"
  exit "$rc"
fi

# ---------------------------------------------------------------------------
log "收集产物"
# ---------------------------------------------------------------------------
mkdir -p "$WS/out"
find bin/targets -type f \( -name '*.bin' -o -name '*.manifest' -o -name '*.tar.gz' \) \
  -exec cp -v {} "$WS/out/" \;
ls -lh "$WS/out" || true
