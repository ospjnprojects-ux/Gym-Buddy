<#
.SYNOPSIS
  Run the GymBuddy server conformance suite (tests\conformance) against a THROWAWAY server.

.DESCRIPTION
  Default: starts a temporary copy of the Python reference server on port 18000 with an empty temp data folder,
  runs every test, stops that server and deletes the temp folder. It never touches the owner's live server
  (port 8000) or server\data.

  -ServerCmd runs the suite against ANY implementation (for example the Rust binary). Placeholders {port} and
  {data} are filled in; the server also gets GYMBUDDY_DATA, GYMBUDDY_DB, GYMBUDDY_PORT, GYMBUDDY_BACKUP_DELAY=2,
  GYMBUDDY_HOST_IP=192.0.2.10 and GYMBUDDY_CLOUDFLARED (a fake) in its environment.

.EXAMPLE
  .\scripts\run-conformance.ps1
  .\scripts\run-conformance.ps1 -Filter vault
  .\scripts\run-conformance.ps1 -ServerCmd "C:\path\gymbuddy-server.exe --port {port} --data {data}"
  .\scripts\run-conformance.ps1 -Pytest          # use pytest instead of the built-in runner (pytest must be installed)
#>
param(
    [int]$Port = 18000,
    [string]$Filter = "",
    [string]$ServerCmd = "",
    [switch]$Pytest,
    [switch]$KeepTemp,
    [switch]$StopOnFirst
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$py = Join-Path $root "server\.venv\Scripts\python.exe"
if (-not (Test-Path $py)) { $py = "python" }

if ($Port -eq 8000) { Write-Error "Port 8000 is the owner's live server. Pick another port."; exit 2 }
# (the harness itself refuses a port where something already answers, so it never attaches to a stranger)

$env:GYMBUDDY_TEST_PORT = "$Port"
Remove-Item Env:GYMBUDDY_BASE_URL -ErrorAction SilentlyContinue
if ($ServerCmd) { $env:GYMBUDDY_SERVER_CMD = $ServerCmd } else { Remove-Item Env:GYMBUDDY_SERVER_CMD -ErrorAction SilentlyContinue }
if ($KeepTemp) { $env:GYMBUDDY_KEEP_TEMP = "1" } else { Remove-Item Env:GYMBUDDY_KEEP_TEMP -ErrorAction SilentlyContinue }

$suite = Join-Path $root "tests\conformance"
if ($Pytest) {
    $args2 = @("-m", "pytest", $suite, "-q", "-p", "no:cacheprovider")
    if ($Filter) { $args2 += @("-k", $Filter) }
    if ($StopOnFirst) { $args2 += "-x" }
} else {
    $args2 = @((Join-Path $suite "run.py"))
    if ($Filter) { $args2 += @("-k", $Filter) }
    if ($StopOnFirst) { $args2 += "-x" }
}
& $py @args2
exit $LASTEXITCODE
