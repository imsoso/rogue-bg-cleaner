@echo off
rem Thin ASCII shell: self-elevate (keep args) then hand off to PowerShell.
rem All UI/logic lives in src\Cleanup.ps1 (UTF-8 with BOM). See docs\design.md
rem Note: -ArgumentList is required or CLI args (e.g. -Mode Clean) are lost after UAC.
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator privileges...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs -ArgumentList '%*'"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Cleanup.ps1" %*
