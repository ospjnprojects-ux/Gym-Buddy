<#
.SYNOPSIS
  Benchmark a GymBuddy server binary with gb-loadtest on a THROWAWAY data folder and a spare port.
  Measures idle memory, then requests/s, latency percentiles and peak memory at several concurrency levels.

.EXAMPLE
  .\server-rs\tools\loadtest\run-bench.ps1 -Server .\server-rs\target\release\gymbuddy-server.exe
  .\server-rs\tools\loadtest\run-bench.ps1 -Server ... -Devices 50,200,1000 -Secs 20 -ThinkMs 0
  .\server-rs\tools\loadtest\run-bench.ps1 -Python     # the Python reference server instead (for comparison)
#>
param(
    [string]$Server = "",
    [switch]$Python,
    [int]$Port = 18800,
    [int[]]$Devices = @(50, 200, 1000),
    [int]$Secs = 20,
    [int]$ThinkMs = 0,
    [string]$LoadTest = ""
)
$ErrorActionPreference = "Stop"
if ($Port -eq 8000) { throw "port 8000 is the owner's live server" }
$repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..\..")).Path
$py = Join-Path $repo "server\.venv\Scripts\python.exe"
if (-not $LoadTest) { $LoadTest = Join-Path $repo "server-rs\target\release\gb-loadtest.exe" }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("gb_bench_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$data = Join-Path $tmp "data"
New-Item -ItemType Directory -Force $data | Out-Null
& $py (Join-Path $repo "tests\conformance\harness.py") prepare $data | Out-Null
$env:GYMBUDDY_DATA = $data; $env:GYMBUDDY_DB = Join-Path $data "gymbuddy.db"; $env:GYMBUDDY_PORT = "$Port"
$env:GYMBUDDY_HOST_IP = "192.0.2.10"; $env:GYMBUDDY_BACKUP_DELAY = "3600"
if ($Python) {
    $src = Join-Path $tmp "server"; New-Item -ItemType Directory $src | Out-Null
    Copy-Item (Join-Path $repo "server\*.py") $src; Copy-Item -Recurse (Join-Path $repo "server\data_assets") $src
    $proc = Start-Process $py -ArgumentList "-m uvicorn main:app --host 127.0.0.1 --port $Port --log-level warning" -WorkingDirectory $src -PassThru -WindowStyle Hidden
} else {
    $proc = Start-Process $Server -ArgumentList "--port $Port --data `"$data`"" -PassThru -WindowStyle Hidden
}
try {
    $ok = $false
    for ($i = 0; $i -lt 100; $i++) {
        try { Invoke-RestMethod "http://127.0.0.1:$Port/api/health" -TimeoutSec 2 | Out-Null; $ok = $true; break } catch { Start-Sleep -Milliseconds 300 }
    }
    if (-not $ok) { throw "server did not start" }
    Start-Sleep 2
    $p = Get-Process -Id $proc.Id
    $idle = [math]::Round($p.WorkingSet64 / 1MB, 1)
    Write-Output ("idle working set: {0} MB (private {1} MB)" -f $idle, [math]::Round($p.PrivateMemorySize64 / 1MB, 1))
    foreach ($n in $Devices) {
        $cpu0 = (Get-Process -Id $proc.Id).TotalProcessorTime.TotalSeconds
        $line = & $LoadTest --url "http://127.0.0.1:$Port" --devices $n --secs $Secs --think-ms $ThinkMs --prefix "b$n"
        $p = Get-Process -Id $proc.Id
        $cpu = [math]::Round($p.TotalProcessorTime.TotalSeconds - $cpu0, 1)
        Write-Output ("{0}  server: ws {1} MB, peak ws {2} MB, cpu {3} s" -f $line, [math]::Round($p.WorkingSet64 / 1MB, 1), [math]::Round($p.PeakWorkingSet64 / 1MB, 1), $cpu)
    }
    $dbmb = [math]::Round((Get-Item (Join-Path $data "gymbuddy.db")).Length / 1MB, 1)
    Write-Output "database after the run: $dbmb MB"
} finally {
    try {
        $tok = (Get-Content (Join-Path $data "admin_token") -Raw).Trim()
        Invoke-RestMethod -Method Post "http://127.0.0.1:$Port/admin/shutdown" -Headers @{"X-Admin-Token" = $tok} -TimeoutSec 3 | Out-Null
    } catch {}
    Start-Sleep 2
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force }
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
