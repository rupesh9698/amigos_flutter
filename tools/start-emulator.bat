@echo off
rem Starts the "Pixel 10 Pro" emulator with a cold boot (no saved snapshot),
rem without opening Android Studio, then centres its window at the smallest
rem size. Usage: tools\start-emulator.bat [AVD name]
rem To only re-centre a running emulator: tools\place-emulator.ps1
setlocal

set "AVD=%~1"
if "%AVD%"=="" set "AVD=Pixel_10_Pro"

set "SDK=%ANDROID_HOME%"
if "%SDK%"=="" set "SDK=%ANDROID_SDK_ROOT%"
if "%SDK%"=="" set "SDK=%LOCALAPPDATA%\Android\Sdk"

set "EMU=%SDK%\emulator\emulator.exe"
if not exist "%EMU%" (
  echo Emulator not found at "%EMU%". Set ANDROID_HOME to your Android SDK.
  exit /b 1
)

"%EMU%" -list-avds | findstr /x /c:"%AVD%" >nul
if errorlevel 1 (
  echo No emulator called "%AVD%". Available:
  "%EMU%" -list-avds
  exit /b 1
)

echo Cold booting %AVD%...
start "Android Emulator - %AVD%" "%EMU%" -avd "%AVD%" -no-snapshot-load

rem Smallest window, in the middle of the main screen (it can otherwise open
rem off-screen, where a second monitor used to be).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0place-emulator.ps1" "%AVD%"

rem Wait until Android has finished starting, so "flutter run" works straight away.
set "ADB=%SDK%\platform-tools\adb.exe"
if not exist "%ADB%" exit /b 0
"%ADB%" wait-for-device
:wait
for /f "delims=" %%b in ('"%ADB%" shell getprop sys.boot_completed 2^>nul') do set "BOOTED=%%b"
if not "%BOOTED%"=="1" (
  timeout /t 2 /nobreak >nul
  goto wait
)
echo %AVD% is ready.
endlocal
