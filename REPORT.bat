@echo off
rem Packs the logs of your last two runs, any crash dumps, your hitch recordings (with their summary) and your
rem PC's specs into one zip to attach to a GitHub issue, shows it in Explorer and opens the "new issue" page.
rem No saves, game files or keys go in; your Windows user name and PC name are removed.
setlocal
set "PYTHONUTF8=1"
rem In a network folder cmd cannot cd: pushd gives the share a drive letter and this file runs again from there.
if not "%~d0"=="\\" goto :local
pushd "%~dp0" || goto :unc_failed
call "%CD%\%~nx0" %*
set "RC=%errorlevel%"
popd
exit /b %RC%
:local
cd /d "%~dp0"
rem SETUP.bat's Python; before SETUP finished, any Python 3 will do (the report needs nothing else).
if not exist ".venv\Scripts\python.exe" goto :system_python
".venv\Scripts\python.exe" tools\make_report.py %*
goto :done

:system_python
rem the "py" launcher, else a python.exe on PATH
py -3 -c "" >nul 2>&1 || goto :path_python
py -3 tools\make_report.py %*
goto :done

:path_python
python -c "import sys; sys.exit(sys.version_info[0] != 3)" >nul 2>&1 || goto :no_python
python tools\make_report.py %*

:done
set "RC=%errorlevel%"
echo.
pause
exit /b %RC%

:no_python
echo No Python yet: run SETUP.bat first.
pause
exit /b 1

:unc_failed
echo This network folder could not be given a drive letter: "%~dp0"
echo Map the share to a drive letter and start from there.
pause
exit /b 1
