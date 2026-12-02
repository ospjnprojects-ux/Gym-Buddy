@echo off
rem Starts a public Cloudflare quick tunnel to the GymBuddy server (port 8000).
rem The address it prints (https://....trycloudflare.com) changes every time.
rem Keep this window open; closing it stops the tunnel.
set "EXE=%~dp0tools\cloudflared\cloudflared.exe"
if not exist "%EXE%" (
  echo cloudflared.exe not found at %EXE%
  pause
  exit /b 1
)
echo Starting tunnel... look for the line with https://something.trycloudflare.com
echo.
"%EXE%" tunnel --no-autoupdate --url http://127.0.0.1:8000
pause
