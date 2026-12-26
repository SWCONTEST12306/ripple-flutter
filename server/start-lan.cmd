@echo off
setlocal
cd /d "%~dp0"
set "PY=.venv\Scripts\python.exe"
if not exist "%PY%" set "PY=..\..\..\backend\.venv\Scripts\python.exe"
if not exist "%PY%" set "PY=python"
where openssl >nul 2>nul
if errorlevel 1 set "PATH=%PATH%;D:\msys64\mingw64\bin"
echo Ripple LAN - Copy the full https line for your Wi-Fi network to both phones.
echo Keep this window open while using connections. Ctrl+C to stop.
"%PY%" start.py --host 0.0.0.0
pause
