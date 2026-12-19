<#
.SYNOPSIS
    打包 kr 三人联机版 Windows 发布包（fused LÖVE exe + 同级 _assets 资源目录）。
.DESCRIPTION
    - 将运行时代码压缩为 .love 并追加到 LÖVE 11.5 可执行文件尾部，生成 kr-coop.exe / kr-coop-console.exe；
    - 拷贝 LÖVE 运行时 DLL 与 license.txt；
    - _assets 约 4.6GB，默认目录拷贝（-AssetMode Copy），也支持同盘硬链接（-AssetMode HardLink），
      绝不把 _assets 打进 .love/exe（避免超过 zip32 / PE 4GB 限制）；
    - 生成 启动游戏.bat、启动游戏-控制台.bat、README_启动说明.txt；
    - 输出目录默认 dist/kr-coop-<Version>-win64。
.PARAMETER Version
    版本号，默认 v1.0（可写 1.0，脚本会规范化为 v1.0）。
.PARAMETER LoveDir
    LÖVE 11.5 运行目录；缺省自动查找 D:\LOVE、%LOCALAPPDATA%\Programs\LOVE 等。
.PARAMETER OutDir
    输出目录；默认 <repo>\dist\kr-coop-<Version>-win64。
.PARAMETER AssetMode
    Copy（默认，完整目录拷贝，独立可分发）或 HardLink（同盘硬链接，节省空间）。
.PARAMETER RunVerify
    打包后顺带执行 scripts/verify.ps1 -Phase 5。
#>
param(
    [string]$Version = "v1.0",
    [string]$LoveDir = $env:KR_LOVE_DIR,
    [string]$OutDir = "",
    [ValidateSet("Copy", "HardLink")]
    [string]$AssetMode = "Copy",
    [switch]$RunVerify
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

if ($Version -notmatch '^v') { $Version = "v$Version" }
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "dist\kr-coop-$Version-win64" }
$OutDir = [IO.Path]::GetFullPath($OutDir)

function Resolve-LoveDir([string]$hint) {
    $candidates = @()
    if ($hint) { $candidates += $hint }
    if ($env:KR_LOVE_DIR) { $candidates += $env:KR_LOVE_DIR }
    $candidates += @(
        "D:\LOVE",
        "$env:LOCALAPPDATA\Programs\LOVE",
        "C:\Program Files\LOVE",
        "C:\Program Files (x86)\LOVE"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path (Join-Path $c "love.exe")) -and (Test-Path (Join-Path $c "lovec.exe"))) {
            return (Resolve-Path $c).Path
        }
    }
    return $null
}

$love = Resolve-LoveDir $LoveDir
if (-not $love) {
    throw "未找到 LÖVE 11.5 运行目录（需包含 love.exe / lovec.exe）；请通过 -LoveDir 或 KR_LOVE_DIR 指定。"
}
$loveExe = Join-Path $love "love.exe"
$loveConsoleExe = Join-Path $love "lovec.exe"
$license = Join-Path $love "license.txt"
if (-not (Test-Path $license)) { throw "缺少 LÖVE license.txt: $license" }

$versionInfo = (Get-Item $loveExe).VersionInfo.FileVersion
Write-Host "[INFO] LÖVE: $love ($versionInfo)" -ForegroundColor Cyan

$assetsSrc = Join-Path $RepoRoot "_assets"
if (-not (Test-Path (Join-Path $assetsSrc "assets_index.bin"))) {
    throw "缺少 _assets/assets_index.bin，请先准备完整资源目录。"
}

# ---- 磁盘空间检查 ----
$assetStat = Get-ChildItem $assetsSrc -Recurse -File -ErrorAction Stop | Measure-Object -Property Length -Sum
$assetBytes = [int64]$assetStat.Sum
$assetCount = [int]$assetStat.Count
$driveRoot = [IO.Path]::GetPathRoot($OutDir)
$drive = New-Object IO.DriveInfo($driveRoot)
$reserve = [int64](300MB)
$required = if ($AssetMode -eq "Copy") { $assetBytes + $reserve } else { $reserve }
Write-Host ("[INFO] _assets: {0} files, {1:N2} GB (logical)" -f $assetCount, ($assetBytes / 1GB))
Write-Host ("[INFO] target drive {0}: free {1:N1} GB, need >= {2:N2} GB (AssetMode={3})" -f $driveRoot, ($drive.AvailableFreeSpace / 1GB), ($required / 1GB), $AssetMode)
if ($drive.AvailableFreeSpace -lt $required) {
    throw ("磁盘空间不足：{0} 剩余 {1:N2} GB，需要 {2:N2} GB" -f $driveRoot, ($drive.AvailableFreeSpace / 1GB), ($required / 1GB))
}

$script:stage = $null
$script:loveArchive = $null
try {
    if (Test-Path $OutDir) {
        Write-Host "[INFO] cleaning existing output: $OutDir"
        Remove-Item -Recurse -Force $OutDir
    }
    $outParent = Split-Path -Parent $OutDir
    if (-not (Test-Path $outParent)) { New-Item -ItemType Directory -Path $outParent -Force | Out-Null }
    New-Item -ItemType Directory -Path $OutDir | Out-Null

    # ---- 1. 收集运行时源码（不含 _assets / .git / dist / docs / tests / scripts） ----
    $stageParent = Join-Path $env:TEMP ("kr_package_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    $script:stage = Join-Path $stageParent "src"
    New-Item -ItemType Directory -Path $script:stage -Force | Out-Null

    $codeDirs = @("all", "all-desktop", "coop", "dove_modules", "kr1", "kr1-desktop", "lib", "patches", "plugin", "slot_2")
    foreach ($d in $codeDirs) {
        $src = Join-Path $RepoRoot $d
        if (Test-Path $src) {
            Copy-Item -Path $src -Destination $script:stage -Recurse -Force
        }
    }
    $codeFiles = @(
        "main.lua", "conf.lua", "version.lua", "main_globals.lua", "settings_template.lua",
        "lldebugger.lua", "https.dll", "current_version_commit_hash.txt", "args.lua", "build_info.lua"
    )
    foreach ($f in $codeFiles) {
        $src = Join-Path $RepoRoot $f
        if (Test-Path $src) { Copy-Item -Path $src -Destination (Join-Path $script:stage $f) -Force }
    }
    $stageStat = Get-ChildItem $script:stage -Recurse -File | Measure-Object -Property Length -Sum
    Write-Host ("[INFO] staged runtime code: {0} files, {1:N1} MB" -f $stageStat.Count, ($stageStat.Sum / 1MB))

    # ---- 2. 生成 .love 归档（仅代码，不含 _assets） ----
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $script:loveArchive = Join-Path $stageParent "kr-coop-$Version.love"
    [IO.Compression.ZipFile]::CreateFromDirectory($script:stage, $script:loveArchive, [IO.Compression.CompressionLevel]::Optimal, $false)
    $loveSize = (Get-Item $script:loveArchive).Length
    Write-Host ("[INFO] code archive: {0:N2} MB" -f ($loveSize / 1MB))

    # ---- 3. 生成 fused exe + 运行时 DLL ----
    function New-FusedExe([string]$baseExe, [string]$archive, [string]$dest) {
        Copy-Item -Path $baseExe -Destination $dest -Force
        $srcBytes = [IO.File]::ReadAllBytes($archive)
        $fs = [IO.File]::Open($dest, [IO.FileMode]::Append, [IO.FileAccess]::Write)
        try { $fs.Write($srcBytes, 0, $srcBytes.Length) } finally { $fs.Close() }
    }

    $gameExe = Join-Path $OutDir "kr-coop.exe"
    $consoleExe = Join-Path $OutDir "kr-coop-console.exe"
    New-FusedExe $loveExe $script:loveArchive $gameExe
    New-FusedExe $loveConsoleExe $script:loveArchive $consoleExe

    Get-ChildItem -Path $love -Filter "*.dll" -File | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $OutDir $_.Name) -Force
    }
    Copy-Item -Path $license -Destination (Join-Path $OutDir "license.txt") -Force

    # ---- 4. 同级 _assets（目录拷贝或同盘硬链接） ----
    $assetsDst = Join-Path $OutDir "_assets"
    if ($AssetMode -eq "HardLink") {
        $srcRoot = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($assetsSrc))
        if ($srcRoot -ne $driveRoot) {
            Write-Host "[WARN] source/target drives differ; fallback to Copy"
            $AssetMode = "Copy"
        }
    }

    if ($AssetMode -eq "HardLink") {
        $srcFull = (Resolve-Path $assetsSrc).Path.TrimEnd('\')
        Get-ChildItem -Path $assetsSrc -Recurse -File | ForEach-Object {
            $rel = $_.FullName.Substring($srcFull.Length).TrimStart('\')
            $dst = Join-Path $assetsDst $rel
            $parent = Split-Path -Parent $dst
            if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            New-Item -ItemType HardLink -Path $dst -Target $_.FullName -Force | Out-Null
        }
        Write-Host "[INFO] _assets hardlinked (same volume)."
    } else {
        $robocopy = Get-Command robocopy.exe -ErrorAction SilentlyContinue
        if ($robocopy) {
            $null = & $robocopy.Source $assetsSrc $assetsDst /E /NFL /NDL /NJH /NJS /NP /MT:16 /R:2 /W:2
            if ($LASTEXITCODE -ge 8) { throw "robocopy _assets failed, exit=$LASTEXITCODE" }
        } else {
            Copy-Item -Path $assetsSrc -Destination $assetsDst -Recurse -Force
        }
    }

    $dstAssetStat = Get-ChildItem $assetsDst -Recurse -File -ErrorAction Stop | Measure-Object -Property Length -Sum
    if ([int]$dstAssetStat.Count -ne $assetCount -or [int64]$dstAssetStat.Sum -ne $assetBytes) {
        throw ("_assets copy incomplete: dst {0} files/{1} bytes != src {2} files/{3} bytes" -f $dstAssetStat.Count, $dstAssetStat.Sum, $assetCount, $assetBytes)
    }
    Write-Host ("[INFO] _assets ready: {0} files, {1:N2} GB" -f $dstAssetStat.Count, ($dstAssetStat.Sum / 1GB))

    # ---- 5. 启动脚本与说明 ----
    $batMain = @"
@echo off
cd /d "%~dp0"
start "" "%~dp0kr-coop.exe" %*
"@
    Set-Content -Path (Join-Path $OutDir "启动游戏.bat") -Value $batMain -Encoding ASCII

    $batConsole = @"
@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo Kingdom Rush 3P Co-op $Version (console debug)
echo Running: %~dp0kr-coop-console.exe %*
"%~dp0kr-coop-console.exe" %*
echo.
echo Process exited with code %ERRORLEVEL%. Press any key to close...
pause >nul
"@
    Set-Content -Path (Join-Path $OutDir "启动游戏-控制台.bat") -Value $batConsole -Encoding ASCII

    $readme = @"
Kingdom Rush 三人联机版 $Version — Windows 64 位发布包启动说明
================================================================

一、如何启动
1. 解压/保持本目录完整（kr-coop.exe、所有 *.dll、license.txt、_assets 必须处于同一级目录，不能单独移动 exe）。
2. 双击「启动游戏.bat」或「kr-coop.exe」即可启动。
   - 若出现 LÖVE 启动设置页，点击页面上的开始/启动按钮即可进入地图界面；本版本已移除原版启动时的“作者的话/必做选择题”答题页。
   - 需要查看控制台日志/排查问题时，双击「启动游戏-控制台.bat」（调用 kr-coop-console.exe，保留命令行输出；退出后暂停显示退出码）。
3. 启动后可看到地图界面，右上角有「3P Co-op Lobby」入口；单机可正常选关/进入战斗，联机点击该入口打开大厅。
4. 存档位置：%APPDATA%\LOVE\kingdom_rush_dove\（请勿删除存档；升级/重新解压不会清空存档）。

二、局域网三人联机（P1 房主 + P2/P3 客户端）
1. 建议先用同一局域网/同一路由器的 3 台电脑（或同机三开）：
   - 防火墙：首次启动如弹出 Windows 防火墙提示，请允许「kr-coop.exe」在专用网络通信；
     若未弹窗，请手动放行入站/出站 UDP 端口 22122（游戏通信）与 22124（局域网 UI 广播发现，默认端口）。
     仅使用 IP 直连时至少放行 UDP 22122；使用自动搜房时需同时放行 UDP 22124。
2. P1 建房：
   - 点击大厅入口 → 填写昵称、房间名、选择英雄、游戏端口(22122)/发现端口(22124)、关卡与难度、出怪量/生命/伤害/速度倍率；
   - 点击「Create Room」进入房间页（LOBBY 阶段可继续微调配置；进入 LOADING 后配置锁定）。
3. P2 / P3 加入：
   - 打开大厅，LAN ROOMS 列表会自动通过 UDP 22124 刷新（可点 Refresh Rooms）；
     点击对应房间的 Join 即可加入；也可在 Direct IP 填房主局域网 IP + 端口 22122 后点「Join by IP」直连。
   - 进入房间页后点击「Ready / Unready」准备。
4. P1 在房间页等待 3 个席位均 ONLINE 且 READY 后点击「Start Match」，三端同步进入同一关卡。
5. 规则提示：仅 P1 出怪；P1 漏怪残血传给 P2，P2 漏怪传 P3，P3 漏怪才扣全队共享生命；
   终点不再加钱，击杀赏金按 P1 设置的分红比例分配（原版掉钱）。

三、局内 HUD 操作（联机时）
- 左上/顶部 HUD：显示房间、波次、金币、生命、三端队友摘要；观战按钮 View P1/P2/P3（自己显示 Self PX）。
- 分红比例（仅 P1 房主可调）：-5% / +5% 及 0% / 50% / 100% 预设；P2/P3 只读显示。
- 100G 零手续费互转：点击队友旁的 Give PX -100G 按钮（余额不足自动禁用）。
- 统一倍速 1x/2x 与暂停：仅 P1 操作并同步三端。
- 观战：点击 View PX 只读观战（含 exoskeleton 骨骼动画），后台仿真继续；点击 Self PX 返回。
- 提前召波：仅 P1 可触发；F6/F7 等作弊热键与 time_rewind 在联机中禁用。

四、常见问题
- 启动黑屏/找不到资源：确认 _assets 目录与 kr-coop.exe 同级且完整（约 4.6GB，5175+ 资源文件）；不要只复制 exe。
- 搜不到房间：确认同一网段、防火墙放行 UDP 22124（发现）与 22122（游戏）；或直接使用 IP 直连填房主 IP。
- 联机掉线/房主退出：约 6 秒心跳超时后提示，重新建房/加入即可（原型不支持中途热插拔重连）。
- 本包由 LÖVE 11.5 运行；license.txt 为 LÖVE 许可文件。

五、版本信息
- 发布版本：$Version
- 打包时间：$(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
- 构建源码提交：$(try { (git -C $RepoRoot rev-parse --short HEAD) } catch { "unknown" })
- 组成：kr-coop.exe（fused 代码）/ kr-coop-console.exe / LÖVE 11.5 DLL / license.txt / _assets（外部资源，不进入 exe）/ 启动脚本与说明
"@
    Set-Content -Path (Join-Path $OutDir "README_启动说明.txt") -Value $readme -Encoding UTF8

    $exeSize = (Get-Item $gameExe).Length
    $consoleSize = (Get-Item $consoleExe).Length
    $totalStat = Get-ChildItem $OutDir -Recurse -File | Measure-Object -Property Length -Sum
    $shaAlg = [Security.Cryptography.SHA256]::Create()
    $shaStream = [IO.File]::OpenRead($gameExe)
    try { $shaBytes = $shaAlg.ComputeHash($shaStream) } finally { $shaStream.Close(); $shaAlg.Dispose() }
    $sha = ($shaBytes | ForEach-Object { $_.ToString("x2") }) -join ""
    Write-Host ""
    Write-Host "[PASS] package built: $OutDir" -ForegroundColor Green
    Write-Host ("  version        : {0}" -f $Version)
    Write-Host ("  kr-coop.exe    : {0:N2} MB (SHA256 {1})" -f ($exeSize / 1MB), $sha)
    Write-Host ("  console exe    : {0:N2} MB" -f ($consoleSize / 1MB))
    Write-Host ("  code archive   : {0:N2} MB (embedded, excluded _assets)" -f ($loveSize / 1MB))
    Write-Host ("  _assets        : {0} files, {1:N2} GB ({2})" -f $dstAssetStat.Count, ($dstAssetStat.Sum / 1GB), $AssetMode)
    Write-Host ("  total logical  : {0:N2} GB ({1} files)" -f ($totalStat.Sum / 1GB), $totalStat.Count)
    Write-Host ("  save directory : %APPDATA%\LOVE\kingdom_rush_dove")

    if ($RunVerify) {
        Write-Host "[INFO] running scripts/verify.ps1 -Phase 5 ..." -ForegroundColor Cyan
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "scripts\verify.ps1") -Phase 5
        if ($LASTEXITCODE -ne 0) { throw "verify.ps1 -Phase 5 failed (exit=$LASTEXITCODE)" }
    }
} finally {
    if ($script:stage) {
        $stageParent = Split-Path -Parent $script:stage
        if ($stageParent -and (Test-Path $stageParent) -and $stageParent.StartsWith($env:TEMP, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -Recurse -Force $stageParent -ErrorAction SilentlyContinue
        }
    }
}
