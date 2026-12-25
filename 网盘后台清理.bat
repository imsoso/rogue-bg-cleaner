@echo off
chcp 65001 >nul
rem 网盘后台一键清理（百度网盘 + 夸克）——用完客户端后跑一次：杀进程组、清自启（Run 键/计划任务/服务），主程序与右键扩展保留。
rem 逻辑在 D:\Code\MyTools（targets.json 驱动、全程日志、删除前留证据可回滚）；本壳只做提权与定向调用。
rem 注意：会同时结束夸克浏览器（quark.exe）进程——正在用浏览器上网时先别跑。
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs -ArgumentList '%*'"
  exit /b
)
echo 注意：将结束百度网盘/夸克全部后台进程（含夸克浏览器），主程序与右键功能保留。
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\Cleanup.ps1" -Mode Clean -Yes -Groups baidu,quark
echo.
pause
