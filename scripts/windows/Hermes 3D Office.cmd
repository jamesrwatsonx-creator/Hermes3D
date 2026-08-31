@echo off
rem Hermes 3D Office — one-click launcher.
rem Double-click this (or a shortcut to it) to start/reuse the required
rem Hermes3D services in WSL and open the office in your Windows browser.
rem
rem All real logic lives in the WSL-side launcher script
rem (Hermes3D-standalone/scripts/hermes3d-office-launcher.sh); this file only
rem invokes it. No Administrator rights are required.

title Hermes 3D Office
wsl.exe -e bash -lc "hermes3d"

if %ERRORLEVEL% NEQ 0 (
  echo.
  echo Hermes 3D Office launch reported a problem above.
  pause
)
