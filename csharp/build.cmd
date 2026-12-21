@echo off
rem UpsGuard v3.1.0 build - uses the in-box .NET Framework 4.8 csc (no SDK, no network)
setlocal
cd /d "%~dp0"
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
if not exist "%CSC%" echo ERROR: csc.exe not found & exit /b 1
if not exist "..\dist" mkdir "..\dist"
"%CSC%" /nologo /target:winexe /optimize+ /platform:anycpu /warn:4 /codepage:65001 ^
  /out:..\dist\UpsGuard.exe ^
  /win32manifest:UpsGuard.manifest ^
  /win32icon:UpsGuard.ico ^
  /reference:System.dll /reference:System.Core.dll /reference:System.Drawing.dll ^
  /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll ^
  AssemblyInfo.cs UpsGuard.cs
echo build exit=%errorlevel%
exit /b %errorlevel%