<#
.SYNOPSIS
    Phase 4 三端无头回归：
      A. Boss/特殊剧情关（kr1 第 12 关 Veznan）：三端同步触发 level.update 生成本地 Boss；
         Boss(lives_cost=20) 残血跨 P1→P2→P3 接力并扣血判负；死亡分裂子单位保留 origin（O-7）。
      B. 局域网 UDP 广播自动搜房 + 发现列表一键加入；真实进程硬杀（taskkill /T）窗口内漏怪改道 P3、
         在途清零、血量同步（O-8）；房主退出优雅提示/HUD 结束态。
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

$workDir = Join-Path $env:TEMP ("kr_phase4_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $workDir | Out-Null

$warmScript = Join-Path $workDir "warm.jsonl"
@'
{"id":1,"cmd":"configure","args":{}}
{"id":2,"cmd":"quit"}
'@ | Set-Content -Path $warmScript -Encoding ASCII

$warmOut = Join-Path $workDir "warm.out"
& $love "." "-test" ("`"" + $warmScript + "`"") *> $warmOut
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] warmup process failed" -ForegroundColor Red
    Get-Content $warmOut -Tail 20 | Write-Host
    Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue
    exit 1
}

$allFailed = $false

function Start-KrInstance([string]$name, [string]$script, [string]$subDir) {
    $dir = Join-Path $workDir $subDir
    $out = Join-Path $dir "$name.out"
    $err = Join-Path $dir "$name.err"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $psi.Arguments = '/c ""' + $love + '" . -test "' + $script + '" > "' + $out + '" 2> "' + $err + '""'
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    return [pscustomobject]@{ Name = $name; Process = $p; Out = $out; Err = $err; Dir = $dir }
}

function Show-Failure($inst, [int]$tail = 16) {
    $text = ""
    if (Test-Path $inst.Out) { $text = Get-Content -Raw $inst.Out }
    if ($text) {
        Write-Host "---- $($inst.Name) output tail ----" -ForegroundColor DarkYellow
        ($text -split "`n" | Select-Object -Last $tail) | ForEach-Object { Write-Host $_ }
    }
}

# ============================ Scenario A: Boss / special level + O-7 ============================
Write-Host "[INFO] Scenario A: Boss/special level 12 + death-spawn origin" -ForegroundColor Cyan
$dirA = Join-Path $workDir "scenarioA"
New-Item -ItemType Directory -Path $dirA | Out-Null
$portA = Get-Random -Minimum 23000 -Maximum 44000

$hostA = Join-Path $dirA "host.jsonl"
@"
{"id":1,"cmd":"coop_host","args":{"port":$portA,"nickname":"P1-Host","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":12,"level_mode":1,"level_difficulty":2}}}
{"id":2,"cmd":"coop_wait","args":{"connected_count":3,"timeout_ms":15000}}
{"id":3,"cmd":"coop_start","args":{}}
{"id":4,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":5,"cmd":"coop_test_quiet","args":{}}
{"id":5.1,"cmd":"tick","args":{"n":2}}
{"id":5.2,"cmd":"coop_test_dismiss_ui","args":{}}
{"id":5.3,"cmd":"tick","args":{"n":1}}
{"id":6,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":1,"gold":1300,"lives":20}}
{"id":7,"cmd":"coop_test_barrier","args":{"name":"level_ready","timeout_ms":30000}}
{"id":8,"cmd":"tick","args":{"n":5}}
{"id":9,"cmd":"coop_expect","args":{"level_boss_template":"eb_veznan","level_boss_lives_cost":20}}
{"id":10,"cmd":"coop_test_barrier","args":{"name":"boss_checked","timeout_ms":30000}}
{"id":11,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_orc_rider","pi":2,"spi":1,"hp":1,"hp_max":1,"frozen":true}}
{"id":12,"cmd":"tick","args":{"n":2}}
{"id":13,"cmd":"coop_test_death_spawn_origin","args":{"template":"enemy_orc_rider"}}
{"id":14,"cmd":"tick","args":{"n":2}}
{"id":15,"cmd":"coop_expect_enemy","args":{"template":"enemy_orc_armored_mad","origin_pi":2,"origin_spi":1}}
{"id":16,"cmd":"coop_test_clear_enemies","args":{"template":"enemy_orc_rider"}}
{"id":17,"cmd":"coop_test_clear_enemies","args":{"template":"enemy_orc_armored_mad"}}
{"id":18,"cmd":"tick","args":{"n":3}}
{"id":19,"cmd":"coop_test_barrier","args":{"name":"o7_done","timeout_ms":30000}}
{"id":20,"cmd":"coop_test_spawn_enemy","args":{"template":"eb_veznan","pi":1,"spi":2,"hp":1,"hp_max":50,"frozen":true}}
{"id":21,"cmd":"tick","args":{"n":2}}
{"id":22,"cmd":"coop_test_move_enemies_to_goal","args":{"template":"eb_veznan","hp":1}}
{"id":23,"cmd":"tick","args":{"n":3}}
{"id":24,"cmd":"coop_wait","args":{"lives":0,"timeout_ms":20000}}
{"id":25,"cmd":"coop_wait","args":{"victory":false,"timeout_ms":15000}}
{"id":26,"cmd":"coop_expect","args":{"lives":0,"victory":false,"gold":1300,"in_flight_count":0,"state":"IN_GAME"}}
{"id":27,"cmd":"coop_test_barrier","args":{"name":"boss_done","timeout_ms":30000}}
{"id":28,"cmd":"quit"}
"@ | Set-Content -Path $hostA -Encoding ASCII

function New-BossClient([string]$name, [string]$hero, [int]$seat) {
    $isP3 = $seat -eq 3
    return @"
{"id":1,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$portA,"nickname":"$name","hero":"$hero"}}
{"id":2,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":3,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":4,"cmd":"coop_test_quiet","args":{}}
{"id":5,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":$seat,"gold":1300,"lives":20}}
{"id":6,"cmd":"coop_test_barrier","args":{"name":"level_ready","timeout_ms":30000}}
{"id":7,"cmd":"tick","args":{"n":5}}
{"id":8,"cmd":"coop_expect","args":{"level_boss_template":"eb_veznan","level_boss_lives_cost":20}}
{"id":9,"cmd":"coop_test_barrier","args":{"name":"boss_checked","timeout_ms":30000}}
{"id":10,"cmd":"coop_test_barrier","args":{"name":"o7_done","timeout_ms":30000}}
{"id":11,"cmd":"coop_wait_enemy","args":{"template":"eb_veznan","hp":1,"hp_max":50,"origin_pi":1,"origin_spi":2,"timeout_ms":25000}}
{"id":12,"cmd":"coop_expect_enemy","args":{"template":"eb_veznan","hp":1,"hp_max":50,"pi":1,"spi":2,"origin_pi":1,"origin_spi":2,"patched":true,"lives_cost":20}}
{"id":13,"cmd":"coop_test_move_enemies_to_goal","args":{"template":"eb_veznan","hp":1}}
{"id":14,"cmd":"tick","args":{"n":3}}
{"id":15,"cmd":"coop_wait","args":{"lives":0,"timeout_ms":20000}}
{"id":16,"cmd":"coop_wait","args":{"victory":false,"timeout_ms":15000}}
{"id":17,"cmd":"coop_expect","args":{"lives":0,"victory":false,"gold":1300,"in_flight_count":0,"state":"IN_GAME"}}
{"id":18,"cmd":"coop_test_barrier","args":{"name":"boss_done","timeout_ms":30000}}
{"id":18.1,"cmd":"wait","args":{"ms":300}}
{"id":19,"cmd":"quit"}
"@
}

$p2A = Join-Path $dirA "p2.jsonl"
$p3A = Join-Path $dirA "p3.jsonl"
(New-BossClient "P2" "hero_alleria" 2) | Set-Content -Path $p2A -Encoding ASCII
(New-BossClient "P3" "hero_malik" 3) | Set-Content -Path $p3A -Encoding ASCII

$instancesA = @()
$instancesA += Start-KrInstance "host" $hostA "scenarioA"
Start-Sleep -Milliseconds 700
$instancesA += Start-KrInstance "p2" $p2A "scenarioA"
Start-Sleep -Milliseconds 150
$instancesA += Start-KrInstance "p3" $p3A "scenarioA"

$deadlineA = (Get-Date).AddSeconds(100)
while ($true) {
    $alive = @()
    foreach ($inst in $instancesA) {
        $inst.Process.Refresh()
        if (-not $inst.Process.HasExited) { $alive += $inst }
    }
    if ($alive.Count -eq 0) { break }
    if ((Get-Date) -ge $deadlineA) { break }
    Start-Sleep -Milliseconds 150
}

foreach ($inst in $instancesA) {
    $inst.Process.Refresh()
    if (-not $inst.Process.HasExited) {
        Write-Host "[FAIL] ScenarioA $($inst.Name) timed out" -ForegroundColor Red
        try { $inst.Process.Kill() } catch {}
        $allFailed = $true
        continue
    }
    $inst.Process.WaitForExit()
    $code = $inst.Process.ExitCode
    $text = ""
    if (Test-Path $inst.Out) { $text = Get-Content -Raw $inst.Out }
    $bad = ($code -ne 0) -or ($text -match '"ok":false') -or ($text -notmatch '"state":"IN_GAME"')
    if ($inst.Name -eq "host" -and $text -notmatch '"level_boss_template":"eb_veznan"') {
        # level_boss_template appears only in request; verify via absence of failure & exit code
    }
    if ($bad) {
        Write-Host "[FAIL] ScenarioA $($inst.Name) exit=$code" -ForegroundColor Red
        Show-Failure $inst
        $allFailed = $true
    }
}

# ============================ Scenario B: UDP discovery + hard kill + graceful leave ============================
Write-Host "[INFO] Scenario B: UDP discovery + real hard kill window + graceful host leave" -ForegroundColor Cyan
$dirB = Join-Path $workDir "scenarioB"
New-Item -ItemType Directory -Path $dirB | Out-Null
$portB = Get-Random -Minimum 23000 -Maximum 44000
$discoPort = Get-Random -Minimum 44001 -Maximum 49000
$marker = Join-Path $dirB "kill.marker"

$hostB = Join-Path $dirB "host.jsonl"
@"
{"id":1,"cmd":"coop_host","args":{"port":$portB,"discovery_port":$discoPort,"room_name":"Phase4-LAN","nickname":"P1-Host","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":7,"level_mode":1,"level_difficulty":2}}}
{"id":2,"cmd":"wait","args":{"ms":2200}}
{"id":2.5,"cmd":"coop_wait","args":{"connected_count":2,"timeout_ms":25000}}
{"id":3,"cmd":"coop_wait","args":{"connected_count":3,"timeout_ms":25000}}
{"id":4,"cmd":"coop_start","args":{}}
{"id":5,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":6,"cmd":"coop_test_quiet","args":{}}
{"id":6.1,"cmd":"tick","args":{"n":2}}
{"id":6.2,"cmd":"coop_test_dismiss_ui","args":{}}
{"id":6.3,"cmd":"tick","args":{"n":1}}
{"id":7,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":1,"gold":700,"lives":20}}
{"id":8,"cmd":"coop_test_barrier","args":{"name":"hardkill_ready","timeout_ms":30000}}
{"id":9,"cmd":"coop_test_wait_file_window_leak","args":{"file":"$($marker.Replace('\','/'))","template":"enemy_bandit","pi":1,"spi":2,"hp":1,"hp_max":50,"timeout_ms":15000}}
{"id":10,"cmd":"coop_wait","args":{"in_flight_count":0,"timeout_ms":25000}}
{"id":11,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":20000}}
{"id":12,"cmd":"coop_expect","args":{"state":"IN_GAME","lives":19,"gold":700,"in_flight_count":0,"connected_count":2,"notice_contains":"P2"}}
{"id":13,"cmd":"coop_host_announce_leave","args":{}}
{"id":14,"cmd":"wait","args":{"ms":1500}}
{"id":15,"cmd":"quit"}
"@ | Set-Content -Path $hostB -Encoding ASCII

$p2B = Join-Path $dirB "p2.jsonl"
@"
{"id":1,"cmd":"coop_discovery_start","args":{"port":$discoPort}}
{"id":2,"cmd":"coop_discovery_wait","args":{"timeout_ms":15000}}
{"id":3,"cmd":"coop_join_discovered","args":{"nickname":"P2","hero":"hero_alleria","room_port":$portB}}
{"id":4,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":5,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":6,"cmd":"coop_test_quiet","args":{}}
{"id":7,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":2,"gold":700,"lives":20}}
{"id":8,"cmd":"coop_test_barrier","args":{"name":"hardkill_ready","timeout_ms":30000}}
{"id":9,"cmd":"wait","args":{"ms":12000}}
{"id":10,"cmd":"quit"}
"@ | Set-Content -Path $p2B -Encoding ASCII

$p3B = Join-Path $dirB "p3.jsonl"
@"
{"id":1,"cmd":"coop_discovery_start","args":{"port":$discoPort}}
{"id":2,"cmd":"coop_discovery_wait","args":{"timeout_ms":15000}}
{"id":3,"cmd":"coop_join_discovered","args":{"nickname":"P3","hero":"hero_malik","room_port":$portB}}
{"id":4,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":5,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":6,"cmd":"coop_test_quiet","args":{}}
{"id":7,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":3,"gold":700,"lives":20}}
{"id":8,"cmd":"coop_test_barrier","args":{"name":"hardkill_ready","timeout_ms":30000}}
{"id":9,"cmd":"coop_wait_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"origin_pi":1,"origin_spi":2,"timeout_ms":25000}}
{"id":10,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":2,"origin_pi":1,"origin_spi":2,"patched":true}}
{"id":11,"cmd":"coop_test_move_enemies_to_goal","args":{"template":"enemy_bandit","hp":1}}
{"id":12,"cmd":"tick","args":{"n":3}}
{"id":13,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":15000}}
{"id":14,"cmd":"coop_expect","args":{"state":"IN_GAME","lives":19,"gold":700,"notice_contains":"P2"}}
{"id":15,"cmd":"coop_wait","args":{"state":"ENDED","timeout_ms":15000}}
{"id":16,"cmd":"coop_expect","args":{"state":"ENDED","ended_reason":"host_left","notice_contains":"Host","store_paused":true}}
{"id":17,"cmd":"wait","args":{"ms":300}}
{"id":18,"cmd":"quit"}
"@ | Set-Content -Path $p3B -Encoding ASCII

$instancesB = @()
$hostInst = Start-KrInstance "host" $hostB "scenarioB"
$instancesB += $hostInst
Start-Sleep -Milliseconds 700
$p2Inst = Start-KrInstance "p2" $p2B "scenarioB"
$instancesB += $p2Inst

# 等待 P2 先以 seat2 加入（connected_count=2），再启动 P3，保证席位确定
$p2JoinedDeadline = (Get-Date).AddSeconds(35)
while ((Get-Date) -lt $p2JoinedDeadline) {
    if (Test-Path $hostInst.Out) {
        $hostText = Get-Content -Raw $hostInst.Out -ErrorAction SilentlyContinue
        if ($hostText -and $hostText -match '"connected_count":2') { break }
    }
    Start-Sleep -Milliseconds 100
}
Start-Sleep -Milliseconds 150
$p3Inst = Start-KrInstance "p3" $p3B "scenarioB"
$instancesB += $p3Inst

# 等待 host 到达 hardkill_ready 屏障（说明 P2/P3 均已完成发现加入并到达屏障）
$barrierDeadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $barrierDeadline) {
    if (Test-Path $hostInst.Out) {
        $hostText = Get-Content -Raw $hostInst.Out -ErrorAction SilentlyContinue
        if ($hostText -and $hostText -match '"barrier":"hardkill_ready"') { break }
    }
    Start-Sleep -Milliseconds 100
}

# 真实硬杀 P2（进程树：cmd.exe -> lovec.exe），随后写标记文件触发 Host 窗口内漏怪
try {
    & taskkill.exe /F /T /PID $p2Inst.Process.Id *> $null
} catch {
    try { $p2Inst.Process.Kill() } catch {}
}
Start-Sleep -Milliseconds 80
[IO.File]::WriteAllText($marker, "killed")

$deadlineB = (Get-Date).AddSeconds(70)
while ($true) {
    $alive = @()
    foreach ($inst in @($hostInst, $p3Inst)) {
        $inst.Process.Refresh()
        if (-not $inst.Process.HasExited) { $alive += $inst }
    }
    if ($alive.Count -eq 0) { break }
    if ((Get-Date) -ge $deadlineB) { break }
    Start-Sleep -Milliseconds 150
}

foreach ($inst in @($hostInst, $p3Inst)) {
    $inst.Process.Refresh()
    if (-not $inst.Process.HasExited) {
        Write-Host "[FAIL] ScenarioB $($inst.Name) timed out" -ForegroundColor Red
        try { $inst.Process.Kill() } catch {}
        $allFailed = $true
        continue
    }
    $inst.Process.WaitForExit()
    $code = $inst.Process.ExitCode
    $text = ""
    if (Test-Path $inst.Out) { $text = Get-Content -Raw $inst.Out }
    $bad = ($code -ne 0) -or ($text -match '"ok":false')
    if ($inst.Name -eq "host" -and $text -notmatch '"window_leak_injected":true') {
        Write-Host "[FAIL] ScenarioB host missing window_leak_injected marker" -ForegroundColor Red
        $bad = $true
    }
    if ($bad) {
        Write-Host "[FAIL] ScenarioB $($inst.Name) exit=$code" -ForegroundColor Red
        Show-Failure $inst 25
        $allFailed = $true
    }
}

try { if (-not $p2Inst.Process.HasExited) { $p2Inst.Process.Kill() } } catch {}

Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue

if ($allFailed) {
    Write-Host "RESULT: FAIL (phase4 polish)" -ForegroundColor Red
    exit 1
}

Write-Host "[PASS] phase4 boss/special level sync + O-7 origin inherit + UDP discovery + real hardkill window reroute/clear + graceful leave" -ForegroundColor Green
Write-Host "RESULT: PASS" -ForegroundColor Green
exit 0
