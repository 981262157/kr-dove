<#
.SYNOPSIS
    Phase 1 三端无头握手 / 同关加载回归测试。
    启动 1 个 Host（P1）与 2 个 Client（P2/P3）的真实 LÖVE 进程，通过 lua-enet 完成：
      房间创建/加入 -> 心跳 -> 三人英雄交换 -> 开局配置（倍率/关卡）锁定同步 ->
      三端同关加载且各自使用不同英雄 -> 联机禁用 time_rewind / 作弊热键 ->
      统一 1x/2x 倍速与暂停同步 -> 断线检测（P3 离开后剩余席位同步）。
#>
param(
    [string]$LoveExe = $env:KR_LOVE_EXE
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Set-Location $RepoRoot

function Find-LoveExe($hint) {
    if ($hint -and (Test-Path $hint)) { return $hint }
    $cmd = Get-Command "love" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "C:\Program Files\LOVE\love.exe",
        "C:\Program Files (x86)\LOVE\love.exe",
        "$env:LOCALAPPDATA\Programs\LOVE\love.exe",
        "D:\LOVE\love.exe",
        "D:\develop\LOVE\love.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    return $null
}

function Resolve-ConsoleLove($exe) {
    $console = Join-Path (Split-Path -Parent $exe) "lovec.exe"
    if (Test-Path $console) { return $console }
    return $exe
}

# 若本机没有美术资源包（DDS 未随 git 仓库分发），生成无头测试用的 4x4 占位 DDS。
# 测试以 render=false 运行，仅验证加载链路/联机状态，占位纹理不会被提交（.gitignore 忽略）。
function Ensure-HeadlessAssets {
    $assetDir = Join-Path $RepoRoot "_assets\kr1-desktop\images\fullhd"
    $probe = Join-Path $assetDir "gui_common.dds"
    if (Test-Path $probe) { return }

    Write-Host "[WARN] 美术资源 DDS 缺失，为无头测试生成占位纹理（仅本地测试使用）" -ForegroundColor Yellow
    $dds = New-Object byte[] 136
    [Text.Encoding]::ASCII.GetBytes("DDS ").CopyTo($dds, 0)
    [BitConverter]::GetBytes([uint32]124).CopyTo($dds, 4)
    [BitConverter]::GetBytes([uint32]0x00081007).CopyTo($dds, 8)
    [BitConverter]::GetBytes([uint32]4).CopyTo($dds, 12)
    [BitConverter]::GetBytes([uint32]4).CopyTo($dds, 16)
    [BitConverter]::GetBytes([uint32]8).CopyTo($dds, 20)
    [BitConverter]::GetBytes([uint32]32).CopyTo($dds, 76)
    [BitConverter]::GetBytes([uint32]4).CopyTo($dds, 80)
    [Text.Encoding]::ASCII.GetBytes("DXT1").CopyTo($dds, 84)
    [BitConverter]::GetBytes([uint32]0x1000).CopyTo($dds, 108)

    $created = 0
    Get-ChildItem $assetDir -Filter "*.bin" | ForEach-Object {
        $bytes = [IO.File]::ReadAllBytes($_.FullName)
        if ($bytes.Length -gt 11 -and [Text.Encoding]::ASCII.GetString($bytes, 0, 4) -eq "KRAB") {
            $atlasCount = [BitConverter]::ToUInt16($bytes, 9)
            $pos = 11
            for ($i = 0; $i -lt $atlasCount; $i++) {
                $len = [BitConverter]::ToUInt16($bytes, $pos)
                $pos += 2
                $name = [Text.Encoding]::UTF8.GetString($bytes, $pos, $len)
                $pos += $len
                if ($name.EndsWith(".dds")) {
                    $outPath = Join-Path $assetDir $name
                    if (-not (Test-Path $outPath)) {
                        [IO.File]::WriteAllBytes($outPath, $dds)
                        $created++
                    }
                }
            }
        }
    }
    Write-Host "[INFO] generated $created placeholder DDS files" -ForegroundColor Yellow
}

$resolvedLove = Find-LoveExe $LoveExe
if (-not $resolvedLove) {
    Write-Host "[FAIL] love.exe not found (set KR_LOVE_EXE or install LÖVE 11.5)" -ForegroundColor Red
    exit 1
}
$love = Resolve-ConsoleLove $resolvedLove
Write-Host "[INFO] using LÖVE: $love" -ForegroundColor Cyan

Ensure-HeadlessAssets

$port = Get-Random -Minimum 23000 -Maximum 45000
$workDir = Join-Path $env:TEMP ("kr_phase1_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $workDir | Out-Null

$warmScript = Join-Path $workDir "warm.jsonl"
@'
{"id":1,"cmd":"configure","args":{}}
{"id":2,"cmd":"quit"}
'@ | Set-Content -Path $warmScript -Encoding ASCII

# 先确保本地存档槽存在，避免三端并发创建存档槽。
$warmOut = Join-Path $workDir "warm.out"
& $love "." "-test" ("`"" + $warmScript + "`"") *> $warmOut
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] warmup process failed" -ForegroundColor Red
    Get-Content $warmOut -Tail 20 | Write-Host
    Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue
    exit 1
}

$hostScript = Join-Path $workDir "host.jsonl"
$p2Script = Join-Path $workDir "p2.jsonl"
$p3Script = Join-Path $workDir "p3.jsonl"

$hostBody = @"
{"id":1,"cmd":"coop_host","args":{"port":$port,"nickname":"P1-Host","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":1,"level_mode":1,"level_difficulty":2,"initial_killer_ratio":0.6,"enemy_gold_multiplier":3}}}
{"id":2,"cmd":"coop_wait","args":{"connected_count":3,"timeout_ms":15000}}
{"id":3,"cmd":"coop_set_config","args":{"config":{"enemy_count_multiplier":1.5,"enemy_health_multiplier":1.2,"enemy_damage_multiplier":1.1,"enemy_speed_multiplier":1.25}}}
{"id":4,"cmd":"wait","args":{"ms":500}}
{"id":5,"cmd":"coop_expect","args":{"state":"LOBBY","seat_id":1,"config_locked":false,"connected_count":3,"hero_count":3}}
{"id":6,"cmd":"coop_start","args":{}}
{"id":7,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":8,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":1,"connected_count":3,"hero_count":3,"heroes":["hero_gerald","hero_alleria","hero_malik"],"local_hero":"hero_gerald","config_applied":true,"config_locked":true,"heroes_templates_loaded":["hero_gerald","hero_alleria","hero_malik"],"config":{"enemy_count_multiplier":1.5,"enemy_health_multiplier":1.2,"enemy_damage_multiplier":1.1,"enemy_speed_multiplier":1.25,"level_idx":1,"gen_id":"kr1"}}}
{"id":9,"cmd":"coop_assert_locked","args":{"config":{"enemy_count_multiplier":2.5}}}
{"id":10,"cmd":"coop_expect","args":{"state":"IN_GAME","config":{"enemy_count_multiplier":1.5}}}
{"id":11,"cmd":"coop_press_cheats","args":{}}
{"id":12,"cmd":"coop_set_speed","args":{"factor":2}}
{"id":13,"cmd":"wait","args":{"ms":500}}
{"id":14,"cmd":"coop_set_paused","args":{"paused":true}}
{"id":15,"cmd":"wait","args":{"ms":1400}}
{"id":16,"cmd":"coop_expect","args":{"state":"IN_GAME","speed_factor":2,"paused":true}}
{"id":17,"cmd":"coop_set_paused","args":{"paused":false}}
{"id":18,"cmd":"wait","args":{"ms":1400}}
{"id":19,"cmd":"coop_wait","args":{"connected_count_exact":2,"timeout_ms":15000}}
{"id":20,"cmd":"coop_expect","args":{"state":"IN_GAME","connected_count_exact":2,"speed_factor":2,"paused":false}}
{"id":21,"cmd":"wait","args":{"ms":2500}}
{"id":22,"cmd":"quit"}
"@
$hostBody | Set-Content -Path $hostScript -Encoding ASCII

function New-ClientScript([string]$name, [string]$hero, [int]$seat, [bool]$leaveEarly) {
    $waitLeave = ""
    $closeCmd = ""
    if ($leaveEarly) {
        $closeCmd = '{"id":13,"cmd":"coop_close","args":{}}' + "`n" + '{"id":14,"cmd":"quit"}'
    } else {
        $waitLeave = "`n" + '{"id":13,"cmd":"coop_wait","args":{"connected_count_exact":2,"timeout_ms":15000}}' + "`n" + '{"id":14,"cmd":"coop_expect","args":{"state":"IN_GAME","connected_count_exact":2,"speed_factor":2,"paused":false}}' + "`n" + '{"id":15,"cmd":"quit"}'
    }
    $body = @"
{"id":1,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$port,"nickname":"$name","hero":"$hero"}}
{"id":2,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":3,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":4,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":$seat,"connected_count":3,"hero_count":3,"heroes":["hero_gerald","hero_alleria","hero_malik"],"local_hero":"$hero","config_applied":true,"config_locked":true,"heroes_templates_loaded":["hero_gerald","hero_alleria","hero_malik"],"config":{"enemy_count_multiplier":1.5,"enemy_health_multiplier":1.2,"enemy_damage_multiplier":1.1,"enemy_speed_multiplier":1.25,"level_idx":1,"gen_id":"kr1"}}}
{"id":5,"cmd":"coop_press_pause_ui","args":{}}
{"id":6,"cmd":"coop_press_cheats","args":{}}
{"id":7,"cmd":"coop_wait","args":{"speed":2,"paused":true,"timeout_ms":20000}}
{"id":8,"cmd":"coop_press_pause_ui","args":{}}
{"id":9,"cmd":"coop_expect","args":{"state":"IN_GAME","speed_factor":2,"paused":true}}
{"id":10,"cmd":"coop_wait","args":{"speed":2,"paused":false,"timeout_ms":20000}}
{"id":11,"cmd":"coop_expect","args":{"state":"IN_GAME","speed_factor":2,"paused":false}}
$closeCmd$waitLeave
"@
    return $body
}

(New-ClientScript "P2" "hero_alleria" 2 $false) | Set-Content -Path $p2Script -Encoding ASCII
(New-ClientScript "P3" "hero_malik" 3 $true) | Set-Content -Path $p3Script -Encoding ASCII

$p4Script = Join-Path $workDir "p4.jsonl"
@"
{"id":1,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$port,"nickname":"P4","hero":"hero_gerald"}}
{"id":2,"cmd":"coop_wait","args":{"state":"ENDED","timeout_ms":15000}}
{"id":3,"cmd":"coop_expect","args":{"state":"ENDED","ended_reason":"room_full"}}
{"id":4,"cmd":"quit"}
"@ | Set-Content -Path $p4Script -Encoding ASCII

$edgeScript = Join-Path $workDir "edge.jsonl"
$unusedPort = $port + 1
$edgePort = $port + 2
@"
{"id":1,"cmd":"coop_try_invalid_hero","args":{"port":$unusedPort,"hero":"hero_not_exist"}}
{"id":2,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$unusedPort,"nickname":"P9","hero":"hero_gerald","connect_timeout":1.0}}
{"id":3,"cmd":"coop_wait","args":{"state":"ENDED","timeout_ms":10000}}
{"id":4,"cmd":"coop_expect","args":{"state":"ENDED","ended_reason":"connect_failed"}}
{"id":5,"cmd":"coop_host","args":{"port":$edgePort,"nickname":"DefaultHost"}}
{"id":6,"cmd":"coop_expect","args":{"state":"LOBBY","seat_id":1,"config":{"gen_id":"kr1","level_idx":1,"enemy_count_multiplier":1}}}
{"id":7,"cmd":"coop_close","args":{}}
{"id":8,"cmd":"quit"}
"@ | Set-Content -Path $edgeScript -Encoding ASCII

$instances = @()
function Start-KrInstance([string]$name, [string]$script) {
    $out = Join-Path $workDir "$name.out"
    $err = Join-Path $workDir "$name.err"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $psi.Arguments = '/c ""' + $love + '" . -test "' + $script + '" > "' + $out + '" 2> "' + $err + '""'
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    return [pscustomobject]@{ Name = $name; Process = $p; Out = $out; Err = $err }
}

$instances += Start-KrInstance "host" $hostScript
Start-Sleep -Milliseconds 700
$instances += Start-KrInstance "p2" $p2Script
Start-Sleep -Milliseconds 150
$instances += Start-KrInstance "p3" $p3Script
$instances += Start-KrInstance "edge" $edgeScript

# 等待主房间进入 IN_GAME 后，再启动第 4 个客户端验证满员拒绝（避免抢座）
$hostOutPath = Join-Path $workDir "host.out"
$waitInGameDeadline = (Get-Date).AddSeconds(75)
while ((Get-Date) -lt $waitInGameDeadline) {
    if (Test-Path $hostOutPath) {
        $hostText = Get-Content -Raw $hostOutPath -ErrorAction SilentlyContinue
        if ($hostText -and $hostText -match '"state":"IN_GAME"') { break }
    }
    Start-Sleep -Milliseconds 150
}
$instances += Start-KrInstance "p4" $p4Script

$deadline = (Get-Date).AddSeconds(110)
while ($true) {
    $alive = @()
    foreach ($inst in $instances) {
        $inst.Process.Refresh()
        if (-not $inst.Process.HasExited) { $alive += $inst }
    }
    if ($alive.Count -eq 0) { break }
    if ((Get-Date) -ge $deadline) { break }
    Start-Sleep -Milliseconds 200
}

$failed = $false
foreach ($inst in $instances) {
    $inst.Process.Refresh()
    if (-not $inst.Process.HasExited) {
        Write-Host "[FAIL] $($inst.Name) timed out" -ForegroundColor Red
        try { $inst.Process.Kill() } catch {}
        $failed = $true
        continue
    }

    $inst.Process.WaitForExit()
    $code = $inst.Process.ExitCode
    $text = ""
    if (Test-Path $inst.Out) { $text = Get-Content -Raw $inst.Out }
    $instFailed = $false

    if ($code -ne 0) {
        Write-Host "[FAIL] $($inst.Name) exited with code $code" -ForegroundColor Red
        $instFailed = $true
    }
    if ($text -match '"ok":false') {
        Write-Host "[FAIL] $($inst.Name) reported command failure" -ForegroundColor Red
        $instFailed = $true
    }

    if ($inst.Name -in @("host", "p2", "p3")) {
        if ($text -notmatch '"blocked":true') {
            Write-Host "[FAIL] $($inst.Name) does not show blocked cheats result" -ForegroundColor Red
            $instFailed = $true
        }
        if ($text -notmatch '"state":"IN_GAME"') {
            Write-Host "[FAIL] $($inst.Name) did not reach IN_GAME" -ForegroundColor Red
            $instFailed = $true
        }
        if ($inst.Name -ne "host" -and $text -notmatch '"pause_blocked":true') {
            Write-Host "[FAIL] $($inst.Name) did not block non-host pause UI" -ForegroundColor Red
            $instFailed = $true
        }
    } elseif ($inst.Name -eq "p4") {
        if ($text -notmatch '"ended_reason":"room_full"') {
            Write-Host "[FAIL] p4 did not receive room_full reject reason" -ForegroundColor Red
            $instFailed = $true
        }
    } elseif ($inst.Name -eq "edge") {
        if ($text -notmatch '"ended_reason":"connect_failed"') {
            Write-Host "[FAIL] edge did not report connect_failed timeout" -ForegroundColor Red
            $instFailed = $true
        }
        if ($text -notmatch '"rejected":true') {
            Write-Host "[FAIL] edge did not reject invalid hero at room layer" -ForegroundColor Red
            $instFailed = $true
        }
    }

    if ($instFailed) {
        $failed = $true
        if ($text) {
            Write-Host "---- $($inst.Name) output tail ----" -ForegroundColor DarkYellow
            ($text -split "`n" | Select-Object -Last 12) | ForEach-Object { Write-Host $_ }
        }
    }
}

Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue

if ($failed) {
    Write-Host "RESULT: FAIL (phase1 co-op handshake)" -ForegroundColor Red
    exit 1
}

Write-Host "[PASS] phase1 three-client handshake / config lock / heroes / cheats / speed-pause sync / disconnect / pause-UI guard / room_full / join-timeout / hero-validation" -ForegroundColor Green
Write-Host "RESULT: PASS" -ForegroundColor Green
exit 0
