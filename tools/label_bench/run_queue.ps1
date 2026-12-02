# Generic one-at-a-time job queue behind a free-RAM gate. Each job: "ocr:<engine>:<variant>" or "cut:<model>".
# A job whose output already exists is skipped. Waits up to 25 min per job for RAM >= 1500 MB.
param([string[]]$Jobs, [int]$Need = 1500)
$w = $PSScriptRoot
$py = Join-Path $w '.venv\Scripts\python.exe'
foreach ($j in $Jobs) {
    $p = $j.Split(':')
    if ($p[0] -eq 'ocr') { $done = Join-Path $w "raw\$($p[1])__$($p[2])__timing.json" }
    else { $done = Join-Path $w "out\timing_cutout_$($p[1]).json" }
    if (Test-Path $done) { Write-Output "skip $j (done)"; continue }
    & $py (Join-Path $w 'ramgate.py') $Need 25
    if ($LASTEXITCODE -ne 0) { Write-Output "SKIPPED (RAM): $j"; continue }
    Write-Output "=== $j"
    if ($p[0] -eq 'ocr') { & $py (Join-Path $w 'ocr_run.py') $p[1] $p[2] 2>&1 | Where-Object { $_ -notmatch '\bINFO\b' } }
    else { & $py (Join-Path $w 'cutout.py') $p[1] 2>&1 | Where-Object { $_ -notmatch 'Downloading|%\|' } }
}
Write-Output 'QUEUE DONE'
