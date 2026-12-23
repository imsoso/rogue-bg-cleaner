# MyTools — Windows 本机维护脚本

- `流氓后台清理.bat`：流氓软件后台/自启一键清理 + 防复活检测（M1-M4 已落地；M5 每日巡检可选待定）。
- 用法：双击 bat（菜单）；或 `powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -Mode Report|Clean|UpdateBaseline|Disable [-Yes] [-Groups quark,wps] [-SelfTest]`。
- 设计与进度见 [docs/开发文档.md](docs/开发文档.md)。
- 编辑脚本前先读 [AGENTS.md](AGENTS.md)：编码（UTF-8 无 BOM bat / BOM ps1）与安全红线是硬规矩。
