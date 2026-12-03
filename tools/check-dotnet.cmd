@echo off
rem Overi, ze je nainstalovane .NET SDK 9 nebo novejsi (potreba pro sestaveni).
rem Pokud chybi, nabidne instalaci pres winget. Vraci 0 = SDK je k dispozici, 1 = neni.
rem Volani:  call tools\check-dotnet.cmd || goto fail

rem Vzdy dat prednost 64bitovemu dotnet v "Program Files". Pokud je v PATH driv 32bitovy
rem (Program Files (x86)) nebo jiny dotnet, hleda SDK jen u sebe a hlasi "No .NET SDKs were found",
rem i kdyz je SDK nainstalovane.
if exist "%ProgramW6432%\dotnet\dotnet.exe" (
    set "PATH=%ProgramW6432%\dotnet;%PATH%"
) else if exist "%ProgramFiles%\dotnet\dotnet.exe" (
    set "PATH=%ProgramFiles%\dotnet;%PATH%"
)

call :hassdk && exit /b 0

rem Je jen 32bitove SDK? I to umi sestavit 64bitovou aplikaci (win-x64 / osx-arm64) - pouzit ho.
if exist "%ProgramFiles(x86)%\dotnet\dotnet.exe" (
    set "PATH=%ProgramFiles(x86)%\dotnet;%PATH%"
    call :hassdk && (
        echo Pouzivam 32bitove .NET SDK z "%ProgramFiles(x86)%\dotnet".
        echo Doporuceni: doinstalujte 64bitove - winget install Microsoft.DotNet.SDK.9 --architecture x64
        exit /b 0
    )
)

echo.
echo Pro sestaveni je potreba .NET SDK 9 (zdarma). Na tomto pocitaci ho dotnet nevidi
echo - samotny .NET Runtime ke kompilaci nestaci.
choice /m "Nainstalovat (nebo opravit) .NET SDK 9 ted pres winget"
if errorlevel 2 goto manual
winget install --id Microsoft.DotNet.SDK.9 -e --architecture x64 --accept-source-agreements --accept-package-agreements
if exist "%ProgramW6432%\dotnet\dotnet.exe" set "PATH=%ProgramW6432%\dotnet;%PATH%"
call :hassdk && exit /b 0

:manual
echo.
echo .NET SDK 9 nebyl nalezen. Co dotnet na tomto pocitaci vidi:
echo ------------------------------------------------------------
echo where dotnet:
where dotnet 2>nul || echo   (dotnet neni v PATH)
echo.
echo dotnet --list-sdks:
dotnet --list-sdks 2>&1
if exist "%ProgramFiles(x86)%\dotnet\dotnet.exe" (
    echo.
    echo POZOR: je nainstalovany i 32bitovy dotnet v "%ProgramFiles(x86)%\dotnet".
)
echo ------------------------------------------------------------
echo Stahnete SDK z https://dotnet.microsoft.com/download/dotnet/9.0
echo (sloupec SDK, Windows x64), nainstalujte a spustte skript znovu.
exit /b 1

:hassdk
rem --list-sdks vypise napr. "9.0.101 [C:\Program Files\dotnet\sdk]"; staci verze 9 nebo vyssi
dotnet --list-sdks 2>nul | findstr /r /c:"^9\." /c:"^1[0-9]\." >nul
exit /b %errorlevel%
