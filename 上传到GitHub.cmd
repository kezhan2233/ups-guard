@echo off
rem UpsGuard - one-click push to GitHub
rem Usage: double-click, or drag into cmd with repo url as first argument
setlocal
cd /d "%~dp0"

set "GIT=git"
where git >nul 2>&1
if errorlevel 1 set "GIT=C:\Program Files\Git\cmd\git.exe"
if not exist "%GIT%" if /i not "%GIT%"=="git" goto :nogit
"%GIT%" --version >nul 2>&1
if errorlevel 1 goto :nogit

echo ============================================
echo   UpsGuard  to  GitHub
echo ============================================
echo.

if not "%~1"=="" goto :haveurl
echo Paste the HTTPS url of your EMPTY GitHub repo.
echo   e.g. https://github.com/yourname/ups-guard.git
echo.
set /p "URL=url: "
goto :checkurl
:haveurl
set "URL=%~1"
:checkurl
if "%URL%"=="" goto :nourl

rem optional local proxy (Clash default port 7897)
if defined NO_PROXY goto :noproxy
netstat -ano | findstr /c:":7897" >nul 2>&1
if errorlevel 1 goto :noproxy
"%GIT%" config http.proxy http://127.0.0.1:7897
"%GIT%" config https.proxy http://127.0.0.1:7897
echo [i] proxy 127.0.0.1:7897 enabled for this repo
:noproxy

"%GIT%" remote remove origin >nul 2>&1
"%GIT%" remote add origin "%URL%"
echo.
echo pushing... (a browser window may ask you to sign in)
"%GIT%" push -u origin main
if errorlevel 1 goto :pushfail

echo.
echo [OK] done: %URL%
echo.
pause
exit /b 0

:nogit
echo [X] git not found. Install Git for Windows first.
echo     mirror: https://mirrors.huaweicloud.com/git-for-windows/
pause
exit /b 1

:nourl
echo [X] no url given.
pause
exit /b 1

:pushfail
echo.
echo [X] push failed. Check these:
echo     1. repo url is correct and the repo is EMPTY (no README created)
echo     2. proxy is running (Clash on 7897) - try: set NO_PROXY=1
echo     3. browser sign-in was completed
pause
exit /b 1