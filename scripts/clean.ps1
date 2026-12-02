# GymBuddy Clean: remove regenerable, machine-specific folders before copying to a pendrive.
# Keeps server/data (notes DB, APK, version.json) and .git.
$repoRoot = Split-Path -Parent $PSScriptRoot
$targets = @(
    "app\build", "app\.dart_tool", "app\android\.gradle", "app\android\app\build",
    "desktop\build", "desktop\.dart_tool",
    "server\.venv", "server\__pycache__"
)
foreach ($t in $targets) {
    $p = Join-Path $repoRoot $t
    if (Test-Path -LiteralPath $p) {
        Write-Host "Removing $p"
        Remove-Item -LiteralPath $p -Recurse -Force
    }
}
Write-Host "Clean complete. server/data preserved. Run scripts\setup.ps1 on the next laptop." -ForegroundColor Green
