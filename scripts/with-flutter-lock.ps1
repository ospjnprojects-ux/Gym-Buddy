# Runs one command while holding a machine-wide lock, so only ONE flutter/dart/gradle process of GymBuddy runs at a time.
# Usage: .\scripts\with-flutter-lock.ps1 -WorkDir app -- flutter test test\x_test.dart
param([string]$WorkDir = ".", [Parameter(ValueFromRemainingArguments = $true)][string[]]$Command)
$ErrorActionPreference = 'Stop'
$cmd = @($Command | Where-Object { $_ -ne '--' })
$m = New-Object System.Threading.Mutex($false, 'Global\GymBuddyFlutterLock')
Write-Host "waiting for the flutter lock..."
# A holder that was killed leaves the mutex "abandoned": WaitOne still hands it over (and throws once).
try { [void]$m.WaitOne() } catch [System.Threading.AbandonedMutexException] { Write-Host "(previous lock holder had died; lock taken over)" }
try {
    Push-Location (Join-Path (Split-Path -Parent $PSScriptRoot) $WorkDir)
    try { & $cmd[0] $cmd[1..($cmd.Count - 1)]; exit $LASTEXITCODE } finally { Pop-Location }
} finally { $m.ReleaseMutex() }
