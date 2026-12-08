# =============================================================================
#  一键把本目录推上 GitHub 并触发云编译（Windows / PowerShell）
#
#  用法：
#    cd D:\default-workspace\kwrt-easytier
#    .\setup.ps1
#    .\setup.ps1 -RepoName my-kwrt-build -Private
#    .\setup.ps1 -Mode imagebuilder      # 只跑 10 分钟的快包
# =============================================================================
[CmdletBinding()]
param(
    [string]$RepoName = "kwrt-jdcloud-re-sp-01b-easytier",
    [switch]$Private,
    [ValidateSet("both", "imagebuilder", "source")]
    [string]$Mode = "both",
    [string]$EasytierVersion = "2.6.4",
    [switch]$NoWatch
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

function Need($cmd, $hint) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        Write-Host "缺少 $cmd。$hint" -ForegroundColor Red
        exit 1
    }
}

Write-Host "`n[1/6] 检查工具链" -ForegroundColor Cyan
Need git "请先安装 Git: https://git-scm.com/download/win"
Need gh  "请先安装 GitHub CLI: winget install GitHub.cli"

Write-Host "[2/6] 检查 GitHub 登录状态" -ForegroundColor Cyan
gh auth status 2>&1 | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "未登录，开始交互式登录（浏览器里点一下授权即可）..." -ForegroundColor Yellow
    gh auth login --hostname github.com --git-protocol https --web
    if ($LASTEXITCODE -ne 0) { Write-Host "登录失败" -ForegroundColor Red; exit 1 }
    # 云编译需要 workflow 权限；gh 登录默认已包含
}

Write-Host "[3/6] 初始化本地仓库" -ForegroundColor Cyan
if (-not (Test-Path ".git")) {
    git init -b main | Out-Null
}
git add -A
git -c user.name="build-bot" -c user.email="build-bot@users.noreply.github.com" `
    commit -m "Kwrt RE-SP-01B + EasyTier build pipeline" 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Host "（没有新改动，跳过提交）" -ForegroundColor DarkGray }

Write-Host "[4/6] 创建远程仓库并推送" -ForegroundColor Cyan
$exists = $false
try { gh repo view $RepoName 2>$null | Out-Null; $exists = ($LASTEXITCODE -eq 0) } catch { $exists = $false }

if ($exists) {
    Write-Host "仓库已存在，直接推送" -ForegroundColor Yellow
    git remote remove origin 2>$null | Out-Null
    gh repo set-default $RepoName 2>$null | Out-Null
    $owner = (gh api user --jq .login)
    git remote add origin "https://github.com/$owner/$RepoName.git"
    git push -u origin main
} else {
    $vis = if ($Private) { "--private" } else { "--public" }
    Write-Host "创建 $vis 仓库 $RepoName（public 仓库 Actions 分钟数无限）" -ForegroundColor Yellow
    gh repo create $RepoName $vis --source . --remote origin --push
}
if ($LASTEXITCODE -ne 0) { Write-Host "推送失败" -ForegroundColor Red; exit 1 }

$owner = (gh api user --jq .login)
$url   = "https://github.com/$owner/$RepoName"

Write-Host "[5/6] 触发构建 (mode=$Mode)" -ForegroundColor Cyan
# 注意：fine-grained PAT 一般没有 Workflows 权限，`gh workflow run` 会 403。
# 这里改用 push 触发（只需要 Contents: write），改 .trigger 文件即可重跑。
"mode=$Mode  easytier=$EasytierVersion  trigger=$(Get-Date -Format o)" |
    Out-File -Encoding utf8 .trigger
git add .trigger | Out-Null
git -c user.name="build-bot" -c user.email="build-bot@users.noreply.github.com" `
    commit -m "trigger: mode=$Mode" 2>$null | Out-Null
git push origin main 2>&1 | Out-Host
Start-Sleep -Seconds 12

Write-Host "[6/6] 当前运行状态" -ForegroundColor Cyan
gh run list --repo "$owner/$RepoName" --limit 3

Write-Host ""
Write-Host "=====================================================" -ForegroundColor Green
Write-Host " 仓库      : $url"
Write-Host " Actions   : $url/actions"
Write-Host " Releases  : $url/releases   <- 跑完在这里下 .bin"
Write-Host ""
Write-Host " 快包约 10 分钟（ImageBuilder），源码包约 2-3 小时。"
Write-Host "=====================================================" -ForegroundColor Green

if (-not $NoWatch) {
    Write-Host "`n实时跟踪日志（Ctrl+C 退出不影响云端构建）..." -ForegroundColor DarkGray
    gh run watch --repo "$owner/$RepoName" --exit-status
}
