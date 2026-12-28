@echo off
setlocal EnableExtensions DisableDelayedExpansion
title GT7-Turbo

set "SCRIPT=%~dp0GT7-Turbo.ps1"
set "PS_EXE=powershell.exe"

if not exist "%SCRIPT%" (
    echo [ERROR] GT7-Turbo.ps1 was not found.
    echo Keep this BAT file in the same directory as GT7-Turbo.ps1.
    pause
    exit /b 1
)

:menu
set "MODE="
set "BACKUP="
set "CHOICE="
cls
echo ============================================================
echo                    GT7-Turbo Launcher
echo ============================================================
echo.
echo   Read-only and backup
echo     [1] Audit display state
echo     [2] PowerAudit and save a report
echo     [3] Back up refresh-rate settings
echo.
echo   Optimization and maintenance
echo     [4] Optimize camera and gallery
echo     [5] Compile all packages
echo     [6] Full safe optimization
echo     [7] Stop active compilation safely
echo     [8] Test 144Hz and restore automatically
echo.
echo   Restore
echo     [9] FullRestore from a JSON backup
echo     [10] Restore refresh-rate settings from JSON
echo.
echo     [0] Exit
echo.
set /p "CHOICE=Enter a number and press Enter: "
if errorlevel 1 exit /b 0

if "%CHOICE%"=="0" exit /b 0
if "%CHOICE%"=="1" set "MODE=Audit"& goto run
if "%CHOICE%"=="2" set "MODE=PowerAudit"& goto run
if "%CHOICE%"=="3" set "MODE=Backup"& goto run
if "%CHOICE%"=="4" set "MODE=Optimize"& goto run
if "%CHOICE%"=="5" goto confirm_compile
if "%CHOICE%"=="6" goto confirm_full
if "%CHOICE%"=="7" set "MODE=StopCompile"& goto run
if "%CHOICE%"=="8" set "MODE=TestRefresh"& goto run
if "%CHOICE%"=="9" goto choose_full_backup
if "%CHOICE%"=="10" goto choose_backup
echo.
echo Invalid option. Enter a number from the menu.
pause
goto menu

:confirm_compile
set "CONFIRM="
echo.
echo Compilation takes several minutes and can warm the device.
echo Temperature protection and StopCompile are enabled by the main script.
set /p "CONFIRM=Enter Y to continue: "
if errorlevel 1 exit /b 0
if /i not "%CONFIRM%"=="Y" goto menu
set "MODE=CompileAll"
goto run

:confirm_full
set "CONFIRM="
echo.
echo Full optimization creates a backup before changing supported settings.
echo Read README.md and confirm RMX6688 with Android/OPlus 17 first.
set /p "CONFIRM=Enter Y to continue: "
if errorlevel 1 exit /b 0
if /i not "%CONFIRM%"=="Y" goto menu
set "MODE=FullOptimize"
goto run

:choose_full_backup
set "MODE=FullRestore"
echo.
echo Drag a full-backup JSON file into this window, then press Enter.
set /p "BACKUP=Full backup file: "
if errorlevel 1 exit /b 0
if not defined BACKUP goto menu
set "BACKUP=%BACKUP:"=%"
if not defined BACKUP goto menu
if not exist "%BACKUP%" goto backup_missing
goto run_backup

:choose_backup
set "MODE=Restore"
echo.
echo Drag a refresh-rate backup JSON file into this window, then press Enter.
set /p "BACKUP=Backup file: "
if errorlevel 1 exit /b 0
if not defined BACKUP goto menu
set "BACKUP=%BACKUP:"=%"
if not defined BACKUP goto menu
if not exist "%BACKUP%" goto backup_missing
goto run_backup

:backup_missing
echo.
echo [ERROR] Backup file not found: %BACKUP%
pause
goto menu

:run
cls
echo Running %MODE%. Please wait...
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode %MODE%
set "RESULT=%ERRORLEVEL%"
echo.
if "%RESULT%"=="0" (
    echo [DONE] %MODE% finished.
) else (
    echo [FAILED] %MODE% returned error code %RESULT%.
    echo Review the error messages above.
)
echo.
pause
goto menu

:run_backup
cls
echo Running %MODE%. Please wait...
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode %MODE% -BackupPath "%BACKUP%"
set "RESULT=%ERRORLEVEL%"
echo.
if "%RESULT%"=="0" (
    echo [DONE] %MODE% finished and verified.
) else (
    echo [FAILED] %MODE% returned error code %RESULT%.
    echo Review the error messages above.
)
echo.
pause
goto menu
