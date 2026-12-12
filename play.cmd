@echo off
setlocal
cd /d "%~dp0" || exit /b 1
set "PYTHONUTF8=1"
set "PYTHONDONTWRITEBYTECODE=1"
set "TEMP=%LOCALAPPDATA%\Temp\uvtmp"
set "TMP=%TEMP%"
if not exist "%TEMP%" mkdir "%TEMP%"
uv run tools/run_hd2d.py %*
if errorlevel 1 (
  echo Could not start the game. See README.md and out\runtime.
  pause
  exit /b 1
)
