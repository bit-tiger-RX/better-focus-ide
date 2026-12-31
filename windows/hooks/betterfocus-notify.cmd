@echo off
setlocal
rem BetterFocusIDE <-> host hook launcher. Forwards lifecycle events to the
rem Dynamic Island. All JSON work lives in betterfocus-hook.py beside it.
set "SELF_DIR=%~dp0"
set "PYEXE="
where py >nul 2>nul && set "PYEXE=py"
if not defined PYEXE where python >nul 2>nul && set "PYEXE=python"
if not defined PYEXE where python3 >nul 2>nul && set "PYEXE=python3"
if not defined PYEXE exit /b 0
if /I "%PYEXE%"=="py" (
  py -3 -S "%SELF_DIR%betterfocus-hook.py" %*
) else (
  "%PYEXE%" -S "%SELF_DIR%betterfocus-hook.py" %*
)
exit /b %ERRORLEVEL%
