@echo off
setlocal enableextensions

set "SELF=%~f0"
set "TOOL_PATH="

if defined RUNFILES_DIR (
  if exist "%RUNFILES_DIR%\@TOOL_RLOCATION_WIN@" (
    set "TOOL_PATH=%RUNFILES_DIR%\@TOOL_RLOCATION_WIN@"
  )
)
if not defined TOOL_PATH (
  if exist "%SELF%.runfiles\@TOOL_RLOCATION_WIN@" (
    set "TOOL_PATH=%SELF%.runfiles\@TOOL_RLOCATION_WIN@"
  )
)
if not defined TOOL_PATH (
  if defined TEST_SRCDIR (
    if exist "%TEST_SRCDIR%\@TOOL_RLOCATION_WIN@" (
      set "TOOL_PATH=%TEST_SRCDIR%\@TOOL_RLOCATION_WIN@"
    )
  )
)
if not defined TOOL_PATH (
  if defined RUNFILES_MANIFEST_FILE (
    if exist "%RUNFILES_MANIFEST_FILE%" call :lookup_manifest "%RUNFILES_MANIFEST_FILE%"
  )
)
if not defined TOOL_PATH (
  if exist "%SELF%.runfiles_manifest" call :lookup_manifest "%SELF%.runfiles_manifest"
)
if not defined TOOL_PATH (
  if exist "%SELF%.runfiles\MANIFEST" call :lookup_manifest "%SELF%.runfiles\MANIFEST"
)

if not defined TOOL_PATH (
  echo flutter_desktop_export: export tool not found in runfiles: @TOOL_RLOCATION@>&2
  exit /b 1
)

set "TOOL_PATH=%TOOL_PATH:\b=\%"
set "TOOL_PATH=%TOOL_PATH:/=\%"

"%TOOL_PATH%" --config-rlocation "@CONFIG_RLOCATION@" %*
exit /b %ERRORLEVEL%

:lookup_manifest
for /f "usebackq tokens=1* delims= " %%A in ("%~1") do (
  if "%%A"=="@TOOL_RLOCATION@" (
    set "TOOL_PATH=%%B"
    goto :eof
  )
  if "%%A"=="@TOOL_RLOCATION_ESCAPED@" (
    set "TOOL_PATH=%%B"
    goto :eof
  )
)
goto :eof
