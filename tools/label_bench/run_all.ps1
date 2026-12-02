# Runs the OCR jobs one at a time, each behind a free-RAM gate (>= 1500 MB). Skips jobs already done.
param([string[]]$Jobs = @('rapid_v6s:gray','rapid_v6s:up15','rapid_v6s:deskew','rapid_v6s:combo','rapid_v6m:raw','rapid_v5s:raw','rapid_v4:raw','rapid_v5m:raw'), [switch]$Force)
$w = $PSScriptRoot
$py = Join-Path $w '.venv\Scripts\python.exe'
foreach ($j in $Jobs) {
    $e, $v = $j.Split(':')
    $done = Join-Path $w "raw\${e}__${v}__timing.json"
    if ((Test-Path $done) -and -not $Force) { Write-Output "skip $j (done)"; continue }
    & $py (Join-Path $w 'ramgate.py') 1500 10
    if ($LASTEXITCODE -ne 0) { Write-Output "STOP: not enough RAM for $j"; break }
    Write-Output "=== $j"
    & $py (Join-Path $w 'ocr_run.py') $e $v 2>&1 | Where-Object { $_ -notmatch '\bINFO\b' }
}
Write-Output 'ALL DONE'
