@echo off
rem Sestaví klienta pro Windows do slozky publish\client
cd /d "%~dp0"
call tools\check-dotnet.cmd || (pause & exit /b 1)
dotnet publish Client\RemoteScreen.Client.csproj -c Release -r win-x64 --self-contained false -p:DebugType=none -o publish\client
rem dotnet pri chybe nekdy vraci zaporny kod, ktery "if errorlevel 1" nezachyti
if not "%errorlevel%"=="0" (pause & exit /b 1)
echo.
echo Hotovo: publish\client\RemoteScreen.exe
pause
