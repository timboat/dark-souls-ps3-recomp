@echo off
rem Unhollowed - Dark Souls native port (BLUS-30782 via ps3recomp): play on Windows.
rem Build it first with build.bat (see docs/WINDOWS.md).
rem
rem Controls: a controller (XInput: Xbox pads, or a PlayStation pad through Steam / DS4Windows), or
rem keyboard + mouse:
rem   WASD move, mouse camera (click into the window to capture the mouse, F1 releases it; IJKL also turn)
rem   left click attack (R1), right click block (L1), Shift strong attack (R2), Ctrl parry (L2)
rem   Space roll / dash / back, E interact / confirm, F two-hand, R use item
rem   Tab or middle click lock on, C = L3, arrow keys switch items and spells, Enter = START, Backspace = SELECT
rem   Alt+Enter or F11: fullscreen
rem
rem Saves: saves\ in this folder (moving the folder keeps them).
rem
rem Settings ("set NAME=value" before running this file):
rem   DSR_60FPS=0       the game's own 30 fps instead of 60
rem   DSR_NAME=<name>   the character name without the name box
rem   DSR_GPU_WARM=0    turn off the GPU keep-warm. It is ON by default because one PC this was built on
rem                     powers off on GPU load steps; elsewhere it only costs some GPU power.
rem   DSR_DEV_FLASH=<dir>  a PS3 dev_flash folder (firmware; FMOD's MP3 codec for the music). Default:
rem                     dev_flash\ here, else ..\deps\rpcs3\dev_flash.
rem   DSR_MOVIES=0      skip the movies
rem   LD_RES_SCALE=<1.25|1.5|2|3|4>  internal resolution (the launcher's Resolution)
rem   DES_FULLSCREEN=1  start in borderless fullscreen
rem UnhollowedLauncher.exe sets these and starts this file with DSR_LAUNCHER=1 (no prompts).
rem Logs of the last run: logs\last_run_err.txt (and _prev for the run before).
setlocal
set "D=%~dp0"
if "%D:~-1%"=="\" set "D=%D:~0,-1%"
rem setup.ps1 builds the player into port\build-release, build.bat into port\build,
rem and the developer presets into port\build-dev. Accept any of them.
set "EXE="
if exist "%D%\port\build-release\DarkSoulsRecomp.exe" set "EXE=%D%\port\build-release\DarkSoulsRecomp.exe"
if not defined EXE if exist "%D%\port\build-dev\DarkSoulsRecomp.exe" set "EXE=%D%\port\build-dev\DarkSoulsRecomp.exe"
if not defined EXE if exist "%D%\port\build\DarkSoulsRecomp.exe" set "EXE=%D%\port\build\DarkSoulsRecomp.exe"
set "EBOOT=%D%\game\PS3_GAME\USRDIR\EBOOT.elf"
if not defined EXE (
  echo DarkSoulsRecomp.exe is not built yet: run win\setup.ps1 build or build.bat first.
  if not defined DSR_LAUNCHER pause
  exit /b 1
)
if not exist "%EBOOT%" (
  echo No game\PS3_GAME\USRDIR\EBOOT.elf: the decrypted game files are missing.
  if not defined DSR_LAUNCHER pause
  exit /b 1
)
tasklist /FI "IMAGENAME eq DarkSoulsRecomp.exe" /NH 2>nul | findstr /i /c:"DarkSoulsRecomp.exe" >nul || goto not_running
echo.
echo Dark Souls is still running from an earlier start (maybe stuck on a black screen), and a second
echo copy cannot start next to it.
if defined DSR_LAUNCHER exit /b 1
choice /c YN /m "Close the running one and start again"
if errorlevel 2 exit /b 1
taskkill /F /IM DarkSoulsRecomp.exe >nul 2>&1
for /l %%i in (1,1,10) do (
  tasklist /FI "IMAGENAME eq DarkSoulsRecomp.exe" /NH 2>nul | findstr /i /c:"DarkSoulsRecomp.exe" >nul || goto not_running
  ping -n 2 127.0.0.1 >nul
)
:not_running

set "PS3_TITLE=Unhollowed - Dark Souls native port"
set "PS3_HDD0_ROOT=%D%\hdd0"
set "PS3_HDD1_ROOT=%D%\hdd1"
set "PS3_GAMEDATA_ROOT=%D%\saves"
if not exist "%D%\hdd0" mkdir "%D%\hdd0"
if not exist "%D%\hdd1" mkdir "%D%\hdd1"
if not exist "%D%\saves" mkdir "%D%\saves"
rem The game copies disc files into its HDD1 cache and trusts them next time: a killed run can leave them
rem truncated. Each run starts without it.
if exist "%D%\hdd1\cache" rmdir /s /q "%D%\hdd1\cache"

set "DEVF=%DSR_DEV_FLASH%"
if "%DEVF%"=="" if exist "%D%\dev_flash\sys" set "DEVF=%D%\dev_flash"
if "%DEVF%"=="" if exist "%D%\..\deps\rpcs3\dev_flash\sys" set "DEVF=%D%\..\deps\rpcs3\dev_flash"
if "%DEVF%"=="" (
  if not exist "%D%\no_flash" mkdir "%D%\no_flash"
  set "DEVF=%D%\no_flash"
  echo No dev_flash folder ^(PS3 firmware files^): the music may not play. See docs/WINDOWS.md.
)
set "PS3_DEV_FLASH=%DEVF%"

rem The renderer (Direct3D 12) and the runtime settings the test runs use (tools/run_dev.sh).
set "RSX_LIVE_DRAW=1"
set "GCM_NO_TITLE_RECYCLE=1"
set "PS3_NP_STRICT_OFFLINE=1"
set "SPU_INTERP_UNLIFTED=1"
set "PS3_PRIO_START=1"
set "SPURS_JC_EVENTS=0"
set "LD_GPU_WARM=2"
if "%DSR_GPU_WARM%"=="0" set "LD_GPU_WARM="
if "%DSR_60FPS%"=="" set "DSR_60FPS=1"
if "%DSR_EDGE_WORKERS%"=="" (
  if "%DSR_60FPS%"=="0" (set "DSR_EDGE_WORKERS=2") else (set "DSR_EDGE_WORKERS=6")
)
set "GCM_PARK_GRACE_MS=500"
set "SPU_DISPQ_WAIT=1"
set "SPU_FLOAT_RZ=1"
set "PAD_KEYMAP=souls"
rem The character name: a small text box asks for it at character creation (the PS3's on-screen
rem keyboard); DSR_NAME answers it without the box.
set "OSK_TEXT=%DSR_NAME%"
set "PAD_SCRIPT="
set "PAD_CMD_FILE="
if "%DSR_MOVIES%"=="0" set "PS3_NO_SAIL=1"

if not exist "%D%\logs" mkdir "%D%\logs"
if exist "%D%\logs\last_run_out.txt" move /y "%D%\logs\last_run_out.txt" "%D%\logs\last_run_out_prev.txt" >nul
if exist "%D%\logs\last_run_err.txt" move /y "%D%\logs\last_run_err.txt" "%D%\logs\last_run_err_prev.txt" >nul
echo Starting Dark Souls (the logos and first load take about a minute)...
cd /d "%D%"
"%EXE%" "%EBOOT%" > "%D%\logs\last_run_out.txt" 2> "%D%\logs\last_run_err.txt"
set "CODE=%errorlevel%"
if "%CODE%"=="78" (
  echo.
  echo This build needs AVX2 / FMA / SSE4.1 that this CPU does not have.
  echo Use the win-release-sse41 build instead.
  if not defined DSR_LAUNCHER pause
) else if not "%CODE%"=="0" (
  echo.
  echo Dark Souls stopped with code %CODE%. The log is logs\last_run_err.txt.
  if not defined DSR_LAUNCHER pause
)
exit /b %CODE%
