@echo off
rem Unhollowed - Dark Souls native port (BLUS-30782 via ps3recomp): play on Windows.
rem Set it up first with SETUP.bat (or build.bat in a developer tree; see docs/WINDOWS.md).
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
rem   DSR_RECORD=0      no hitch recording (perf\; F8 marks a hitch; tools\perf_report.py reads it)
rem UnhollowedLauncher.exe sets these and starts this file with DSR_LAUNCHER=1 (no prompts).
rem Logs of the last run: logs\last_run_err.txt (and _prev for the run before).
setlocal
set "D=%~dp0"
if "%D:~-1%"=="\" set "D=%D:~0,-1%"
set "EXE=%D%\port\build\DarkSoulsRecomp.exe"
set "EBOOT=%D%\game\PS3_GAME\USRDIR\EBOOT.elf"
if not exist "%EXE%" (
  echo DarkSoulsRecomp.exe is not built yet: run SETUP.bat first.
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
rem Dark Souls' menu gate (tools/patch_lifted_menumask.py): in menus the mouse confirms / goes back
set "PAD_MENU_GATE=0x7FFFF77F"
rem The character name: a small text box asks for it at character creation (the PS3's on-screen
rem keyboard); DSR_NAME answers it without the box.
set "OSK_TEXT=%DSR_NAME%"
set "PAD_SCRIPT="
set "PAD_CMD_FILE="
if "%DSR_MOVIES%"=="0" set "PS3_NO_SAIL=1"

rem Hitch recorder, on for every run (a few MB an hour, no visible cost): press F8 in the game right after
rem a hitch or slowdown (the window title counts the marks). Saved to perf\<date_time>\perf.txt; only the
rem newest 10 runs are kept. "python tools\perf_report.py" reads the newest one and says what caused each
rem hitch (docs/WINDOWS.md "Hitch recorder"). "set DSR_RECORD=0" before starting turns it off.
set "DES_PERF="
set "LD_PRESENT_LOG="
if "%DSR_RECORD%"=="0" goto :no_record
for /f %%T in ('powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HH-mm-ss"') do set "TS=%%T"
if "%TS%"=="" goto :no_record
set "PD=%D%\perf\%TS%"
if not exist "%PD%" mkdir "%PD%"
for /f "skip=10 delims=" %%P in ('dir /b /ad /o-n "%D%\perf" 2^>nul') do rmdir /s /q "%D%\perf\%%P"
set "DES_PERF=1"
set "LD_PRESENT_LOG=%PD%\perf.txt"
set "LD_PRESENT_LOG_FROM=0"
set "LD_PRESENT_LOG_SECS=0"
rem A game step that runs 28 ms or more also gets stack samples of the main thread, HighGraphics and the
rem renderer, so the report can name the function a hitch was spent in.
if not defined DES_PERF_STACKS set "DES_PERF_STACKS=1"
if not defined DES_PERF_STACK_THREADS set "DES_PERF_STACK_THREADS=HighGraphics"
rem (At 30 fps a normal step is 33 ms: sample from 45 ms there.)
if not defined DES_PERF_STACK_MS if "%DSR_60FPS%"=="0" set "DES_PERF_STACK_MS=45"
echo Recording hitches: press F8 in the game right after any hitch or slowdown you see.
:no_record
if not exist "%D%\logs" mkdir "%D%\logs"
if exist "%D%\logs\last_run_out.txt" move /y "%D%\logs\last_run_out.txt" "%D%\logs\last_run_out_prev.txt" >nul
if exist "%D%\logs\last_run_err.txt" move /y "%D%\logs\last_run_err.txt" "%D%\logs\last_run_err_prev.txt" >nul
echo Starting Dark Souls (the logos and first load take about a minute)...
cd /d "%D%"
"%EXE%" "%EBOOT%" > "%D%\logs\last_run_out.txt" 2> "%D%\logs\last_run_err.txt"
set "CODE=%errorlevel%"
if "%CODE%"=="78" (
  echo.
  echo This build needs CPU features this computer does not have ^(AVX2, FMA and SSE4.1, or AVX-512 for a build
  echo made on a newer PC^). Run SETUP.bat build again on this computer: it builds for the CPU it runs on.
  if not defined DSR_LAUNCHER pause
) else if not "%CODE%"=="0" (
  echo.
  echo Dark Souls stopped with code %CODE%. The log is logs\last_run_err.txt.
  if not defined DSR_LAUNCHER pause
)
exit /b %CODE%
