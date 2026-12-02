# GymBuddy Setup: venv + server deps + flutter pub get (safe to re-run)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$serverPath = Join-Path $repoRoot "server"
$venv = Join-Path $serverPath ".venv"
$py = Join-Path $venv "Scripts\python.exe"

if (-not (Test-Path $py)) {
    Write-Host "Creating Python venv..." -ForegroundColor Cyan
    & python -m venv $venv
    if ($LASTEXITCODE -ne 0) { Write-Error "venv creation failed (is Python 3.11 on PATH?)"; exit 1 }
}
Write-Host "Installing server dependencies..." -ForegroundColor Cyan
& $py -m pip install --quiet --upgrade pip
& $py -m pip install --quiet -r (Join-Path $serverPath "requirements.txt")
if ($LASTEXITCODE -ne 0) { Write-Error "pip install failed"; exit 1 }

Write-Host "Getting Flutter packages..." -ForegroundColor Cyan
Push-Location (Join-Path $repoRoot "app")
try { & flutter pub get; if ($LASTEXITCODE -ne 0) { Write-Error "flutter pub get failed"; exit 1 } } finally { Pop-Location }

$desktopPath = Join-Path $repoRoot "desktop"
if (Test-Path $desktopPath) {
    Write-Host "Getting Flutter packages in desktop..." -ForegroundColor Cyan
    Push-Location $desktopPath
    try { & flutter pub get; if ($LASTEXITCODE -ne 0) { Write-Error "flutter pub get failed"; exit 1 } } finally { Pop-Location }
}

Write-Host "Setup complete." -ForegroundColor Green
