<#
.SYNOPSIS
    Phase 2 三端无头回归：主从出怪、三级残血漏怪接力、终点禁加钱、全局胜负与 P3 扣血判负。
    使用多起点且有路径拼接的地图 kr1 第 7 关（5 条路径，2->4 / 3->5 连接）。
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

$port = Get-Random -Minimum 23000 -Maximum 45000
$workDir = Join-Path $env:TEMP ("kr_phase2_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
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

$hostScript = Join-Path $workDir "host.jsonl"
$p2Script = Join-Path $workDir "p2.jsonl"
$p3Script = Join-Path $workDir "p3.jsonl"

$hostBody = @"
{"id":1,"cmd":"coop_host","args":{"port":$port,"nickname":"P1-Host","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":7,"level_mode":1,"level_difficulty":2}}}
{"id":2,"cmd":"coop_wait","args":{"connected_count":3,"timeout_ms":15000}}
{"id":3,"cmd":"coop_start","args":{}}
{"id":4,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":5,"cmd":"coop_test_quiet","args":{}}
{"id":6,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":1,"hero_count":3,"config_applied":true,"config":{"gen_id":"kr1","level_idx":7}}}
{"id":7,"cmd":"coop_test_send_wave","args":{}}
{"id":7.1,"cmd":"tick","args":{"n":1}}
{"id":7.2,"cmd":"coop_test_dismiss_ui","args":{}}
{"id":8,"cmd":"tick","args":{"n":300}}
{"id":8.1,"cmd":"coop_wait","args":{"wave_group_number":1,"timeout_ms":20000}}
{"id":9,"cmd":"coop_expect","args":{"enemy_min":1}}
{"id":9.5,"cmd":"coop_test_barrier","args":{"name":"o3_done","timeout_ms":30000}}
{"id":10,"cmd":"coop_test_stop_waves","args":{}}
{"id":11,"cmd":"coop_test_clear_enemies","args":{}}
{"id":12,"cmd":"tick","args":{"n":3}}
{"id":13,"cmd":"coop_expect","args":{"enemy_count_zero":true}}
{"id":13.1,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":4,"spi":1,"hp":1,"hp_max":50}}
{"id":13.2,"cmd":"tick","args":{"n":2}}
{"id":13.3,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","pi":4,"spi":1,"origin_pi":2,"origin_spi":1}}
{"id":13.4,"cmd":"coop_test_clear_enemies","args":{}}
{"id":13.5,"cmd":"tick","args":{"n":3}}
{"id":13.6,"cmd":"coop_expect","args":{"enemy_count_zero":true}}
{"id":14,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":2,"hp":1,"hp_max":50}}
{"id":15,"cmd":"tick","args":{"n":2}}
{"id":16,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":2,"origin_pi":1,"origin_spi":2,"patched":true}}
{"id":17,"cmd":"coop_test_move_enemies_to_goal","args":{}}
{"id":18,"cmd":"tick","args":{"n":3}}
{"id":19,"cmd":"coop_wait","args":{"in_flight_count":0,"timeout_ms":10000}}
{"id":20,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":15000}}
{"id":21,"cmd":"coop_expect","args":{"lives":19,"gold":700,"enemy_count_zero":true,"in_flight_count":0}}
{"id":22,"cmd":"coop_test_victory_gate","args":{}}
{"id":23,"cmd":"coop_expect","args":{"victory":true,"state":"IN_GAME"}}
{"id":24,"cmd":"wait","args":{"ms":1200}}
{"id":25,"cmd":"coop_test_reset_outcome","args":{"reset_waves":true,"lives":19}}
{"id":26,"cmd":"coop_test_set_lives","args":{"n":1}}
{"id":27,"cmd":"wait","args":{"ms":1200}}
{"id":28,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":3,"hp":1,"hp_max":50}}
{"id":29,"cmd":"tick","args":{"n":2}}
{"id":30,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":3,"origin_pi":1,"origin_spi":3,"patched":true}}
{"id":31,"cmd":"coop_test_move_enemies_to_goal","args":{}}
{"id":32,"cmd":"tick","args":{"n":3}}
{"id":33,"cmd":"coop_wait","args":{"in_flight_count":0,"timeout_ms":10000}}
{"id":34,"cmd":"coop_wait","args":{"lives":0,"timeout_ms":15000}}
{"id":35,"cmd":"coop_wait","args":{"victory":false,"timeout_ms":15000}}
{"id":36,"cmd":"coop_expect","args":{"lives":0,"gold":700,"victory":false,"enemy_count_zero":true,"state":"IN_GAME"}}
{"id":37,"cmd":"wait","args":{"ms":800}}
{"id":38,"cmd":"coop_test_reset_outcome","args":{"reset_waves":true,"lives":20}}
{"id":39,"cmd":"coop_test_set_lives","args":{"n":20}}
{"id":40,"cmd":"coop_test_barrier","args":{"name":"race_ready","timeout_ms":20000}}
{"id":41,"cmd":"coop_test_disconnect_race","args":{"seat_id":2,"template":"enemy_bandit","pi":1,"spi":2,"hp":1,"hp_max":50,"origin_pi":1,"origin_spi":2}}
{"id":42,"cmd":"coop_wait","args":{"in_flight_count":0,"timeout_ms":10000}}
{"id":43,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":15000}}
{"id":44,"cmd":"coop_expect","args":{"lives":19,"enemy_count_zero":true,"in_flight_count":0}}
{"id":45,"cmd":"wait","args":{"ms":800}}
{"id":46,"cmd":"quit"}
"@
$hostBody | Set-Content -Path $hostScript -Encoding ASCII

function New-ClientScript([string]$name, [string]$hero, [int]$seat) {
    if ($seat -eq 2) {
        $raceTail = '{"id":27,"cmd":"wait","args":{"ms":6000}}' + "`n" + '{"id":28,"cmd":"quit"}'
    } else {
        $raceTail = @'
{"id":27,"cmd":"coop_wait_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"origin_pi":1,"origin_spi":2,"timeout_ms":20000}}
{"id":28,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":2,"origin_pi":1,"origin_spi":2,"patched":true}}
{"id":29,"cmd":"coop_test_move_enemies_to_goal","args":{}}
{"id":30,"cmd":"tick","args":{"n":3}}
{"id":31,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":15000}}
{"id":32,"cmd":"coop_expect","args":{"lives":19,"enemy_count_zero":true}}
{"id":33,"cmd":"wait","args":{"ms":800}}
{"id":34,"cmd":"quit"}
'@
    }

    $body = @"
{"id":1,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$port,"nickname":"$name","hero":"$hero"}}
{"id":2,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":3,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":4,"cmd":"coop_test_quiet","args":{}}
{"id":5,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":$seat,"config_applied":true,"config":{"gen_id":"kr1","level_idx":7}}}
{"id":6,"cmd":"tick","args":{"n":300}}
{"id":6.1,"cmd":"coop_wait","args":{"wave_group_number":1,"timeout_ms":20000}}
{"id":7,"cmd":"coop_expect","args":{"enemy_count_zero":true}}
{"id":7.5,"cmd":"coop_test_barrier","args":{"name":"o3_done","timeout_ms":30000}}
{"id":8,"cmd":"coop_wait_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"origin_pi":1,"origin_spi":2,"timeout_ms":20000}}
{"id":9,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":2,"origin_pi":1,"origin_spi":2,"patched":true}}
{"id":10,"cmd":"coop_expect","args":{"lives":20,"gold":700}}
{"id":11,"cmd":"coop_test_move_enemies_to_goal","args":{}}
{"id":12,"cmd":"tick","args":{"n":3}}
{"id":13,"cmd":"coop_wait","args":{"lives":19,"timeout_ms":15000}}
{"id":14,"cmd":"coop_expect","args":{"lives":19,"gold":700,"enemy_count_zero":true}}
{"id":15,"cmd":"coop_wait","args":{"victory":true,"timeout_ms":15000}}
{"id":16,"cmd":"coop_expect","args":{"victory":true}}
{"id":17,"cmd":"coop_test_reset_outcome","args":{}}
{"id":18,"cmd":"coop_wait","args":{"lives":1,"timeout_ms":15000}}
{"id":19,"cmd":"coop_wait_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"origin_pi":1,"origin_spi":3,"timeout_ms":20000}}
{"id":20,"cmd":"coop_expect_enemy","args":{"template":"enemy_bandit","hp":1,"hp_max":50,"pi":1,"spi":3,"origin_pi":1,"origin_spi":3,"patched":true}}
{"id":21,"cmd":"coop_test_move_enemies_to_goal","args":{}}
{"id":22,"cmd":"tick","args":{"n":3}}
{"id":23,"cmd":"coop_wait","args":{"victory":false,"timeout_ms":15000}}
{"id":24,"cmd":"coop_expect","args":{"lives":0,"gold":700,"victory":false,"enemy_count_zero":true}}
{"id":25,"cmd":"coop_wait","args":{"lives":20,"timeout_ms":15000}}
{"id":25.1,"cmd":"coop_test_reset_outcome","args":{"lives":20}}
{"id":26,"cmd":"coop_test_barrier","args":{"name":"race_ready","timeout_ms":20000}}
$raceTail
"@
    return $body
}

(New-ClientScript "P2" "hero_alleria" 2) | Set-Content -Path $p2Script -Encoding ASCII
(New-ClientScript "P3" "hero_malik" 3) | Set-Content -Path $p3Script -Encoding ASCII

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

$deadline = (Get-Date).AddSeconds(120)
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
    if ($inst.Name -eq "host" -and $text -notmatch '"in_flight_blocked":true') {
        Write-Host "[FAIL] $($inst.Name) missing victory in-flight guard result" -ForegroundColor Red
        $instFailed = $true
    }
    if ($inst.Name -eq "host" -and $text -notmatch '"race_injected":true') {
        Write-Host "[FAIL] $($inst.Name) missing disconnect-race in-flight result" -ForegroundColor Red
        $instFailed = $true
    }
    if ($text -notmatch '"state":"IN_GAME"') {
        Write-Host "[FAIL] $($inst.Name) did not reach IN_GAME" -ForegroundColor Red
        $instFailed = $true
    }

    if ($instFailed) {
        $failed = $true
        if ($text) {
            Write-Host "---- $($inst.Name) output tail ----" -ForegroundColor DarkYellow
            ($text -split "`n" | Select-Object -Last 16) | ForEach-Object { Write-Host $_ }
        }
    }
}

Remove-Item -Recurse -Force $workDir -ErrorAction SilentlyContinue

if ($failed) {
    Write-Host "RESULT: FAIL (phase2 co-op relay)" -ForegroundColor Red
    exit 1
}

Write-Host "[PASS] phase2 multi-path spawn / 1HP relay / no goal gold / in-flight victory guard / P3 lives defeat" -ForegroundColor Green
Write-Host "RESULT: PASS" -ForegroundColor Green
exit 0
