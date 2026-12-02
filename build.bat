@echo off
rem Double-click to build the Windows app and the web page into export\.
rem Or from a terminal: build.bat windows   /   build.bat web
rem The steps are in build.ps1 (this just runs it, and keeps the window open).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1" %*
if errorlevel 1 (
    echo.
    echo BUILD FAILED - see the messages above.
)
echo.
pause
