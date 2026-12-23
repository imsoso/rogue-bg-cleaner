@echo off
chcp 65001 >nul
title 流氓后台一键清理（百度网盘 / 夸克 / WPS）
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo 正在请求管理员权限...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

echo.
echo ===== 百度网盘 =====
echo [1] 结束进程...
for %%p in (BaiduNetdisk.exe BaiduNetdiskHost.exe kernelUpdate.exe YunDetectService.exe YunUtilityService.exe) do taskkill /f /im %%p >nul 2>&1

echo.
echo ===== 夸克 =====
echo [2] 结束进程...
for %%p in (Quark.exe QuarkCloudDrive.exe QuarkUpdater.exe) do taskkill /f /im %%p >nul 2>&1

echo.
echo ===== 服务清理（百度网盘 + 夸克更新器）=====
echo [3] 按前缀匹配并删除服务...
powershell -NoProfile -Command "Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'BaiduNetdisk*' -or $_.Name -like 'QuarkUpdater*' } | ForEach-Object { Write-Host ('  删除服务: ' + $_.Name); Stop-Service -Name $_.Name -Force -ErrorAction SilentlyContinue; sc.exe delete $_.Name | Out-Null }"

echo.
echo ===== WPS =====
echo [4] 结束进程（请确认文档已保存）...
for %%p in (wps.exe et.exe wpp.exe wpspdf.exe wpscloudsvr.exe promecefpluginhost.exe ksolaunch.exe wpscenter.exe wpsupdate.exe wpsnotify.exe wpscloudlaunch.exe) do taskkill /f /im %%p >nul 2>&1
echo [5] 删除计划任务（更新/唤醒推送）...
powershell -NoProfile -Command "Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match '^(Wps|KSO|Kingsoft)' } | ForEach-Object { Write-Host ('  删除任务: ' + $_.TaskName); Unregister-ScheduledTask -TaskPath $_.TaskPath -TaskName $_.TaskName -Confirm:$false }"
echo [6] 禁用云服务...
sc stop wpscloudsvr >nul 2>&1
sc config wpscloudsvr start= disabled >nul 2>&1

echo.
echo 全部完成。正常打开软件使用不受影响；后台再常驻时重跑本脚本即可。
pause
