@echo off
rem GymBuddy CLI shim. No delayed expansion on purpose: it would swallow "!" in arguments (e.g. passwords).
set "GB_PY=%~dp0server\.venv\Scripts\python.exe"
if not exist "%GB_PY%" (
    echo.
    echo Error: Python venv not found.
    echo Please run:  scripts\setup.ps1
    echo.
    exit /b 1
)
"%GB_PY%" "%~dp0server\gymbuddy_cli.py" %*
exit /b %errorlevel%
