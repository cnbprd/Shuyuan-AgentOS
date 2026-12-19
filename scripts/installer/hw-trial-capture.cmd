@echo off
setlocal
set "PYTHONUTF8=1"
where py >nul 2>nul
if not errorlevel 1 goto use_py
where python >nul 2>nul
if not errorlevel 1 goto use_python
echo [error] Python 3 not found. Install Python 3 and retry. 1>&2
exit /b 3
:use_py
py -3 "%~dp0hw-trial-capture.py" %*
exit /b %errorlevel%
:use_python
python "%~dp0hw-trial-capture.py" %*
exit /b %errorlevel%