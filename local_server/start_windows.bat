@echo off
REM Xiaoyu local model server - Windows launcher
REM Usage: start_windows.bat [--mock]   (--mock = no models, for testing the phone connection)
chcp 65001 >nul
setlocal
cd /d "%~dp0"

where python >nul 2>nul
if errorlevel 1 (
  echo [x] Python 3.10+ not found. Install from https://www.python.org/downloads/windows/ and tick "Add python.exe to PATH".
  pause
  exit /b 1
)

if not exist ".venv\Scripts\python.exe" (
  echo [*] Creating virtual environment .venv ...
  python -m venv .venv || goto :fail
  ".venv\Scripts\python.exe" -m pip install --upgrade pip
  ".venv\Scripts\python.exe" -m pip install -r requirements.txt || goto :fail
  echo [*] Optional model packages: .venv\Scripts\pip install -r requirements-models.txt
)

if not exist "config.yaml" (
  copy /y config.example.yaml config.yaml >nul
  echo [*] Created config.yaml from config.example.yaml - edit it to choose models.
)

REM Allow phones on the LAN to connect (asks for admin once; ignore failure).
netsh advfirewall firewall show rule name="Xiaoyu Local Server" >nul 2>nul || netsh advfirewall firewall add rule name="Xiaoyu Local Server" dir=in action=allow protocol=TCP localport=8765 >nul 2>nul

echo [*] Starting server. Enter one of the "http://192.168.x.x:8765" addresses below in the app.
".venv\Scripts\python.exe" -m xiaoyu_server %*
goto :eof

:fail
echo [x] Setup failed. See the messages above.
pause
exit /b 1
