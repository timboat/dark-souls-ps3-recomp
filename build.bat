@echo off
rem Build DarkSoulsRecomp.exe into port\build with clang-cl (LLVM), CMake and Ninja.
rem Developer build for now (boot harness on). Needs: Visual Studio 2022 C++ tools (Windows SDK + libs),
rem LLVM (clang-cl, lld-link) in "C:\Program Files\LLVM" or LLVM_DIR, cmake + ninja on PATH.
rem usage: build.bat [ninja targets...]
setlocal
set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
set "R=%ROOT:\=/%"
if "%LLVM_DIR%"=="" set "LLVM_DIR=C:\Program Files\LLVM\bin"
set "L=%LLVM_DIR:\=/%"
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS=%%i"
if "%VS%"=="" (echo Visual Studio C++ tools not found & exit /b 3)
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 4
set "PATH=%LLVM_DIR%;%PATH%"
if not exist "%ROOT%\port\build\build.ninja" (
  cmake -S "%R%/project" -B "%R%/port/build" -G Ninja -DCMAKE_BUILD_TYPE=Fast -DDS_BOOT_HARNESS=ON ^
    -DPS3RECOMP_DIR="%R%/deps/ps3recomp" -DRECOMP_DIR="%R%/port/recompiled" -DSPU_DIR="%R%/port/spu" ^
    -DCMAKE_C_COMPILER="%L%/clang-cl.exe" -DCMAKE_CXX_COMPILER="%L%/clang-cl.exe" ^
    -DCMAKE_LINKER="%L%/lld-link.exe" -DCMAKE_RC_COMPILER="%L%/llvm-rc.exe" -DCMAKE_AR="%L%/llvm-lib.exe" ^
    -DDS_AVX2=ON || exit /b 5
)
ninja -C "%ROOT%\port\build" %*
exit /b %errorlevel%
