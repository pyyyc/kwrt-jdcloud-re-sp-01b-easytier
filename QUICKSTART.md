# 开跑指南（3 条命令）

> 当前环境的 GitHub Token 是**只读**的（`POST /user/repos` → 403），
> 我无法替你在你的账号下建仓推送。所以最后一步交给你，一条命令搞定。

## 前提

```powershell
winget install --id GitHub.cli -e
winget install --id Git.Git -e
```

## 一键开跑

```powershell
cd D:\default-workspace\kwrt-easytier
.\setup.ps1
```

脚本会：检查 gh/git → `gh auth login` 网页授权 → `git init` + commit →
`gh repo create --public --push`（public 仓库 Actions 分钟数**无限**）→
`gh workflow run` 触发 → `gh run watch` 实时看日志。

想只跑 10 分钟的快包：

```powershell
.\setup.ps1 -Mode imagebuilder
```

## 不想用脚本？手动 4 步

```powershell
cd D:\default-workspace\kwrt-easytier
git init -b main
git add -A
git -c user.name=bot -c user.email=bot@example.com commit -m "kwrt easytier"
gh auth login
gh repo create kwrt-jdcloud-re-sp-01b-easytier --public --source . --push
gh workflow run build.yml -f mode=both
gh run watch
```

## 跑完在哪拿固件

仓库页面 → **Releases** → `kwrt-jdcloud_re-sp-01b-easytier-*-squashfs-sysupgrade.bin`

或 **Actions** → 对应 run → Artifacts 里也有（需登录）。

刷写：LuCI → 系统 → 备份/升级 → 刷入该 `.bin`。

---

## 两条流水线

| Job | 耗时 | 说明 |
|---|---|---|
| `imagebuilder` | ~10 分钟 | 下载 Kwrt 官方 ImageBuilder，`make image PROFILE=jdcloud_re-sp-01b PACKAGES="luci-app-easytier easytier kmod-tun luci-compat ..."`。**和 openwrt.ai 网站 VIP 定制同一套机制** |
| `source` | ~2–3 小时 | 复刻 `kiddin9/Kwrt` 的 `Openwrt-AutoBuild.yml`：稀疏克隆 Kwrt devices → 跑 `common/diy.sh`（装 `kiddin9/op-packages` feed、打 immortalwrt/lede 补丁）→ 单设备 `make` |

两条都会发 Release，任取其一即可。

---

## 三个已经帮你踩掉的坑

### 1. `easytier` 默认版本 2.7.0 根本不存在

`easytier/Makefile` 第一行：

```make
PKG_VERSION:=$(or $(EASYTIER_VERSION),2.7.0)
```

而 EasyTier 上游 **最新 release 是 v2.6.4**（2026-05-12），没有 2.7.0。
不覆盖就会去下 `easytier-linux-mipsel-v2.7.0.zip` → 404 → 编译失败。
本仓库通过 `EASYTIER_VERSION=2.6.4` 覆盖，并已验证该资产存在：

```
https://github.com/EasyTier/EasyTier/releases/download/v2.6.4/easytier-linux-mipsel-v2.6.4.zip
```

### 2. ramips/mt7621 默认会编 60 台设备

`devices/common/.config` 里是

```
CONFIG_TARGET_MULTI_PROFILE=y
CONFIG_TARGET_ALL_PROFILES=y
CONFIG_ALL_NONSHARED=y
```

那是官方出全量固件/包仓用的，单机构建会跑到十几小时直接超时。
`config/easytier.config` 里改成单设备：

```
CONFIG_TARGET_DEVICE_ramips_mt7621_DEVICE_jdcloud_re-sp-01b=y
CONFIG_TARGET_ALL_PROFILES=n
CONFIG_ALL=n
CONFIG_ALL_NONSHARED=n
```

### 3. `devices/common/diy.sh` 需要两个外部函数/变量

它内部调用了 `git_clone_path`（定义在 workflow 里，用 sparse-checkout 从
immortalwrt / lede 捞 openssl、ppp、`hack-6.12`），并引用 `$REPO_TOKEN`。
`build-source.sh` 里原样复刻了这个函数，并 `export REPO_TOKEN=""`
（空 token 时那段等 op-packages 构建状态的 `while` 循环会直接跳过）。

---

## 想改设备 / 加包

- 换设备：改 `.github/workflows/build.yml` 的 `env.DEVICE` / `env.TARGET`，
  同步改 `config/easytier.config` 里 `CONFIG_TARGET_DEVICE_*` 那行。
- 加包：`config/easytier.config` 追加 `CONFIG_PACKAGE_xxx=y`；
  ImageBuilder 那条路改 `build-imagebuilder.sh` 顶部的 `PKGS`。
- 想要 ucode 新版界面：加 `luci-app-easytier-next` + `easytier-next`
  （与 `easytier` 有 `CONFLICTS`，二选一）。

## 设备信息核对

```
compatible = "jdcloud,re-sp-01b", "mediatek,mt7621-soc";
model      = "JDCloud RE-SP-01B";
firmware 分区 0x50000 + 0x1ab0000 (27MB, SPI-NOR 32MB)
WiFi      kmod-mt7603 + kmod-mt7615-firmware
```
