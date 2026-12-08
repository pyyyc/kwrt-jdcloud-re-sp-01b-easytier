# Kwrt for JDCloud RE-SP-01B + EasyTier

给 **京东云 RE-SP-01B**（ramips / mt7621）在 GitHub Actions 上云编译 Kwrt 固件，
并**内置 `luci-app-easytier` 及其全部依赖** —— 不用买 openwrt.ai 的 VIP。

- 目标：`ramips/mt7621`，设备 `jdcloud_re-sp-01b`
- 基础：`kiddin9/Kwrt` 的 `devices/` 覆盖层 + `openwrt/openwrt` `openwrt-25.12`
- 新增包：`luci-app-easytier`、`easytier`、`easytier-cli`、`kmod-tun`、`luci-compat`

---

## 怎么用

1. GitHub 上 **Fork / 新建** 本仓库（必须是你自己的仓库，才能写 Release）。
2. 进 **Actions** → 左侧 `Build Kwrt RE-SP-01B + EasyTier` → **Run workflow**。
   - `mode` 默认 `both`：两条流水线都跑。
   - 只想快出包：选 `imagebuilder`（约 10 分钟）。
   - 只想要源码包：选 `source`（约 2~3 小时）。
3. 跑完后到 **Releases** 下载 `*-squashfs-sysupgrade.bin`。
4. 刷入：LuCI → 系统 → 备份/升级 → 刷写固件。

> 首次从原厂固件刷入需要 breed / U-Boot 或 `sysupgrade -F`。

---

## 两条流水线在干什么

### ① `build-imagebuilder.sh` — 快路

openwrt.ai 网站的「在线定制」背后就是这套东西：下载 Kwrt 官方
`kwrt-imagebuilder-ramips-mt7621.Linux-x86_64.tar.zst`，然后

```bash
make image PROFILE=jdcloud_re-sp-01b \
     PACKAGES="luci-app-easytier easytier kmod-tun luci-compat unzip curl wget-ssl ca-bundle"
```

产物和网站 VIP 定制出来的完全一致，只是加了 EasyTier。

### ② `build-source.sh` — 保底路

严格复刻 `kiddin9/Kwrt` 的 `.github/workflows/Openwrt-AutoBuild.yml`：

| 步骤 | 内容 |
|---|---|
| 1 | 稀疏克隆 `kiddin9/Kwrt`，只取 `devices/` |
| 2 | 克隆 `openwrt/openwrt` @ `openwrt-25.12` |
| 3 | 铺 `devices/common` + `devices/ramips_mt7621` 覆盖层 |
| 4 | 跑 `devices/common/diy.sh`：加 `kiddin9/op-packages` feed、打 immortalwrt/lede 补丁、改 `DEFAULT_PACKAGES`、改 vermagic |
| 5 | `.config` = `common/.config` + `ramips_mt7621/.config` + `config/easytier.config` |
| 6 | 打 `devices/ramips_mt7621/patches/*` |
| 7 | `make defconfig`（并断言设备符号与 EasyTier 包已选中） |
| 8 | `make download` |
| 9 | `make -j$(nproc+1)` |

---

## 真跑出来的坑（详见 QUICKSTART.md）

1. **ImageBuilder 的 `repositories.conf` 写死了构建机本地路径**
   `src kwrt_kiddin9 file://www/wwwroot/dl.openwrt.ai/...` 在 GH runner 上不存在。
   后果不是报错，而是静默跳过：`Unknown package 'luci-app-easytier'.` → 产出一个
   **没有 EasyTier 的固件**且 exit 0。必须改写为 `https://dl.openwrt.ai` 并断言 manifest。
2. **`WS` 少算一层目录** → `out/` 落在 workspace 外，artifact 上传报
   `No files were found with the provided path: out/*`。
3. **`set -o pipefail` + `grep -q`** 会因 SIGPIPE 返回 141，看起来像"包里没有"。
4. **ramips/mt7621 默认编 60 台设备**（`CONFIG_TARGET_ALL_PROFILES=y`），
   单机构建会跑到十几小时；本仓库改成只编 `jdcloud_re-sp-01b`。
5. **`devices/common/diy.sh` 依赖 `git_clone_path` 和 `$REPO_TOKEN`**，
   这两个定义在 workflow 里而不在脚本里，源码路必须自己复刻。

---

## 文件结构

```
.
├── .github/workflows/build.yml   # 两个 job：imagebuilder / source
├── build-imagebuilder.sh         # 快路：官方 ImageBuilder 出包
├── build-source.sh               # 保底路：全源码编译（复刻 Kwrt 流水线）
└── config/easytier.config        # 追加到 .config 的设备 + EasyTier 片段
```

## 自定义

- 想换设备：改 `build.yml` 里的 `env.DEVICE` / `env.TARGET`，并同步改
  `config/easytier.config` 里的 `CONFIG_TARGET_DEVICE_*`。
- 想加别的包：往 `build.yml` 的 `PKGS`（ImageBuilder 路）
  或 `config/easytier.config`（源码路）里加 `CONFIG_PACKAGE_xxx=y`。
- 想同时要 ucode 新版界面：再加 `luci-app-easytier-next` 和 `easytier-next`
  （注意它和 `easytier` 有 `CONFLICTS`，二选一）。
