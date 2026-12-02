# GymBuddy APK Publisher: validates release notes, builds the release APK, copies it to the server, writes version.json
param(
    [string]$Notes = ""   # optional override of the one-line summary only
)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$appPath = Join-Path $repoRoot "app"
$serverDataPath = Join-Path $repoRoot "server\data"
$apkPath = Join-Path $serverDataPath "apk"
$pubspecPath = Join-Path $appPath "pubspec.yaml"

if (-not (Test-Path $pubspecPath)) { Write-Error "pubspec.yaml not found at $pubspecPath"; exit 1 }
if ((Get-Content $pubspecPath -Raw) -match 'version:\s+(\d+\.\d+\.\d+)\+(\d+)') {
    $version = $matches[1]; $build = $matches[2]
} else { Write-Error "Could not parse version from pubspec.yaml"; exit 1 }
Write-Host "Version: $version, Build: $build" -ForegroundColor Green

# 1) Release notes are mandatory - check BEFORE the slow build
$notesPath = Join-Path $repoRoot "docs\release-notes\$version.json"
$format = '{"major":["headline feature"],"minor":["small improvement"]}'
if (-not (Test-Path $notesPath)) { Write-Error "Release notes missing: $notesPath  (format: $format)"; exit 1 }
try { $rn = Get-Content $notesPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { Write-Error "Invalid JSON in $notesPath : $($_.Exception.Message)"; exit 1 }
$major = @(); $minor = @()
if ($rn.PSObject.Properties.Name -contains "major" -and $null -ne $rn.major) { $major = @($rn.major) }
if ($rn.PSObject.Properties.Name -contains "minor" -and $null -ne $rn.minor) { $minor = @($rn.minor) }
if ($major.Count -eq 0 -and $minor.Count -eq 0) { Write-Error "Release notes need at least one major or minor item: $notesPath  (format: $format)"; exit 1 }
$summary = $Notes
if ([string]::IsNullOrWhiteSpace($summary)) { if ($major.Count -gt 0) { $summary = $major[0] } else { $summary = $minor[0] } }

# 2a) Version policy: read optional min_build from notes, or use previous, or default 1
$minBuild = 1
if ($rn.PSObject.Properties.Name -contains "min_build" -and $null -ne $rn.min_build) {
    $minBuild = [int]$rn.min_build
}
$versionFile = Join-Path $serverDataPath "version.json"
if (Test-Path $versionFile) {
    try {
        $existingVersion = Get-Content $versionFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($existingVersion.PSObject.Properties.Name -contains "min_build" -and $null -ne $existingVersion.min_build) {
            if ($minBuild -eq 1 -and $existingVersion.min_build -ne 1) { $minBuild = $existingVersion.min_build }
        }
    } catch { }
}

# 2) Build
Push-Location $appPath
try {
    & flutter build apk --release
    if ($LASTEXITCODE -ne 0) { Write-Error "Flutter build failed"; exit 1 }
} finally { Pop-Location }

# 3) Copy + hash
$builtApk = Join-Path $appPath "build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $builtApk)) { Write-Error "Built APK not found at $builtApk"; exit 1 }
New-Item -ItemType Directory -Force $apkPath | Out-Null
$destApk = Join-Path $apkPath "gymbuddy.apk"
Copy-Item -Path $builtApk -Destination $destApk -Force
$sha256 = (Get-FileHash -Path $destApk -Algorithm SHA256).Hash.ToLower()
$size = (Get-Item $destApk).Length

# 4) Maintain release_history.json (array of {version, build, major, minor}, newest first, capped at 20)
$historyFile = Join-Path $serverDataPath "release_history.json"
$history = @()
if (Test-Path $historyFile) {
    try {
        # PS 5.1: piping ConvertFrom-Json into @() keeps the whole array as ONE element (serialises as {value,Count}); unroll with foreach
        $parsed = Get-Content $historyFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($e in $parsed) { if ($null -ne $e -and $e.PSObject.Properties.Name -contains "build") { $history += $e } }
    } catch { $history = @() }
}
# Remove existing entry for this build if present, add new entry at top
$history = @($history | Where-Object { $_.build -ne [int]$build })
$newEntry = @{ version = $version; build = [int]$build; major = @($major); minor = @($minor) }
$history = @($newEntry) + @($history)
# Cap at 20 entries
if ($history.Count -gt 20) { $history = @($history[0..19]) }
# Write history (UTF-8, no BOM)
$historyJson = ConvertTo-Json -InputObject $history -Depth 10
[System.IO.File]::WriteAllText($historyFile, $historyJson, [System.Text.Encoding]::UTF8)

# 5) version.json (UTF-8 so non-ASCII notes survive; the server reads utf-8-sig)
$obj = @{ version = $version; build = [int]$build; apk_url = "/download/gymbuddy.apk"
          sha256 = $sha256; size = $size; notes = $summary; major = @($major); minor = @($minor)
          min_build = $minBuild; history = $history }
$versionJson = ConvertTo-Json -InputObject $obj -Depth 10
[System.IO.File]::WriteAllText($versionFile, $versionJson, [System.Text.Encoding]::UTF8)
Write-Host "Published $version+$build ($size bytes, sha256 $sha256, min_build=$minBuild, history entries=$(($history).Count))" -ForegroundColor Green
