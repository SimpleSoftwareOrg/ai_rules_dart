@echo off
setlocal enableextensions

if not "@TARGET_OS@"=="windows" (
  echo cannot run a @TARGET_OS_LABEL@ Flutter app on Windows>&2
  exit /b 1
)

set "SELF=%~f0"
set "BUNDLE_DIR="

if defined RUNFILES_DIR (
  if exist "%RUNFILES_DIR%\@BUNDLE_RLOCATION_WIN@\@APP_EXE@" (
    set "BUNDLE_DIR=%RUNFILES_DIR%\@BUNDLE_RLOCATION_WIN@"
  )
)
if not defined BUNDLE_DIR (
  if exist "%SELF%.runfiles\@BUNDLE_RLOCATION_WIN@\@APP_EXE@" (
    set "BUNDLE_DIR=%SELF%.runfiles\@BUNDLE_RLOCATION_WIN@"
  )
)
if not defined BUNDLE_DIR (
  if defined TEST_SRCDIR (
    if exist "%TEST_SRCDIR%\@BUNDLE_RLOCATION_WIN@\@APP_EXE@" (
      set "BUNDLE_DIR=%TEST_SRCDIR%\@BUNDLE_RLOCATION_WIN@"
    )
  )
)
if not defined BUNDLE_DIR (
  if defined RUNFILES_MANIFEST_FILE (
    if exist "%RUNFILES_MANIFEST_FILE%" call :lookup_manifest "%RUNFILES_MANIFEST_FILE%"
  )
)
if not defined BUNDLE_DIR (
  if exist "%SELF%.runfiles_manifest" call :lookup_manifest "%SELF%.runfiles_manifest"
)
if not defined BUNDLE_DIR (
  if exist "%SELF%.runfiles\MANIFEST" call :lookup_manifest "%SELF%.runfiles\MANIFEST"
)

if not defined BUNDLE_DIR (
  echo flutter bundle not found in runfiles: @BUNDLE_RLOCATION@/@APP_EXE@>&2
  exit /b 1
)

set "BUNDLE_DIR=%BUNDLE_DIR:\b=\%"
set "BUNDLE_DIR=%BUNDLE_DIR:/=\%"
if "%BUNDLE_DIR:~-1%"=="\" set "BUNDLE_DIR=%BUNDLE_DIR:~0,-1%"

if not exist "%BUNDLE_DIR%\@APP_EXE@" (
  echo flutter bundle not found in runfiles: @BUNDLE_RLOCATION@/@APP_EXE@>&2
  exit /b 1
)

"%BUNDLE_DIR%\@APP_EXE@" %*
exit /b %ERRORLEVEL%

:lookup_manifest
for /f "usebackq tokens=1* delims= " %%A in ("%~1") do (
  if "%%A"=="@BUNDLE_RLOCATION@" (
    set "BUNDLE_DIR=%%B"
    goto :eof
  )
  if "%%A"=="@BUNDLE_RLOCATION_ESCAPED@" (
    set "BUNDLE_DIR=%%B"
    goto :eof
  )
  if "%%A"=="@EXE_RLOCATION@" (
    for %%D in ("%%B") do set "BUNDLE_DIR=%%~dpD"
    goto :eof
  )
  if "%%A"=="@EXE_RLOCATION_ESCAPED@" (
    for %%D in ("%%B") do set "BUNDLE_DIR=%%~dpD"
    goto :eof
  )
)
goto :eof
