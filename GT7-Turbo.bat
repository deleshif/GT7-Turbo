@echo off
setlocal EnableExtensions DisableDelayedExpansion
title GT7-Turbo

set "SCRIPT=%~dp0GT7-Turbo.ps1"
if not exist "%SCRIPT%" (
    echo [ERROR] GT7-Turbo.ps1 was not found.
    echo Keep this BAT file in the same directory as GT7-Turbo.ps1.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode Menu
exit /b %ERRORLEVEL%
