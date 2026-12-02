# GymBuddy Server Runner: starts uvicorn from the venv, offers a firewall rule for port 8000
$ErrorActionPreference = 'Stop'
$repoRoot   = Split-Path -Parent $PSScriptRoot
$serverPath = Join-Path $repoRoot "server"
$py         = Join-Path $serverPath ".venv\Scripts\python.exe"

if (-not (Test-Path $py)) { Write-Error "Virtual environment not found. Run scripts\setup.ps1 first."; exit 1 }

Push-Location $serverPath
try {
    # Same LAN-IP logic the landing page/QR uses, so the printed URL always matches
    $url = & $py -c "import main; print(main.landing_url().rstrip('/'))"
    Write-Host "Server URL (open on phone / type in app Settings): $url" -ForegroundColor Green

    if (-not (Get-NetFirewallRule -DisplayName "GymBuddy Server" -ErrorAction SilentlyContinue)) {
        $confirm = Read-Host "Allow inbound TCP 8000 through Windows Firewall (needs admin)? (y/N)"
        if ($confirm -match '^[yY]') {
            try {
                New-NetFirewallRule -DisplayName "GymBuddy Server" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8000 -Profile Private | Out-Null
                Write-Host "Firewall rule added." -ForegroundColor Green
            } catch { Write-Warning "Could not add rule (run PowerShell as Administrator): $($_.Exception.Message)" }
        }
    }
    & $py -m uvicorn main:app --host 0.0.0.0 --port 8000
} finally { Pop-Location }
