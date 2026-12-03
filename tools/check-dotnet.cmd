@echo off
rem Overi, ze je nainstalovane .NET SDK 9 nebo novejsi (potreba pro sestaveni).
rem Pokud chybi, nabidne instalaci pres winget. Vraci 0 = SDK je k dispozici, 1 = neni.
rem Volani:  call tools\check-dotnet.cmd || goto fail

rem dotnet muze byt nainstalovany, ale jeste neni v PATH (napr. hned po instalaci)
where dotnet >nul 2>nul || if exist "%ProgramFiles%\dotnet\dotnet.exe" set "PATH=%ProgramFiles%\dotnet;%PATH%"

call :hassdk && exit /b 0

echo.
echo Pro sestaveni je potreba .NET SDK 9 (zdarma). Na tomto pocitaci neni
echo - samotny .NET Runtime ke kompilaci nestaci.
choice /m "Nainstalovat .NET SDK 9 ted pres winget"
if errorlevel 2 goto manual
winget install --id Microsoft.DotNet.SDK.9 -e --accept-source-agreements --accept-package-agreements
if exist "%ProgramFiles%\dotnet\dotnet.exe" set "PATH=%ProgramFiles%\dotnet;%PATH%"
call :hassdk && exit /b 0

:manual
echo.
echo .NET SDK 9 nebyl nalezen. Stahnete ho z https://dotnet.microsoft.com/download/dotnet/9.0
echo (sloupec SDK, Windows x64), nainstalujte a spustte skript znovu.
exit /b 1

:hassdk
rem --list-sdks vypise napr. "9.0.101 [C:\Program Files\dotnet\sdk]"; staci verze 9 nebo vyssi
dotnet --list-sdks 2>nul | findstr /r /c:"^9\." /c:"^1[0-9]\." >nul
exit /b %errorlevel%
