<div align="center">

# rogue-bg-cleaner

**Windows 流氓软件后台一键清理 + 防复活监测。**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-lightgrey)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-blue)
![Build](https://img.shields.io/badge/build-no%20build%20step-success)

[English](README.md) | **简体中文**

<img src="docs/assets/demo-report.gif" alt="Report 模式实机演示" width="800"/>

<sub>Report 模式实机演示：分组目标 → 四类自启面全量枚举 → 基线 diff → 档位漂移检测，全程只读。</sub>

清掉百度网盘、夸克、WPS、QQ音乐这类软件不断复活的进程、服务、自启项——并且持续盯梢，它们一回来你就知道。

</div>

## 为什么需要它

你删掉了自启项，第二天它又回来了。这类软件靠**六种复活机制**续命：主程序自检重建、
updater 双保险（Run 键 + 隐藏的每小时计划任务）、把自启写进任务管理器根本看不到的注册表
hive（`HKU\.DEFAULT`、`S-1-5-18`）、首启即建 Auto 服务、父服务看门狗、以及应用升级时悄悄把
服务启动档位改回 `Auto`。

逐个删可见条目是打不赢的。`rogue-bg-cleaner` 换了个思路：

- **按组原子化清除**——一个软件留下的所有痕迹（进程、任务、Run 键、服务）声明在同一个
  配置组里，按固定顺序（先杀进程 → 任务 → Run 键 → 服务）一次清空，中途不给它重建机会。
- **盯防复活**——四类自启面全量枚举并快照为基线；之后每次运行都和基线做 diff，报告
  **新增 / 消失 / 变化**。
- **检测档位漂移**——你设成 `Manual`/`Disabled` 的服务被升级改回 `Auto` 时会被标出来。
- **绝不盲删**——默认只读；每个删除动作**先导出回滚证据**（`sc qc` / `reg export` / 任务
  XML）再动手；代码层红线名单（Defender、防火墙、WSL、1Password、音频链路、Windows
  Search、联想 Fn 键……）不管配置怎么写都会在动作层被拒绝。

## 快速开始

需要 Windows 10/11 与系统自带 PowerShell 5.1+。建议管理员运行（完整枚举需要提权；`bat`
会自动弹 UAC）。

```powershell
git clone https://github.com/imsoso/rogue-bg-cleaner.git
cd rogue-bg-cleaner

# 1. 只读扫描：在跑什么、注册了什么、有什么漂移（零写入）
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -Mode Report

# 2. 端到端验证清理管线（植入 → 清理 → 验证 → 证据回滚）：
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -SelfTest
```

…或者直接双击 `流氓后台清理.bat` 进交互菜单（自动提权）。

> 无构建步骤、无第三方依赖。

### 推荐用法

```text
Report          → 看当前状态（只读）
Clean -Groups … → 清理选定的组（先导证据，可回滚）
UpdateBaseline  → 快照「系统现在应该是这个样子」
… 几天后 …
Report          → 和基线比有什么新增？有什么被改回 Auto？
Disable         → 把新出现的项一键禁用（可逆）
```

**网盘用完一键清理**：给 `流氓后台清理.bat` 建一个快捷方式，参数填 `-Mode Clean -Yes -Groups baidu,quark`——用完百度网盘/夸克后双击，杀掉其后台进程与自启项；主程序与右键扩展保留。

## 命令行参考

```text
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 [参数]
```

| 参数 | 取值 | 说明 |
| --- | --- | --- |
| `-Mode` | `Report` / `Clean` / `UpdateBaseline` / `Disable` | 省略则进交互菜单 |
| `-Yes` | 开关 | `Clean` / `Disable` 跳过逐组确认 |
| `-Groups` | 如 `quark,wps` | 只处理指定的目标组 |
| `-SelfTest` | 开关 | 回滚演练：植入 → 清理 → 验证 → 证据还原 → 复删清场，失败返回非零 |

`Disable` 刻意做成可逆：Run 键值先 `reg export` 再删；计划任务**禁用**不删除；服务改
`Disabled` 不删除。

## 工作原理

```mermaid
flowchart LR
    A["流氓后台清理.bat<br/>UAC 自提权薄壳"] --> B["src/Cleanup.ps1<br/>引擎"]
    C["src/targets.json<br/>分组处置规则"] --> B
    B --> D[("Windows<br/>进程 · 服务<br/>Run 键 · 计划任务")]
    B --> E["data/baseline.json<br/>快照 → diff → 漂移"]
    B --> F["logs/ · backups/<br/>审计日志 · 回滚证据"]
```

枚举覆盖——四类自启面，包括任务管理器看不到的：

| 自启面 | 范围 |
| --- | --- |
| Run 键 | 9 处 hive：HKCU/HKLM 的 `Run` + `RunOnce`、Wow6432Node、Policies `Run`、`HKU\.DEFAULT`、`HKU\S-1-5-18` |
| 服务 | 全部服务：状态、启动档位、延迟启动标记、二进制路径、第三方判定 |
| 计划任务 | 全部任务，含 `Hidden=true`（按路径与按名匹配） |
| 启动文件夹 | 当前用户 + 公共 |

六种复活机制与安全模型的完整说明见 [docs/design.md](docs/design.md)。

## 添加你自己的目标

全部规则配置驱动。`src/targets.json` 里的一组：

```jsonc
{
  "id": "quark",
  "category": "clean",              // clean | watch | accepted
  "notes": "updater 双保险：HKCU Run 键 + 隐藏每小时任务",
  "items": [
    { "type": "process", "match": "exact",  "pattern": "QuarkUpdater" },
    { "type": "service", "match": "prefix", "pattern": "QuarkUpdater", "action": "delete" },
    { "type": "runkey",  "match": "prefix", "pattern": "QuarkUpdaterTaskUser", "scope": "HKCU" },
    { "type": "task",    "match": "prefix", "pattern": "\\QuarkUpdaterUser\\", "scope": "taskpath" }
  ]
}
```

欢迎提 PR 添加目标组——schema 规则与编码硬规矩（bat = UTF-8 无 BOM + CRLF；ps1 = UTF-8
**带** BOM）见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 安全模型

- **默认只读。** `Report` 除自身日志外零写入。
- **先证据后删除。** `Clean` 在动任何东西之前把 `sc qc` / `reg export` / 任务 XML 导出
  到 `backups/<时间戳>/`，每一步都可回滚。
- **代码层红线。** Defender、防火墙（`mpssvc`/`BFE`）、Windows Search、SysMain、WSL、
  1Password、Realtek/Dolby/AMD 音频链路、联想 Fn 键——在代码里拒绝，不受
  `targets.json` 影响，且每个动作前再终检一次。
- **白名单外的未知第三方 Auto 服务只报不删**，除非显式标为 `clean`。
- `data/baseline.json`、`logs/`、`backups/` 均为本机产物且已 git 忽略——你的软件清单
  不会离开你的机器。

## 许可证

[MIT](LICENSE)
