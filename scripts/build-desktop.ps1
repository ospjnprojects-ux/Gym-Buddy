# GymBuddy Desktop GUI build: flutter pub get + flutter build windows --release
param([switch]$Shortcut)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$desktopPath = Join-Path $repoRoot "desktop"

$exePath = Join-Path $desktopPath "build" | Join-Path -ChildPath "windows" | Join-Path -ChildPath "x64" | Join-Path -ChildPath "runner" | Join-Path -ChildPath "Release" | Join-Path -ChildPath "gymbuddy_server_gui.exe"

Push-Location $desktopPath
try {
    Write-Host "Getting Flutter packages..." -ForegroundColor Cyan
    & flutter pub get
    if ($LASTEXITCODE -ne 0) { Write-Error "flutter pub get failed"; exit 1 }

    Write-Host "Building Windows release..." -ForegroundColor Cyan
    & flutter build windows --release
    if ($LASTEXITCODE -ne 0) { Write-Error "flutter build windows --release failed"; exit 1 }

    Write-Host "Build complete." -ForegroundColor Green
    Write-Host "Executable: $exePath"

    if ($Shortcut) {
        $desktopDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Desktop)
        $shortcutPath = Join-Path $desktopDir "GymBuddy Server.lnk"
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortCut($shortcutPath)
        $link.TargetPath = $exePath
        $link.WorkingDirectory = $repoRoot
        $link.Save()
        Write-Host "Shortcut created: $shortcutPath" -ForegroundColor Green
    }
} finally {
    Pop-Location
    $Error.Clear()
}
