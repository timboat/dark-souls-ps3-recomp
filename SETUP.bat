@echo off
rem Unhollowed - Dark Souls native port: set up the Windows version from your own disc image.
rem
rem Double-click it. It asks for your Dark Souls (BLUS-30782) disc image -- the Redump .iso, with its .dkey next to it
rem if the image is encrypted -- and runs win\setup.ps1: tools check, Python environment, game files, the disc's
rem firmware codecs, EBOOT decryption, the ps3recomp toolkit, the lift and the build. That takes a while (the build
rem most of it); running it again continues where it stopped. When it is done it opens UnhollowedLauncher.exe.
rem
rem Needs: Visual Studio 2022 (or its Build Tools) with "Desktop development with C++", LLVM, Git and Python 3.10+
rem (CMake and Ninja come with Visual Studio). docs\WINDOWS.md has the details.
rem   SETUP.bat lift build      only those steps
rem   set DSR_ISO=<path>        skips the file picker
setlocal
set "D=%~dp0"
if "%D:~-1%"=="\" set "D=%D:~0,-1%"
cd /d "%D%"

if defined DSR_ISO goto run
if exist "%D%\game\.extracted" goto run
if exist "%D%\game\PS3_GAME\USRDIR\EBOOT.BIN" goto run
echo Choose your Dark Souls disc image (.iso) in the window that opens...
for /f "usebackq delims=" %%F in (`powershell -NoProfile -STA -Command "Add-Type -AssemblyName System.Windows.Forms; $d = New-Object System.Windows.Forms.OpenFileDialog; $d.Title = 'Your Dark Souls (BLUS-30782) disc image'; $d.Filter = 'PS3 disc image (*.iso)|*.iso|All files (*.*)|*.*'; if ($d.ShowDialog() -eq 'OK') { $d.FileName }"`) do set "DSR_ISO=%%F"
if not defined DSR_ISO (
  echo No disc image chosen.
  pause
  exit /b 1
)

:run
powershell -NoProfile -ExecutionPolicy Bypass -File "%D%\win\setup.ps1" %*
if errorlevel 1 (
  echo.
  echo Setup stopped ^(the ERROR line above says why^). Fix that and run SETUP.bat again: it continues where it stopped.
  pause
  exit /b 1
)
echo.
echo Setup is done.
if defined DSR_FROM_LAUNCHER (
  echo Back to the launcher: press a key to close this window.
  pause >nul
  exit /b 0
)
if "%~1"=="" if exist "%D%\UnhollowedLauncher.exe" start "" "%D%\UnhollowedLauncher.exe"
pause
