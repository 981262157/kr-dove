<#
.SYNOPSIS
    Phase 3 三端无头回归：动态分红比例/击杀赏金批次拆分/100G 零手续费互转与幂等/提前召波奖励同步；
    按需只读观战（15~20Hz LZ4 压缩 Channel 1 推流、队友摘要与危机提示、只读输入锁、后台仿真推进）。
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
$workDir = Join-Path $env:TEMP ("kr_phase3_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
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
{"id":1,"cmd":"coop_host","args":{"port":$port,"nickname":"P1-Host","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":7,"level_mode":1,"level_difficulty":2,"initial_killer_ratio":0.6}}}
{"id":2,"cmd":"coop_wait","args":{"connected_count":3,"timeout_ms":15000}}
{"id":3,"cmd":"coop_start","args":{}}
{"id":4,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":5,"cmd":"coop_test_quiet","args":{}}
{"id":5.1,"cmd":"tick","args":{"n":2}}
{"id":5.2,"cmd":"coop_test_dismiss_ui","args":{}}
{"id":5.3,"cmd":"tick","args":{"n":1}}
{"id":6,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":1,"config_applied":true,"killer_ratio":0.6,"ratio_seq":0,"gold":700,"lives":20,"config":{"gen_id":"kr1","level_idx":7}}}
{"id":7,"cmd":"coop_test_barrier","args":{"name":"phase_init","timeout_ms":30000}}
{"id":8,"cmd":"coop_expect","args":{"ui_has_button":"ratio_minus","ui_button_enabled":"ratio_minus","ui_has_button":"view_1","ui_button_enabled":"transfer_2"}}
{"id":9,"cmd":"coop_set_ratio","args":{"x":0.5}}
{"id":10,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":1,"toast_contains":"50%"}}
{"id":11,"cmd":"coop_test_barrier","args":{"name":"ratio_synced","timeout_ms":30000}}
{"id":12,"cmd":"coop_test_barrier","args":{"name":"ratio_checks_done","timeout_ms":30000}}
{"id":13,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":1}}
{"id":14,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":2,"hp":50,"hp_max":50,"frozen":true}}
{"id":15,"cmd":"tick","args":{"n":2}}
{"id":16,"cmd":"coop_kill_enemies","args":{"template":"enemy_bandit"}}
{"id":17,"cmd":"tick","args":{"n":3}}
{"id":18,"cmd":"coop_expect","args":{"gold":704}}
{"id":19,"cmd":"coop_test_barrier","args":{"name":"bounty1_verified","timeout_ms":30000}}
{"id":20,"cmd":"coop_wait","args":{"gold":706,"timeout_ms":15000}}
{"id":21,"cmd":"coop_expect","args":{"gold":706}}
{"id":22,"cmd":"coop_test_barrier","args":{"name":"bounty2_verified","timeout_ms":30000}}
{"id":23,"cmd":"coop_set_ratio","args":{"x":0.25}}
{"id":24,"cmd":"coop_expect","args":{"killer_ratio":0.25,"ratio_seq":2,"toast_contains":"25%"}}
{"id":25,"cmd":"coop_test_barrier","args":{"name":"ratio2_synced","timeout_ms":30000}}
{"id":26,"cmd":"coop_test_barrier","args":{"name":"ratio2_checks_done","timeout_ms":30000}}
{"id":27,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":1,"hp":50,"hp_max":50,"frozen":true}}
{"id":28,"cmd":"tick","args":{"n":2}}
{"id":29,"cmd":"coop_kill_enemies","args":{"template":"enemy_bandit"}}
{"id":30,"cmd":"tick","args":{"n":3}}
{"id":31,"cmd":"coop_expect","args":{"gold":708}}
{"id":32,"cmd":"coop_test_barrier","args":{"name":"bounty3_verified","timeout_ms":30000}}
{"id":33,"cmd":"set_gold","args":{"n":250}}
{"id":34,"cmd":"coop_test_barrier","args":{"name":"transfer_ready","timeout_ms":30000}}
{"id":35,"cmd":"wait","args":{"ms":400}}
{"id":36,"cmd":"coop_ui_click","args":{"name":"transfer_2"}}
{"id":37,"cmd":"tick","args":{"n":2}}
{"id":38,"cmd":"coop_expect","args":{"gold":150,"ui_button_enabled":"transfer_2"}}
{"id":39,"cmd":"coop_test_barrier","args":{"name":"transfer1_verified","timeout_ms":30000}}
{"id":40,"cmd":"wait","args":{"ms":400}}
{"id":41,"cmd":"coop_test_transfer_spam","args":{"target":2}}
{"id":42,"cmd":"coop_expect","args":{"gold":50,"ui_button_disabled":"transfer_2"}}
{"id":43,"cmd":"coop_test_barrier","args":{"name":"transfer2_verified","timeout_ms":30000}}
{"id":44,"cmd":"coop_test_duplicate_credit","args":{"target_seat":2,"tx_id":"dup:phase3","amount":100}}
{"id":45,"cmd":"tick","args":{"n":2}}
{"id":46,"cmd":"coop_test_barrier","args":{"name":"dup_verified","timeout_ms":30000}}
{"id":47,"cmd":"set_gold","args":{"n":1000}}
{"id":48,"cmd":"coop_test_seed_miners","args":{"gold_ts":100,"gold_rush_acum":0}}
{"id":49,"cmd":"coop_test_barrier","args":{"name":"reward_ready","timeout_ms":30000}}
{"id":50,"cmd":"coop_set_ratio","args":{"x":0.5}}
{"id":51,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":3}}
{"id":52,"cmd":"coop_test_barrier","args":{"name":"reward_ratio_synced","timeout_ms":30000}}
{"id":53,"cmd":"coop_test_barrier","args":{"name":"reward_ratio_checks_done","timeout_ms":30000}}
{"id":54,"cmd":"coop_test_early_wave_reward","args":{"remaining_secs":10}}
{"id":55,"cmd":"coop_expect","args":{"gold":1006,"miners_gold_ts":90,"miners_rush_acum":10,"toast_contains":"Early wave reward"}}
{"id":56,"cmd":"coop_test_barrier","args":{"name":"reward_verified","timeout_ms":30000}}
{"id":57,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":1,"ni":290,"hp":500,"hp_max":500,"frozen":true}}
{"id":58,"cmd":"tick","args":{"n":2}}
{"id":59,"cmd":"tick","args":{"n":90}}
{"id":60,"cmd":"coop_expect","args":{"peer_danger_seat":1,"peer_seat":1,"peer_enemy_min":1}}
{"id":61,"cmd":"coop_test_barrier","args":{"name":"summary_ready","timeout_ms":30000}}
{"id":62,"cmd":"coop_wait","args":{"spectate_subscriber_count":1,"timeout_ms":20000}}
{"id":63,"cmd":"coop_test_spectate_stream_check","args":{"seconds":1}}
{"id":64,"cmd":"coop_expect","args":{"spectate_subscriber_count":1}}
{"id":65,"cmd":"coop_test_barrier","args":{"name":"spectate_verified","timeout_ms":30000}}
{"id":66,"cmd":"coop_wait","args":{"spectate_subscriber_count":0,"timeout_ms":15000}}
{"id":67,"cmd":"coop_test_barrier","args":{"name":"spectate_off","timeout_ms":30000}}
{"id":68,"cmd":"coop_expect","args":{"spectate_target":0,"spectate_subscriber_count":0}}
{"id":69,"cmd":"wait","args":{"ms":800}}
{"id":70,"cmd":"quit"}
"@
$hostBody | Set-Content -Path $hostScript -Encoding ASCII

function New-ClientScript([string]$name, [string]$hero, [int]$seat) {
    $selfButton = "view_$seat"
    $afterBounty1 = if ($seat -eq 2) { @'
{"id":14.1,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":1,"hp":50,"hp_max":50,"frozen":true}}
{"id":14.2,"cmd":"tick","args":{"n":2}}
{"id":14.3,"cmd":"coop_kill_enemies","args":{"template":"enemy_bandit"}}
{"id":14.4,"cmd":"tick","args":{"n":3}}
'@ } else { "" }
    $p2or3 = if ($seat -eq 2) { @'
{"id":21,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":1,"ni":5,"hp":50,"hp_max":50,"frozen":true}}
{"id":22,"cmd":"tick","args":{"n":2}}
'@ } else { "" }
    $bounty2Gold = if ($seat -eq 2) { 706 } else { 704 }
    $bounty3Gold = if ($seat -eq 2) { 709 } else { 707 }
    $spectateTarget = if ($seat -eq 2) { 1 } else { 2 }
    $framesNeed = if ($seat -eq 2) { 10 } else { 5 }
    $afterSummary = if ($seat -eq 2) { @'
{"id":38,"cmd":"coop_test_spawn_enemy","args":{"template":"enemy_bandit","pi":1,"spi":1,"ni":5,"hp":50,"hp_max":50,"frozen":true}}
{"id":39,"cmd":"tick","args":{"n":2}}
{"id":40,"cmd":"coop_ui_click","args":{"name":"view_1"}}
{"id":41,"cmd":"coop_expect","args":{"spectate_target":1}}
{"id":42,"cmd":"coop_test_readonly_attempt","args":{}}
{"id":43,"cmd":"coop_test_spectate_advance","args":{"ticks":60}}
{"id":44,"cmd":"coop_wait","args":{"spectate_frames_received":10,"timeout_ms":20000}}
{"id":45,"cmd":"coop_expect","args":{"spectate_target":1,"spectate_frames_received":10,"spectate_remote_target":1,"spectate_remote_frames_min":1,"spectate_last_channel":1,"spectate_compressed_lt_raw":true,"spectate_has_hp_ratio":true}}
{"id":45.1,"cmd":"coop_test_spectate_render_checks","args":{}}
{"id":46,"cmd":"coop_wait","args":{"spectate_subscriber_count":1,"timeout_ms":15000}}
{"id":47,"cmd":"coop_test_barrier","args":{"name":"spectate_verified","timeout_ms":30000}}
{"id":48,"cmd":"coop_ui_click","args":{"name":"view_2"}}
{"id":49,"cmd":"coop_expect","args":{"spectate_target":0}}
{"id":50,"cmd":"coop_test_barrier","args":{"name":"spectate_off","timeout_ms":30000}}
{"id":51,"cmd":"wait","args":{"ms":600}}
{"id":52,"cmd":"quit"}
'@ } else { @'
{"id":38,"cmd":"coop_ui_click","args":{"name":"view_2"}}
{"id":39,"cmd":"coop_expect","args":{"spectate_target":2}}
{"id":40,"cmd":"coop_test_readonly_attempt","args":{}}
{"id":41,"cmd":"coop_test_spectate_advance","args":{"ticks":60}}
{"id":42,"cmd":"coop_wait","args":{"spectate_frames_received":5,"timeout_ms":20000}}
{"id":43,"cmd":"coop_expect","args":{"spectate_target":2,"spectate_frames_received":5,"spectate_remote_target":2,"spectate_remote_frames_min":1,"spectate_last_channel":1,"spectate_compressed_lt_raw":true,"spectate_has_hp_ratio":true}}
{"id":43.1,"cmd":"coop_test_spectate_render_checks","args":{}}
{"id":44,"cmd":"coop_test_barrier","args":{"name":"spectate_verified","timeout_ms":30000}}
{"id":45,"cmd":"coop_ui_click","args":{"name":"view_3"}}
{"id":46,"cmd":"coop_expect","args":{"spectate_target":0}}
{"id":47,"cmd":"coop_test_barrier","args":{"name":"spectate_off","timeout_ms":30000}}
{"id":48,"cmd":"wait","args":{"ms":600}}
{"id":49,"cmd":"quit"}
'@ }
    $body = @"
{"id":1,"cmd":"coop_join","args":{"host":"127.0.0.1","port":$port,"nickname":"$name","hero":"$hero"}}
{"id":2,"cmd":"coop_wait","args":{"state":"LOADING","timeout_ms":30000}}
{"id":3,"cmd":"coop_wait","args":{"in_game":true,"timeout_ms":60000}}
{"id":4,"cmd":"coop_test_quiet","args":{}}
{"id":5,"cmd":"coop_expect","args":{"state":"IN_GAME","seat_id":$seat,"config_applied":true,"killer_ratio":0.6,"ratio_seq":0,"gold":700,"lives":20,"config":{"gen_id":"kr1","level_idx":7}}}
{"id":6,"cmd":"coop_test_barrier","args":{"name":"phase_init","timeout_ms":30000}}
{"id":7,"cmd":"coop_expect","args":{"ui_no_button":"ratio_minus","ui_has_button":"view_1","ui_has_button":"transfer_1"}}
{"id":8,"cmd":"coop_test_barrier","args":{"name":"ratio_synced","timeout_ms":30000}}
{"id":9,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":1,"toast_contains":"50%"}}
{"id":10,"cmd":"coop_assert_ratio_denied","args":{"x":0.9}}
{"id":11,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":1}}
{"id":12,"cmd":"coop_test_barrier","args":{"name":"ratio_checks_done","timeout_ms":30000}}
{"id":13,"cmd":"coop_wait","args":{"gold":702,"timeout_ms":15000}}
{"id":13.1,"cmd":"coop_expect","args":{"gold":702}}
{"id":14,"cmd":"coop_test_barrier","args":{"name":"bounty1_verified","timeout_ms":30000}}
$afterBounty1
{"id":15,"cmd":"coop_wait","args":{"gold":$bounty2Gold,"timeout_ms":15000}}
{"id":16,"cmd":"coop_expect","args":{"gold":$bounty2Gold}}
{"id":17,"cmd":"coop_test_barrier","args":{"name":"bounty2_verified","timeout_ms":30000}}
$p2or3
{"id":23,"cmd":"coop_test_barrier","args":{"name":"ratio2_synced","timeout_ms":30000}}
{"id":24,"cmd":"coop_expect","args":{"killer_ratio":0.25,"ratio_seq":2}}
{"id":25,"cmd":"coop_test_barrier","args":{"name":"ratio2_checks_done","timeout_ms":30000}}
{"id":26,"cmd":"coop_wait","args":{"gold":$bounty3Gold,"timeout_ms":15000}}
{"id":27,"cmd":"coop_expect","args":{"gold":$bounty3Gold}}
{"id":28,"cmd":"coop_test_barrier","args":{"name":"bounty3_verified","timeout_ms":30000}}
{"id":29,"cmd":"set_gold","args":{"n":50}}
{"id":30,"cmd":"coop_test_barrier","args":{"name":"transfer_ready","timeout_ms":30000}}
{"id":31,"cmd":"coop_wait","args":{"gold":150,"timeout_ms":15000}}
{"id":32,"cmd":"coop_expect","args":{"gold":150,"toast_contains":"Received +100G"}}
{"id":33,"cmd":"coop_test_barrier","args":{"name":"transfer1_verified","timeout_ms":30000}}
{"id":34,"cmd":"coop_wait","args":{"gold":250,"timeout_ms":15000}}
{"id":35,"cmd":"coop_expect","args":{"gold":250,"toast_contains":"Received +100G"}}
{"id":36,"cmd":"coop_test_barrier","args":{"name":"transfer2_verified","timeout_ms":30000}}
{"id":37,"cmd":"coop_wait","args":{"gold":350,"timeout_ms":15000}}
{"id":38,"cmd":"wait","args":{"ms":500}}
{"id":39,"cmd":"coop_expect","args":{"gold":350}}
{"id":40,"cmd":"coop_test_barrier","args":{"name":"dup_verified","timeout_ms":30000}}
{"id":41,"cmd":"set_gold","args":{"n":1000}}
{"id":42,"cmd":"coop_test_seed_miners","args":{"gold_ts":100,"gold_rush_acum":0}}
{"id":43,"cmd":"coop_test_barrier","args":{"name":"reward_ready","timeout_ms":30000}}
{"id":44,"cmd":"coop_test_barrier","args":{"name":"reward_ratio_synced","timeout_ms":30000}}
{"id":45,"cmd":"coop_expect","args":{"killer_ratio":0.5,"ratio_seq":3}}
{"id":46,"cmd":"coop_test_barrier","args":{"name":"reward_ratio_checks_done","timeout_ms":30000}}
{"id":47,"cmd":"coop_wait","args":{"gold":1002,"timeout_ms":15000}}
{"id":48,"cmd":"coop_expect","args":{"gold":1002,"miners_gold_ts":90,"miners_rush_acum":10,"toast_contains":"Early wave reward"}}
{"id":49,"cmd":"coop_test_barrier","args":{"name":"reward_verified","timeout_ms":30000}}
{"id":50,"cmd":"coop_wait","args":{"peer_danger_seat":1,"peer_seat":1,"peer_enemy_min":1,"timeout_ms":20000}}
{"id":51,"cmd":"coop_expect","args":{"peer_danger_seat":1,"peer_seat":1,"peer_enemy_min":1}}
{"id":52,"cmd":"coop_test_barrier","args":{"name":"summary_ready","timeout_ms":30000}}
$afterSummary
"@
    return $body
}

# P3 needs different gold values for bounty/transfer phases; generate separately by patching seat-specific numbers
function New-ClientScriptForSeat([string]$name, [string]$hero, [int]$seat) {
    $text = New-ClientScript $name $hero $seat
    if ($seat -eq 3) {
        $text = $text.Replace('"gold":709', '"gold":707').Replace('"gold":707,"timeout_ms":15000', '"gold":707,"timeout_ms":15000')
        # P3 is ally in both kill phases; transfer receives nothing: override transfer gold waits
        $text = $text.Replace('{"id":29,"cmd":"set_gold","args":{"n":50}}', '{"id":29,"cmd":"set_gold","args":{"n":0}}')
        $text = $text.Replace('{"id":31,"cmd":"coop_wait","args":{"gold":150,"timeout_ms":15000}}', '{"id":31,"cmd":"wait","args":{"ms":300}}')
        $text = $text.Replace('{"id":32,"cmd":"coop_expect","args":{"gold":150,"toast_contains":"Received +100G"}}', '{"id":32,"cmd":"coop_expect","args":{"gold":0}}')
        $text = $text.Replace('{"id":34,"cmd":"coop_wait","args":{"gold":250,"timeout_ms":15000}}', '{"id":34,"cmd":"wait","args":{"ms":700}}')
        $text = $text.Replace('{"id":35,"cmd":"coop_expect","args":{"gold":250,"toast_contains":"Received +100G"}}', '{"id":35,"cmd":"coop_expect","args":{"gold":0}}')
        $text = $text.Replace('{"id":37,"cmd":"coop_wait","args":{"gold":350,"timeout_ms":15000}}', '{"id":37,"cmd":"wait","args":{"ms":500}}')
        $text = $text.Replace('{"id":39,"cmd":"coop_expect","args":{"gold":350}}', '{"id":39,"cmd":"coop_expect","args":{"gold":0}}')
    }
    return $text
}

(New-ClientScriptForSeat "P2" "hero_alleria" 2) | Set-Content -Path $p2Script -Encoding ASCII
(New-ClientScriptForSeat "P3" "hero_malik" 3) | Set-Content -Path $p3Script -Encoding ASCII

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

$deadline = (Get-Date).AddSeconds(150)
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
    if ($text -notmatch '"state":"IN_GAME"') {
        Write-Host "[FAIL] $($inst.Name) did not reach IN_GAME" -ForegroundColor Red
        $instFailed = $true
    }
    if ($inst.Name -eq "host" -and $text -notmatch '"stream_rate"') {
        Write-Host "[FAIL] host missing spectate stream_rate result" -ForegroundColor Red
        $instFailed = $true
    }
    if ($inst.Name -in @("p2", "p3")) {
        if ($text -notmatch '"readonly_blocked":true') {
            Write-Host "[FAIL] $($inst.Name) missing readonly_blocked result" -ForegroundColor Red
            $instFailed = $true
        }
        if ($text -notmatch '"layering_verified":true' -or $text -notmatch '"bar_params_ok":true') {
            Write-Host "[FAIL] $($inst.Name) missing spectate render checks result" -ForegroundColor Red
            $instFailed = $true
        }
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
    Write-Host "RESULT: FAIL (phase3 economy/spectate)" -ForegroundColor Red
    exit 1
}

Write-Host "[PASS] phase3 economy ratio/bounty batch/transfer/wave reward + spectate summary/stream/read-only/background-sim" -ForegroundColor Green
Write-Host "RESULT: PASS" -ForegroundColor Green
exit 0
