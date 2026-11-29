# v0.6.4 IPC/启动基准（Windows）——headless 基准 + GUI bench 探针 + bench-gate 门禁。
# 与 scripts/linux/dev-bench.sh 同一套数据源与阈值（perf/gate.json）。
#
# 用法：powershell -ExecutionPolicy Bypass -File scripts\dev-bench.ps1 [-SkipGui]
param(
    [switch]$SkipGui
)
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")

$probe = ".zilt-probe"
New-Item -ItemType Directory -Force -Path $probe | Out-Null
$result = Join-Path $probe "bench-result.json"

Write-Host "== build (ReleaseSafe, cached after first run) =="
$t0 = Get-Date
zig build -Doptimize=ReleaseSafe
if ($LASTEXITCODE -ne 0) { throw "zig build failed" }
$buildSeconds = [math]::Round(((Get-Date) - $t0).TotalSeconds, 2)
Write-Host "build_seconds=$buildSeconds"

Write-Host "== headless bench =="
Remove-Item zilt.log -ErrorAction SilentlyContinue
python scripts/bench_headless.py --exe .\zig-out\bin\zilt-app.exe --out (Join-Path $probe "bench-headless.json")
if ($LASTEXITCODE -ne 0) { throw "headless bench failed" }

if (-not $SkipGui) {
    Write-Host "== gui bench probe (ZILT_BENCH=1) =="
    # GUI 子系统 exe：Start-Process -Wait 取退出码（CI 45025651776 的既有结论）。
    # ZILT_SMOKE_TEST_MS 作为安全网（bench 套件跑完会自行 quit）。
    Remove-Item zilt.log -ErrorAction SilentlyContinue
    $env:ZILT_BENCH = "1"
    $env:ZILT_SMOKE_TEST_MS = "90000"
    $p = Start-Process -FilePath ".\zig-out\bin\zilt-app.exe" -PassThru -NoNewWindow
    if (-not $p.WaitForExit(120000)) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        Write-Warning "gui bench TIMEOUT (>120s)"
    }
    Remove-Item Env:ZILT_BENCH -ErrorAction SilentlyContinue
    Remove-Item Env:ZILT_SMOKE_TEST_MS -ErrorAction SilentlyContinue
}

Write-Host "== gate =="
$gateArgs = @("scripts/bench-gate.mjs", "--headless", (Join-Path $probe "bench-headless.json"), "--out", $result)
$hasGuiBench = (Test-Path zilt.log) -and (Select-String -Path zilt.log -Pattern "\[frontend\] \[bench\]" -Quiet)
if ($hasGuiBench) { $gateArgs += @("--log", "zilt.log") }
node @gateArgs
if ($LASTEXITCODE -ne 0) { throw "bench gate violated (see above)" }

Write-Host "== summary =="
Get-Content (Join-Path $probe "bench-headless.json")
if ($hasGuiBench) { Select-String -Path zilt.log -Pattern "\[frontend\] \[bench\]" | Select-Object -Last 3 }
Write-Host "bench result: $result"
