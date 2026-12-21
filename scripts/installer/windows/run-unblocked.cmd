@echo off
setlocal
set "HERE=%~dp0"
set "EXE=%HERE%shuyuan-usb-maker.exe"
if not exist "%EXE%" (
    echo [ERROR] shuyuan-usb-maker.exe not found next to this script.
    pause
    exit /b 1
)
set "SY_UNBLOCK_TARGET=%EXE%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Unblock-File -LiteralPath $env:SY_UNBLOCK_TARGET -ErrorAction SilentlyContinue"
if errorlevel 1 (
    echo [WARN] Unblock-File failed. Right-click the exe, open Properties, check Unblock, then OK.
)
start "" "%EXE%"
endlocal