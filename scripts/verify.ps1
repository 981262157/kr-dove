<#
.SYNOPSIS
    kr 项目自动化验证入口脚本（供开发自检与测试验收共用）
.PARAMETER Phase
    当前验证阶段（1~4），默认 1
.PARAMETER LoveExe
    可选：显式指定 love.exe 路径（也可通过环境变量 KR_LOVE_EXE 指定）
.PARAMETER Strict
    严格模式：缺少 luacheck 或 love.exe 时直接视为失败（退出码 1）
#>
param(
    [ValidateRange(1, 4)]
    [int]$Phase = 1,
    [string]$LoveExe = $env:KR_LOVE_EXE,
    [switch]$Strict
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

$failures = 0
$skipped = @()

function Write-Section($title) {
    Write-Host ""
    Write-Host "=== $title ===" -ForegroundColor Cyan
}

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

function Find-LuaCli {
    foreach ($name in @("luajit", "lua")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    return $null
}

# 1. 静态检查 (luacheck)
Write-Section "1. Lua Static Check (luacheck)"
$luacheck = Get-Command "luacheck" -ErrorAction SilentlyContinue
if ($luacheck) {
    if (Test-Path (Join-Path $RepoRoot "coop")) {
        & $luacheck.Source "coop" "tests"
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[FAIL] luacheck reported issues." -ForegroundColor Red
            $failures++
        } else {
            Write-Host "[PASS] luacheck clean." -ForegroundColor Green
        }
    } else {
        Write-Host "[SKIP] coop/ directory not created yet." -ForegroundColor Yellow
        $skipped += "luacheck(coop/ missing)"
    }
} else {
    Write-Host "[SKIP] luacheck not found in PATH." -ForegroundColor Yellow
    $skipped += "luacheck(not installed)"
    if ($Strict) { $failures++ }
}

# 2. 纯 Lua 单元测试
Write-Section "2. Pure Lua Unit Tests"
$luaCli = Find-LuaCli
$resolvedLove = Find-LoveExe $LoveExe
$runnerPath = Join-Path $RepoRoot "tests\unit\runner.lua"

if (Test-Path $runnerPath) {
    if ($luaCli) {
        & $luaCli $runnerPath
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[FAIL] Unit tests failed." -ForegroundColor Red
            $failures++
        } else {
            Write-Host "[PASS] Unit tests passed." -ForegroundColor Green
        }
    } elseif ($resolvedLove) {
        $consoleLove = Join-Path (Split-Path -Parent $resolvedLove) "lovec.exe"
        $unitLove = if (Test-Path $consoleLove) { $consoleLove } else { $resolvedLove }
        Write-Host "[INFO] Lua CLI not found; running tests/unit/runner.lua via LÖVE --unit-test." -ForegroundColor Yellow
        & $unitLove "." "--unit-test"
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[FAIL] Unit tests failed (LÖVE --unit-test)." -ForegroundColor Red
            $failures++
        } else {
            Write-Host "[PASS] Unit tests passed (LÖVE --unit-test)." -ForegroundColor Green
        }
    } else {
        Write-Host "[SKIP] Neither lua/luajit nor love.exe found." -ForegroundColor Yellow
        $skipped += "unit_tests(no lua runtime)"
        if ($Strict) { $failures++ }
    }
} else {
    Write-Host "[SKIP] tests/unit/runner.lua not found." -ForegroundColor Yellow
    $skipped += "unit_tests(runner missing)"
}

# 3. 无头多端联机回归测试 (LÖVE -test)
Write-Section "3. Headless Co-op Regression (Phase $Phase)"
$phaseScript = Get-ChildItem -Path (Join-Path $RepoRoot "tests\coop") -Filter "phase${Phase}_*.ps1" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $phaseScript) {
    Write-Host "[SKIP] No headless regression script yet for Phase $Phase (expected tests/coop/phase${Phase}_*.ps1)." -ForegroundColor Yellow
    $skipped += "coop_phase${Phase}(script not written)"
} elseif (-not $resolvedLove) {
    Write-Host "[SKIP] love.exe not found (set KR_LOVE_EXE or pass -LoveExe)." -ForegroundColor Yellow
    $skipped += "coop_phase${Phase}(love.exe missing)"
    if ($Strict) { $failures++ }
} elseif (-not (Test-Path (Join-Path $RepoRoot "main.lua"))) {
    Write-Host "[SKIP] KingdomRushDove main.lua not present in repo root yet." -ForegroundColor Yellow
    $skipped += "coop_phase${Phase}(main.lua missing)"
    if ($Strict) { $failures++ }
} else {
    & powershell -ExecutionPolicy Bypass -File $phaseScript.FullName -LoveExe $resolvedLove
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] Phase $Phase headless co-op test failed." -ForegroundColor Red
        $failures++
    } else {
        Write-Host "[PASS] Phase $Phase headless co-op test passed." -ForegroundColor Green
    }
}

# 4. 汇总结果
Write-Section "Summary"
if ($skipped.Count -gt 0) {
    Write-Host ("Skipped: " + ($skipped -join ", ")) -ForegroundColor Yellow
}
if ($failures -gt 0) {
    Write-Host "RESULT: FAIL ($failures failure(s))" -ForegroundColor Red
    exit 1
} else {
    Write-Host "RESULT: PASS" -ForegroundColor Green
    exit 0
}
