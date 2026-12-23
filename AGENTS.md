# MyTools 工具库约定

本库跟踪 Windows 本机维护脚本。当前项目：流氓后台防复活脚本（入口 `流氓后台清理.bat`，开发文档 `docs/开发文档.md`）。

## 硬性编码规矩（违反会乱码/无法执行）

- `*.bat` / `*.cmd`：**UTF-8 无 BOM + CRLF**（用户 2026-12-23 决策：UTF-8 可接受，能执行即可；不再强制 GBK）。含中文的 bat 必须在 `@echo off` 后首行加 `chcp 65001 >nul`；中文只放在 echo/REM/title/引号内，不紧邻 `) | &` 等特殊字符。**绝对不能带 BOM**——cmd 按 ANSI 代码页逐行解析，BOM 会破坏首行命令。推荐写法：bat 保持纯 ASCII 极简壳（自提权 + 调 ps1），中文界面全部放 ps1。
- `*.ps1` 必须 **UTF-8 with BOM**（或纯 ASCII）+ CRLF。PS 5.1 对无 BOM 文件按 GBK 解析，中文消息与正则会失灵。
- 含 `$_`、循环、格式化的 PowerShell 逻辑一律写 `.ps1` 用 `-File` 调用，不要内嵌进 bat（`%` 转义与外层 shell 吞 `$_` 的坑）。
- `.json` / `.md` 用 UTF-8（json 不带 BOM）。
- bat 自检：① 无 BOM——`head -c 3 <文件> | od -An -tx1` 不得为 `ef bb bf`；② 行尾 CRLF——**本机 MSYS 文本工具（sed/od/awk/file）读文件会透明剥 CR，不可用作行尾判据**，须用 PowerShell 原生字节读：`powershell -NoProfile -Command '[IO.File]::ReadAllBytes("<路径>")[0..20]'` 观察字节中的 `0D 0A`；用 sed/iconv 编辑后跑 `unix2dos <文件>` 兜底（实测可正确写盘 CRLF）。

## 安全红线

- 默认 **Report 模式**（只枚举+对比+报告，零写入）；只有显式 Clean 才动手。
- redline 对象（Defender、WSLService、1Password、音频链路、外壳/输入、WSearch/SysMain、Lenovo Fn 链）在代码层拒绝处置，清单见开发文档 §3.4。
- 白名单外未知第三方 Auto 服务只报不删。
- 一切删除动作前必须导出回滚证据到 `backups\<时间戳>\`（`sc qc` / `reg export` / 任务 XML）。

## 提交与验收

- 每个里程碑或行为变更单独 commit；验收结果回填开发文档 §12 变更记录。
- 开发决策与对象分类（clean/watch/accepted/redline）以 `docs/开发文档.md` 为准；上游笔记库只保持指针与用户决策记录，关键决策变化需同步回上游。
