# ============================================================
# 流氓后台防复活脚本 · 主逻辑
# 设计与里程碑见 docs/开发文档.md；本文件必须 UTF-8 with BOM + CRLF（PS 5.1 硬规矩）
# M1-M4 范围：targets.json 驱动 / Report 只读+快照+diff+漂移检测 / Clean 证据导出 / SelfTest 回滚演练 / Disable 一键禁用新增项
# 硬规矩：ps1 内操作服务一律 sc.exe（裸 sc 是 Set-Content 别名）
# ============================================================
#requires -Version 5.1
param(
    [ValidateSet('Report', 'Clean', 'UpdateBaseline', 'Disable')]
    [string]$Mode,
    [switch]$Yes,
    [switch]$SelfTest,
    [string]$Groups = ''
)

$ErrorActionPreference = 'Continue'

# --- 路径：$PSScriptRoot = <仓库>\src，仓库根取父目录（data/logs/backups 在仓库根） ---
$repoRoot    = Split-Path -Parent $PSScriptRoot
$targetsPath = Join-Path $PSScriptRoot 'targets.json'
$logDir      = Join-Path $repoRoot 'logs'
$backupRoot  = Join-Path $repoRoot 'backups'
$stamp       = Get-Date -Format 'yyyyMMdd-HHmmss'
$logPath     = Join-Path $logDir ('run-{0}.log' -f $stamp)
$script:evidenceDir = Join-Path $backupRoot $stamp
$script:baselinePath = Join-Path $repoRoot 'data\baseline.json'

# Run 键 scope 映射（ps = PowerShell 提供器路径；reg = reg.exe 路径）
$script:scopeMap = @{
    'HKCU'         = @{ ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKLM'         = @{ ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKLM\Wow6432' = @{ ps = 'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKLM\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Run' }
    'HKU\.DEFAULT' = @{ ps = 'Registry::HKEY_USERS\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKU\S-1-5-18' = @{ ps = 'Registry::HKEY_USERS\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run' }
}

# --- M2：全量枚举的红线名单与 Run 键 scope 清单（docs/开发文档.md §3.4/§5） ---
# 服务红线（服务名子串匹配，class=redline，绝不进入处置集合；优先级高于 targets）
$script:redlineServicePatterns = @(
    'WinDefend', 'MsMpEng', 'MDCoreSvc', 'WdNisSvc',                                   # Defender 全家（含 ProgramData 平台路径）
    'mpssvc', 'BFE', 'WSearch', 'SysMain',
    'WSLService', '1Password',
    'RtkAudio', 'RtkAudU', 'Realtek', 'Dolby', 'AMD External Events',                  # 音频链路（含 DriverStore 路径的 RtkAudioUniversalService）
    'LenovoFnAndFunctionKeys', 'FnHotkeyUtility', 'FnHotkeyCapsLKNumLK'
)
# Run 键红线（值名或数据子串匹配）
$script:redlineRunKeyPatterns = @('RtkAudU', 'RtkAudio', 'Realtek', 'Dolby', 'AMD External')
# 注（独立审核 B/C 项）：文档 §3.4 的「外壳与输入」7 项为进程/服务混合清单——其中服务类均 svchost 宿主、
# 经下方 system 兜底规则等效保护，进程类不进入服务处置集合；代码级服务/Run 键红线名单即以上两组。
# 全量枚举的 Run 键 scope 清单（§5：含 RunOnce/Policies/Wow6432Node/非常规 hive；reg=reg.exe 路径用于证据导出）
$script:runScopes = @(
    @{ tag = 'HKCU\Run';          ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' }
    @{ tag = 'HKCU\RunOnce';      ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'; reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
    @{ tag = 'HKLM\Run';          ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run' }
    @{ tag = 'HKLM\RunOnce';      ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce'; reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\RunOnce' }
    @{ tag = 'HKLM\Wow6432\Run';  ps = 'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKLM\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Run' }
    @{ tag = 'HKCU\Policies\Run'; ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run'; reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run' }
    @{ tag = 'HKLM\Policies\Run'; ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run'; reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run' }
    @{ tag = 'HKU\.DEFAULT\Run';  ps = 'Registry::HKEY_USERS\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run' }
    @{ tag = 'HKU\S-1-5-18\Run';  ps = 'Registry::HKEY_USERS\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run' }
)

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Log {
    param([string]$Level, [string]$Obj, [string]$Action, [string]$Result, [string]$Evidence = '')
    $line = '{0} [{1}] {2} | {3} | {4}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Obj, $Action, $Result
    if ($Evidence) { $line += " | evidence=$Evidence" }
    Add-Content -Path $script:logPath -Value $line -Encoding UTF8
    $color = @{ INFO = 'Gray'; WARN = 'Yellow'; ERROR = 'Red'; PASS = 'Green' }[$Level]
    if (-not $color) { $color = 'Gray' }
    Write-Host $line -ForegroundColor $color
}

function Get-SafeFileName {
    param([string]$s)
    return ($s -replace '[\\/:\*\?"<>\|]', '_')
}

function Ensure-EvidenceDir {
    if (-not (Test-Path $script:evidenceDir)) {
        New-Item -ItemType Directory -Path $script:evidenceDir -Force | Out-Null
    }
}

function Test-Pattern {
    param([string]$Value, [string]$Match, [string]$Pattern)
    switch ($Match) {
        'exact'    { return ($Value -eq $Pattern) }
        'prefix'   { return ($Value -like ($Pattern + '*')) }
        'wildcard' { return ($Value -like $Pattern) }
        'regex'    { return ($Value -match $Pattern) }
        default    { return $false }
    }
}

# 红线终检（独立审核 P1-2）：动作层硬保护——Clean/Disable 执行破坏性动作前最后核对，
# 防.targets.json 被改出含红线对象的配置（§3.4「代码层拒绝处置」的兑现）
function Test-RedlineHit {
    param([string]$kind, [string]$name, [string]$data)
    if ($kind -eq 'service') {
        foreach ($p in $script:redlineServicePatterns) {
            if ($name -like ("*{0}*" -f $p)) { return ('服务名命中红线模式 {0}' -f $p) }
        }
    }
    if ($kind -eq 'runkey') {
        foreach ($p in $script:redlineRunKeyPatterns) {
            if ($name -like ("*{0}*" -f $p)) { return ('键名命中红线模式 {0}' -f $p) }
            if ($data -and $data -like ("*{0}*" -f $p)) { return ('键数据命中红线模式 {0}' -f $p) }
        }
    }
    return ''
}

function Get-TargetGroups {
    if (-not (Test-Path $targetsPath)) { throw ("targets.json 不存在：{0}" -f $targetsPath) }
    # UTF-8 无 BOM 必须 ReadAllText（默认按 UTF-8 读）；json 不带 BOM 是仓库约定
    $json = [IO.File]::ReadAllText($targetsPath) | ConvertFrom-Json
    $script:selfOwnedPaths = @($json.selfOwned)
    return @($json.targets)
}

# --- M2：target 反查与第三方判定（class：redline > target > system > thirdparty） ---
function Get-TargetServiceRef {
    param([string]$name)
    foreach ($g in $script:allGroups) {
        foreach ($i in @($g.items)) {
            if ($i.type -eq 'service' -and (Test-Pattern -Value $name -Match $i.match -Pattern $i.pattern)) { return $g.id }
        }
    }
    return ''
}

function Get-TargetRunKeyRef {
    param([string]$valueName, [string]$scope)
    foreach ($g in $script:allGroups) {
        foreach ($i in @($g.items)) {
            if ($i.type -ne 'runkey') { continue }
            $isc = if ($i.scope) { $i.scope } else { 'HKCU' }
            if ($isc -ne $scope) { continue }
            if (Test-Pattern -Value $valueName -Match $i.match -Pattern $i.pattern) { return $g.id }
        }
    }
    return ''
}

function Get-TargetTaskRef {
    param($task)
    $full = $task.TaskPath + $task.TaskName
    # selfOwned 优先：自有工具注册的任务不作疑似自建
    foreach ($p in $script:selfOwnedPaths) {
        if ($full -eq $p -or $full -like ($p + '*')) { return 'selfOwned' }
    }
    foreach ($g in $script:allGroups) {
        foreach ($i in @($g.items)) {
            if ($i.type -ne 'task') { continue }
            $field = switch ($i.scope) {
                'taskpath' { 'TaskPath' }
                'taskname' { 'TaskName' }
                default    { 'Full' }
            }
            $v = if ($field -eq 'Full') { $full } else { $task.$field }
            if (Test-Pattern -Value $v -Match $i.match -Pattern $i.pattern) { return $g.id }
        }
    }
    return ''
}

function Get-TargetStartupRef {
    param([string]$name)
    foreach ($g in $script:allGroups) {
        foreach ($i in @($g.items)) {
            if ($i.type -eq 'startup' -and (Test-Pattern -Value $name -Match $i.match -Pattern $i.pattern)) { return $g.id }
        }
    }
    return ''
}

function Get-ServiceClass {
    param($svc)
    foreach ($p in $script:redlineServicePatterns) {
        if ($svc.Name -like ("*{0}*" -f $p)) { return 'redline' }
    }
    if (Get-TargetServiceRef -name $svc.Name) { return 'target' }
    # PathName 常带引号包裹（带参数的服务），剥引号后再判路径
    $path = ([string]$svc.PathName).Trim('"')
    if (-not $path) { return 'unknown' }   # 空路径（per-user 服务残留等）不入基线防噪音
    if ($path -match 'svchost\.exe') { return 'system' }
    if ($path.StartsWith($env:SystemRoot, [StringComparison]::OrdinalIgnoreCase)) { return 'system' }
    # 第三方 = 非 Windows 目录 + 非 svchost 宿主（§3.4 兜底规则）
    return 'thirdparty'
}

function Get-GroupCategory {
    param([string]$id)
    foreach ($g in $script:allGroups) {
        if ($g.id -eq $id) { return $g.category }
    }
    return ''
}

function Get-DiffItemTag {
    param($it)
    if (-not $it.targetRef) { return $it.class }
    switch (Get-GroupCategory -id $it.targetRef) {
        'clean'    { return ('已知清理目标:{0}（走 [2] 清理）' -f $it.targetRef) }
        'watch'    { return ('已知观察项:{0}' -f $it.targetRef) }
        'accepted' { return ('已知接受项:{0}' -f $it.targetRef) }
        default    { return ('{0}:{1}' -f (Get-GroupCategory -id $it.targetRef), $it.targetRef) }
    }
}

function Get-TargetMatches {
    param($item)
    switch ($item.type) {
        'process' {
            # 进程名不含 .exe；兼容配置里写成 xxx.exe 的情况
            $pat = if ($item.match -eq 'regex') { $item.pattern } else { $item.pattern -replace '\.exe$', '' }
            return @(Get-Process | Where-Object { Test-Pattern -Value $_.ProcessName -Match $item.match -Pattern $pat } |
                Select-Object @{ n = 'Ref';  e = { $_ } }, @{ n = 'Name'; e = { $_.ProcessName } })
        }
        'service' {
            return @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
                Where-Object { Test-Pattern -Value $_.Name -Match $item.match -Pattern $item.pattern } |
                Select-Object @{ n = 'Ref';  e = { $_ } }, @{ n = 'Name'; e = { $_.Name } },
                              @{ n = 'State'; e = { $_.State } }, @{ n = 'StartMode'; e = { $_.StartMode } })
        }
        'runkey' {
            $scope  = if ($item.scope) { $item.scope } else { 'HKCU' }
            # scope 拼写校验（审核 P2）：无效 scope 静默无匹配会被误读为已卸载
            $scopeRow = $script:scopeMap[$scope]
            if (-not $scopeRow) {
                Write-Log WARN ('{0}/{1}' -f $item.type, $item.pattern) ('scope 无效：{0}（有效：HKCU/HKLM/HKLM\Wow6432/HKU\.DEFAULT/HKU\S-1-5-18）' -f $scope) '跳过'
                return @()
            }
            $psPath = $scopeRow.ps
            if (-not (Test-Path $psPath)) { return @() }
            $key = Get-Item -Path $psPath
            return @($key.GetValueNames() | Where-Object { Test-Pattern -Value $_ -Match $item.match -Pattern $item.pattern } |
                ForEach-Object {
                    [pscustomobject]@{
                        Name      = $_
                        ValueKind = $key.GetValueKind($_)
                        Data      = [string]$key.GetValue($_)
                        Scope     = $scope
                    }
                })
        }
        'task' {
            # scope: taskpath=按任务文件夹路径匹配 / taskname=按任务名匹配 / 其他=全路径精确段
            $field = switch ($item.scope) {
                'taskpath' { 'TaskPath' }
                'taskname' { 'TaskName' }
                default    { 'Full' }
            }
            return @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
                    $v = if ($field -eq 'Full') { $_.TaskPath + $_.TaskName } else { $_.$field }
                    Test-Pattern -Value $v -Match $item.match -Pattern $item.pattern
                } | Select-Object @{ n = 'Ref'; e = { $_ } }, @{ n = 'Name'; e = { $_.TaskName } })
        }
        'startup' {
            $dirs = @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))
            $hits = @()
            foreach ($dir in $dirs) {
                if (-not (Test-Path $dir)) { continue }
                foreach ($f in @(Get-ChildItem -Path $dir -File -ErrorAction SilentlyContinue)) {
                    if (Test-Pattern -Value $f.Name -Match $item.match -Pattern $item.pattern) {
                        $hits += [pscustomobject]@{ Ref = $f; Name = $f.Name; FullName = $f.FullName; Dir = $dir }
                    }
                }
            }
            return @($hits)
        }
    }
    return @()
}

# ---------- M2：四类自启项全量枚举（只读，docs/开发文档.md §5） ----------
function Get-RunKeyInventory {
    $out = @()
    foreach ($s in $script:runScopes) {
        if (-not (Test-Path $s.ps)) { continue }
        $key = Get-Item -Path $s.ps
        foreach ($vn in $key.GetValueNames()) {
            $data = [string]$key.GetValue($vn)
            # [string] 统一枚举标签：ConvertTo-Json 把 RegistryValueKind 枚举序列化成数字，与实时侧标签比较恒不等（轻审 P2）
            $kind = [string]$key.GetValueKind($vn)
            # 反查 target 时映射回 scopeMap 词表（HKU 跨 hive 用完整 hive 名）
            $cleanScope = if ($s.tag -eq 'HKCU\Run') { 'HKCU' }
                elseif ($s.tag -eq 'HKLM\Wow6432\Run') { 'HKLM\Wow6432' }
                elseif ($s.tag -eq 'HKLM\Run') { 'HKLM' }
                elseif ($s.tag.StartsWith('HKU\.DEFAULT')) { 'HKU\.DEFAULT' }
                elseif ($s.tag.StartsWith('HKU\S-1-5-18')) { 'HKU\S-1-5-18' }
                else { '' }
            $ref = if ($cleanScope) { Get-TargetRunKeyRef -valueName $vn -scope $cleanScope } else { '' }
            $class = 'thirdparty'
            foreach ($p in $script:redlineRunKeyPatterns) {
                if ($vn -like ("*{0}*" -f $p) -or $data -like ("*{0}*" -f $p)) { $class = 'redline'; break }
            }
            if ($class -eq 'thirdparty' -and $data -like ("*{0}\System32*" -f $env:SystemRoot)) { $class = 'system' }
            if ($class -eq 'thirdparty' -and $ref) { $class = 'target' }
            $out += [pscustomobject]@{ kind = 'runkey'; name = $vn; location = $s.tag; command = $data; valueKind = $kind; class = $class; targetRef = $ref }
        }
    }
    return @($out)
}

function Get-ServiceInventory {
    $out = @()
    foreach ($svc in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)) {
        $delayed = $false
        $rk = Get-ItemProperty -Path ("HKLM:\SYSTEM\CurrentControlSet\Services\{0}" -f $svc.Name) -Name DelayedAutostart -ErrorAction SilentlyContinue
        if ($rk -and $rk.DelayedAutostart -eq 1) { $delayed = $true }
        $out += [pscustomobject]@{
            kind        = 'service'
            name        = $svc.Name
            displayName = $svc.DisplayName
            location    = ''
            command     = [string]$svc.PathName
            state       = [string]$svc.State
            startMode   = [string]$svc.StartMode
            delayed     = $delayed
            class       = (Get-ServiceClass -svc $svc)
            targetRef   = (Get-TargetServiceRef -name $svc.Name)
        }
    }
    return @($out)
}

function Get-TaskInventory {
    $out = @()
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft*' })) {
        $ref = Get-TargetTaskRef -task $t
        $class = if ($ref -eq 'selfOwned') { 'selfOwned' } elseif ($ref) { 'target' } else { 'thirdparty' }
        $trig = (@($t.Triggers | ForEach-Object { $_.CimClass.CimClassName -replace '^MSFT_Task', '' -replace 'Trigger$', '' }) -join ',')
        $act = (@($t.Actions | ForEach-Object { (([string]$_.Execute) + ' ' + [string]$_.Arguments).Trim() }) -join ' ; ')
        $out += [pscustomobject]@{
            kind      = 'task'
            name      = ($t.TaskPath + $t.TaskName)
            location  = $t.TaskPath
            command   = $act
            state     = [string]$t.State
            triggers  = $trig
            hidden    = [bool]$t.Settings.Hidden
            class     = $class
            targetRef = $ref
        }
    }
    return @($out)
}

function Get-StartupFolderInventory {
    $out = @()
    $sh = New-Object -ComObject WScript.Shell
    foreach ($dir in @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))) {
        if (-not (Test-Path $dir)) { continue }
        foreach ($f in @(Get-ChildItem -Path $dir -ErrorAction SilentlyContinue)) {
            $target = ''
            if ($f.Extension -eq '.lnk') {
                # .lnk 目标解析（§5 P2 采纳项）
                try {
                    $lnk = $sh.CreateShortcut($f.FullName)
                    $target = (([string]$lnk.TargetPath) + ' ' + [string]$lnk.Arguments).Trim()
                } catch {
                    $target = ('<解析失败: ' + $_.Exception.Message + '>')
                }
            } else {
                $target = $f.FullName
            }
            $ref = Get-TargetStartupRef -name $f.Name
            $class = if ($ref) { 'target' } else { 'thirdparty' }
            $out += [pscustomobject]@{ kind = 'startup'; name = $f.Name; location = $dir; command = $target; class = $class; targetRef = $ref }
        }
    }
    return @($out)
}

function Get-AutoStartInventory {
    $svcs   = @(Get-ServiceInventory)
    $keys   = @(Get-RunKeyInventory)
    $tasks  = @(Get-TaskInventory)
    $starts = @(Get-StartupFolderInventory)
    # 基线范围（§5）：服务只收第三方+target；Run 键/任务/启动文件夹全量
    $items = @($svcs | Where-Object { $_.class -in @('thirdparty', 'target') }) + $keys + $tasks + $starts
    [pscustomobject]@{ services = $svcs; runKeys = $keys; tasks = $tasks; startupFolders = $starts; items = $items }
}

function Show-InventorySummary {
    param($inv)
    Write-Host ''
    Write-Host '===== 自启项全量快照（M2 枚举，只读）====='
    $svcs = @($inv.services)
    $stat = (@($svcs | Group-Object class) | ForEach-Object { '{0}:{1}' -f $_.Name, $_.Count }) -join ' '
    Write-Host ("[服务] 共 {0}（{1}）" -f $svcs.Count, $stat)
    foreach ($s in @($svcs | Where-Object { $_.class -in @('thirdparty', 'target') })) {
        $dl = ''; if ($s.delayed) { $dl = '+delayed' }
        Write-Host ('  {0}  {1}  [{2}/{3}{4}]' -f $s.class, $s.name, $s.state, $s.startMode, $dl)
        Write-Host ('        {0}' -f $s.command)
    }
    Write-Host ("[Run 键] 共 {0} 值" -f @($inv.runKeys).Count)
    foreach ($k in @($inv.runKeys)) {
        $d = $k.command
        if ($d.Length -gt 80) { $d = $d.Substring(0, 80) + '…' }
        Write-Host ('  [{0}] ({1}) {2} = {3}' -f $k.location, $k.class, $k.name, $d)
    }
    Write-Host ("[计划任务·非Microsoft] 共 {0}" -f @($inv.tasks).Count)
    foreach ($t in @($inv.tasks)) {
        Write-Host ('  ({0}) {1}  [{2}] hidden={3} triggers={4}' -f $t.class, $t.name, $t.state, $t.hidden, $t.triggers)
        if ($t.command) {
            $c = $t.command
            if ($c.Length -gt 80) { $c = $c.Substring(0, 80) + '…' }
            Write-Host ('        {0}' -f $c)
        }
    }
    Write-Host ("[启动文件夹] 共 {0}" -f @($inv.startupFolders).Count)
    foreach ($f in @($inv.startupFolders)) { Write-Host ('  {0} = {1}' -f $f.name, $f.command) }
    Write-Log INFO '快照' '枚举完成' ('服务 {0} / Run键 {1} / 任务 {2} / 启动文件夹 {3}' -f $svcs.Count, @($inv.runKeys).Count, @($inv.tasks).Count, @($inv.startupFolders).Count)
}

function New-Baseline {
    param($inv)
    $dataDir = Join-Path $repoRoot 'data'
    if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
    $path = Join-Path $dataDir 'baseline.json'
    # 注意：PS 5.1 ConvertTo-Json 对单元素数组会降级为对象——M3 读取侧一律 @($json.items) 兜底
    $doc = [pscustomobject]@{
        generatedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        machine     = $env:COMPUTERNAME
        generator   = 'MyTools 流氓后台防复活脚本'
        items       = @($inv.items)
    }
    # 无 BOM 落盘（审核 P2-1：PS 5.1 Out-File utf8 带 BOM，违反 json 仓库约定）
    $jsonText = $doc | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText($path, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log PASS 'baseline' '基线落盘' ('{0} 项 -> {1}' -f @($inv.items).Count, $path)
    Write-Host ('基线已写入：{0}（{1} 项）' -f $path, @($inv.items).Count)
}

# ---------- M3：基线 diff（新增/消失/变化）+ 一键禁用 ----------
# 比对字段（§6：命令/档位/触发器/Hidden + 审核补充：值类型/delayed 标记；不比 state 防按启停噪音）
$script:diffFields = @('command', 'startMode', 'triggers', 'hidden', 'valueKind', 'delayed')

function Get-ItemIdentity {
    param($it)
    return ('{0}|{1}|{2}' -f $it.kind, $it.location, $it.name)
}

function Get-DiffResult {
    param($inv)
    if (-not (Test-Path $script:baselinePath)) { return $null }
    $b = [IO.File]::ReadAllText($script:baselinePath) | ConvertFrom-Json
    $baseMap = @{}
    foreach ($it in @($b.items)) { $baseMap[(Get-ItemIdentity $it)] = $it }
    $curMap = @{}
    foreach ($it in @($inv.items)) { $curMap[(Get-ItemIdentity $it)] = $it }
    $added = @(); $removed = @(); $changed = @()
    foreach ($it in @($inv.items)) {
        $k = Get-ItemIdentity $it
        if (-not $baseMap.ContainsKey($k)) { $added += $it; continue }
        $o = $baseMap[$k]
        $diffs = @()
        foreach ($f in $script:diffFields) {
            $ov = [string]$o.$f
            $nv = [string]$it.$f
            if ($ov -ne $nv) { $diffs += ('{0}: {1} -> {2}' -f $f, $ov, $nv) }
        }
        if ($diffs.Count -gt 0) { $changed += [pscustomobject]@{ item = $it; detail = ($diffs -join '; ') } }
    }
    foreach ($it in @($b.items)) {
        if (-not $curMap.ContainsKey((Get-ItemIdentity $it))) { $removed += $it }
    }
    [pscustomobject]@{ baseline = $b; added = @($added); removed = @($removed); changed = @($changed) }
}

function Show-DiffReport {
    param($inv)
    $d = Get-DiffResult $inv
    if (-not $d) {
        Write-Host ''
        Write-Host '（无基线文件：先运行 [3] 更新基线，diff 防复活检测才生效）'
        return
    }
    Write-Host ''
    Write-Host ('===== 基线 diff（基线 {0}，{1} 项）=====' -f $d.baseline.generatedAt, @($d.baseline.items).Count)
    $a = @($d.added); $r = @($d.removed); $c = @($d.changed)
    if ($a.Count -eq 0 -and $r.Count -eq 0 -and $c.Count -eq 0) {
        Write-Host '与基线一致：无新增 / 消失 / 变化。'
        Write-Log PASS 'diff' '对比' '无新增/消失/变化'
        return
    }
    if ($a.Count -gt 0) {
        Write-Host ('[新增] 疑似自建 {0} 项：' -f $a.Count)
        $n = 0
        foreach ($it in $a) {
            $n++
            $cmd = [string]$it.command
            if ($cmd.Length -gt 70) { $cmd = $cmd.Substring(0, 70) + '…' }
            Write-Host ('  {0}. [{1}] {2}  {3}  ({4})' -f $n, $it.kind, $it.name, $cmd, (Get-DiffItemTag $it))
        }
        Write-Host '  → 处置：菜单 [4]（一键禁用，序号选择）；已知清理目标建议用 [2] 清理'
    }
    if ($r.Count -gt 0) {
        Write-Host ('[消失] {0} 项（信息性，可能为手动清理）：' -f $r.Count)
        foreach ($it in $r) { Write-Host ('  - [{0}] {1}' -f $it.kind, $it.name) }
    }
    if ($c.Count -gt 0) {
        Write-Host ('[变化] {0} 项：' -f $c.Count)
        foreach ($ch in $c) {
            $note = if ($ch.item.targetRef -eq 'selfOwned') { '（自有工具，仅提示）' }
                else { switch (Get-GroupCategory -id $ch.item.targetRef) {
                    'clean'    { '（已知清理目标，[2] 清理后即消失）' }
                    'watch'    { '（已知观察项，仅提示）' }
                    'accepted' { '（已知接受项，仅提示）' }
                    default    { '（疑似漂移/篡改）' }
                } }
            Write-Host ('  - [{0}] {1}  {2}{3}' -f $ch.item.kind, $ch.item.name, $ch.detail, $note)
        }
    }
    Write-Log INFO 'diff' '对比' ('新增 {0} / 消失 {1} / 变化 {2}' -f $a.Count, $r.Count, $c.Count)
}

function Show-WatchDrift {
    # 档位漂移检测（M4）：watch 组 expected vs 实际（独立于基线 diff，捕捉基线生成前/固化后的漂移）
    $watchGroups = @($script:allGroups | Where-Object { $_.category -eq 'watch' })
    if ($watchGroups.Count -eq 0) { return }
    Write-Host ''
    Write-Host '===== watch 档位漂移检测（期望 vs 实际）====='
    $dev = 0
    $checked = 0
    foreach ($g in $watchGroups) {
        foreach ($item in @($g.items)) {
            if (-not $item.expected) { continue }   # 无 expected 的项只做归属标注，出现/变化走 diff
            $ms = @(Get-TargetMatches $item)
            if ($ms.Count -eq 0) {
                Write-Log INFO ('watch/{0}/{1}' -f $g.id, $item.pattern) '检查' '无匹配（可能已卸载）'
                continue
            }
            foreach ($m in $ms) {
                $checked++
                $issues = @()
                $expMode = $item.expected.startMode
                $expState = $item.expected.state
                if ($expMode -and ([string]$m.StartMode) -ne $expMode) { $issues += ('档位 {0} ≠ 期望 {1}' -f $m.StartMode, $expMode) }
                if ($expState -and ([string]$m.State) -ne $expState) { $issues += ('状态 {0} ≠ 期望 {1}' -f $m.State, $expState) }
                if ($issues.Count -gt 0) {
                    $dev++
                    Write-Log WARN ('watch/{0}/{1}' -f $g.id, $m.Name) '漂移' ($issues -join '; ')
                    Write-Host ('  ⚠ {0}  [{1}/{2}]  {3}' -f $m.Name, $m.State, $m.StartMode, ($issues -join '; '))
                }
            }
        }
    }
    if ($dev -eq 0) {
        Write-Host ('  已检 {0} 项，全部符合期望档位。' -f $checked)
        Write-Log PASS 'watch' '漂移检测' ('{0} 项全部符合期望' -f $checked)
    } else {
        Write-Host ('  {0} 项偏离期望档位。恢复用 sc.exe config <名> start= <期望档位>（Manual 档参数是 demand）。' -f $dev)
        Write-Log WARN 'watch' '漂移检测' ('{0} 项偏离期望档位' -f $dev)
    }
}

function Invoke-DisableNewItems {
    param([bool]$assumeYes)
    if (-not (Test-IsAdmin)) {
        Write-Log WARN '环境' '非管理员' '服务禁用（sc.exe config）会失败，其余类型可处理'
    }
    $inv = Get-AutoStartInventory
    $d = Get-DiffResult $inv
    if (-not $d) { Write-Host '无基线文件，先运行 [3] 更新基线。'; Write-Log WARN 'disable' '前置' '无基线'; return }
    # 只处置「新增」；可禁用类型：runkey（备份后删值）/ task（Disable 可逆）/ service（sc.exe disabled 可逆）；startup 只报
    # 红线命中项直接剔除（审核 P1-2）；-Yes/'a' 自动处置只限无归属或 clean 组项——watch/accepted 标签项仅交互序号可及
    $cands = @()
    $n = 0
    foreach ($it in @($d.added)) {
        $n++
        $rhit = Test-RedlineHit -kind $it.kind -name $it.name -data ([string]$it.command)
        if ($rhit) {
            Write-Log WARN ('disable/{0}/{1}' -f $it.kind, $it.name) '红线命中，剔除出处置候选' $rhit
            continue
        }
        $cat = Get-GroupCategory -id $it.targetRef
        $isManualTarget = $false
        if ($it.kind -eq 'service' -and $cat -eq 'clean') {
            foreach ($g in @($script:allGroups | Where-Object { $_.id -eq $it.targetRef })) {
                foreach ($ti in @($g.items)) {
                    if ($ti.type -eq 'service' -and (Test-Pattern -Value $it.name -Match $ti.match -Pattern $ti.pattern) -and $ti.action -eq 'manual') {
                        $isManualTarget = $true; break
                    }
                }
                if ($isManualTarget) { break }
            }
        }
        $auto = ($it.kind -in @('runkey', 'task', 'service')) -and ((-not $it.targetRef) -or $cat -eq 'clean') -and (-not $isManualTarget)
        $cands += [pscustomobject]@{ no = $n; item = $it; disableable = ($it.kind -in @('runkey', 'task', 'service')); auto = $auto }
    }
    if ($cands.Count -eq 0) { Write-Host '无新增疑似自建项。'; Write-Log PASS 'disable' '检查' '无新增项'; return }
    Write-Host ''
    Write-Host ('[处置新增项] 共 {0} 项：' -f $cands.Count)
    foreach ($c in $cands) {
        $cmd = [string]$c.item.command
        if ($cmd.Length -gt 70) { $cmd = $cmd.Substring(0, 70) + '…' }
        $how = if (-not $c.disableable) { '仅报告（建议手动处理）' } elseif ($c.auto) { '可自动禁用' } else { '可禁用（已知观察/接受项，仅序号选择可及）' }
        Write-Host ('  {0}. [{1}] {2}  {3}  ({4})  <{5}>' -f $c.no, $c.item.kind, $c.item.name, $cmd, (Get-DiffItemTag $c.item), $how)
    }
    # 序号选择（用户 2026-12-23 决策：菜单序号选择）
    $picked = @()
    if ($assumeYes) {
        $picked = @($cands | Where-Object { $_.auto })
        Write-Log WARN 'disable' '选择' ('-Yes：自动处置无归属/clean 组可禁用项 {0} 个（已知观察/接受项不在自动范围）' -f $picked.Count)
    } else {
        $inp = (Read-Host '输入要禁用的序号（逗号分隔如 1,3；a=全部自动可处置项；回车=取消）').Trim()
        if (-not $inp) { Write-Log INFO 'disable' '选择' '用户取消'; return }
        if ($inp -eq 'a') {
            $picked = @($cands | Where-Object { $_.auto })
        } else {
            foreach ($tok in ($inp -split '[,\s]+')) {
                $num = 0
                if ([int]::TryParse($tok, [ref]$num)) {
                    $hit = @($cands | Where-Object { $_.no -eq $num -and $_.disableable })
                    if ($hit.Count -gt 0) { $picked += $hit[0] }
                    else { Write-Log WARN 'disable' ('序号 {0}' -f $tok) '无效或不可禁用，跳过' }
                }
            }
        }
    }
    if ($picked.Count -eq 0) { Write-Host '未选中任何可禁用项。'; return }
    foreach ($p in $picked) { Invoke-DisableItem $p.item }
    Write-Host ('处置完成（{0} 项）。固化现状请运行 [3] 更新基线。' -f $picked.Count)
}

function Invoke-DisableItem {
    param($it)
    # 红线终检（审核 P1-2）：动作层硬保护
    $rhit = Test-RedlineHit -kind $it.kind -name $it.name -data ([string]$it.command)
    if ($rhit) { Write-Log ERROR ('{0}/{1}' -f $it.kind, $it.name) '红线终检拒绝处置' $rhit; return }
    switch ($it.kind) {
        'runkey' {
            # Run 键无禁用语义：证据导出后删值，恢复靠证据重写（§6/§7）
            $scopeRow = @($script:runScopes | Where-Object { $_.tag -eq $it.location })[0]
            if (-not $scopeRow) { Write-Log ERROR ('runkey/{0}' -f $it.name) '定位 scope 失败' $it.location; return }
            Ensure-EvidenceDir
            $locTag = $it.location -replace '\\', '_'
            $base = Get-SafeFileName $it.name
            $regFile = Join-Path $script:evidenceDir ('disable-runkey-{0}-{1}.reg' -f $locTag, $base)
            $null = reg export $scopeRow.reg $regFile /y 2>&1
            $txtFile = Join-Path $script:evidenceDir ('disable-runkey-{0}-{1}.txt' -f $locTag, $base)
            @("KEY=$($scopeRow.reg)", "NAME=$($it.name)", "DATA=$($it.command)") |
                Out-File -FilePath $txtFile -Encoding utf8
            Write-Log INFO ('runkey/{0}' -f $it.name) '禁用=备份+删值' ("evidence={0}" -f $txtFile)
            try {
                Remove-ItemProperty -Path $scopeRow.ps -Name $it.name -Force -ErrorAction Stop
                Write-Log PASS $it.name 'Remove-ItemProperty' 'OK（回滚：按证据 txt 的 DATA= 重写）'
            } catch {
                Write-Log ERROR $it.name 'Remove-ItemProperty' $_.Exception.Message
            }
        }
        'task' {
            # Disable 可逆（Enable-ScheduledTask）；TaskPath 尾部自带 '\'；name=TaskPath+TaskName
            $tn = [string]$it.name
            if (-not $tn.StartsWith($it.location)) { Write-Log ERROR ('task/{0}' -f $tn) '路径前缀不匹配' $it.location; return }
            $nameOnly = $tn.Substring($it.location.Length)
            try {
                Disable-ScheduledTask -TaskPath $it.location -TaskName $nameOnly -ErrorAction Stop | Out-Null
                Write-Log PASS ('task/{0}' -f $tn) 'Disable-ScheduledTask' 'OK（可逆：Enable-ScheduledTask）'
            } catch {
                Write-Log ERROR $tn 'Disable-ScheduledTask' $_.Exception.Message
            }
        }
        'service' {
            # 一律 sc.exe（裸 sc 是 Set-Content 别名）；禁用可逆（start= demand/auto 恢复）
            Ensure-EvidenceDir
            $safe = Get-SafeFileName $it.name
            $qc = Join-Path $script:evidenceDir ('disable-svc-{0}.qc.txt' -f $safe)
            sc.exe qc $it.name | Out-File -FilePath $qc -Encoding utf8
            Write-Log INFO ('service/{0}' -f $it.name) '禁用=改 Disabled（可逆）' ("evidence={0}" -f $qc)
            $out = sc.exe config $it.name start= disabled 2>&1
            Write-Log INFO $it.name 'sc.exe config start= disabled' ($out -join ' ')
        }
        'startup' {
            Write-Log WARN ('startup/{0}' -f $it.name) '仅报告' ('位置 {0}，建议手动处理' -f $it.location)
        }
    }
}

function Show-Report {
    param($groups)
    $total = 0
    foreach ($g in $groups) {
        Write-Host ''
        Write-Host ('===== [{0}] {1} —— {2} =====' -f $g.category, $g.id, $g.notes)
        foreach ($item in $g.items) {
            # 调用点强制 @()：函数 return 的单元素数组会被管线展开成标量，其 .Count 在 PS 5.1 下为 $null
            $ms = @(Get-TargetMatches $item)
            $total += $ms.Count
            if ($ms.Count -eq 0) {
                Write-Log INFO ('{0}/{1}/{2}' -f $g.id, $item.type, $item.pattern) '枚举' '无匹配'
                continue
            }
            foreach ($m in $ms) {
                switch ($item.type) {
                    'process' { Write-Host ('  进程  {0}  PID={1}  WS={2}MB' -f $m.Name, $m.Ref.Id, [math]::Round($m.Ref.WorkingSet64 / 1MB)) }
                    'service' { Write-Host ('  服务  {0}  [{1}/{2}]' -f $m.Name, $m.State, $m.StartMode) }
                    'runkey'  {
                        $d = $m.Data
                        if ($d.Length -gt 90) { $d = $d.Substring(0, 90) + '…' }
                        Write-Host ('  Run键 [{0}]  {1} = {2}' -f $m.Scope, $m.Name, $d)
                    }
                    'task'    { Write-Host ('  任务  {0}{1}  [{2}]' -f $m.Ref.TaskPath, $m.Ref.TaskName, $m.Ref.State) }
                    'startup' { Write-Host ('  启动项 {0}  ({1})' -f $m.Name, $m.Dir) }
                }
                Write-Log INFO ('{0}/{1}/{2}' -f $g.id, $item.type, $m.Name) '枚举' '命中'
            }
        }
    }
    Write-Host ''
    Write-Host ('报告完成：targets 命中 {0} 项（只读，未做任何处置）。' -f $total)
    Write-Log INFO '报告' '完成' ('targets 命中 {0} 项，只读' -f $total)
    # M2：四类自启项全量快照摘要 + M3：基线 diff + M4：档位漂移检测
    $inv = Get-AutoStartInventory
    Show-InventorySummary $inv
    Show-DiffReport $inv
    Show-WatchDrift
}

function Invoke-CleanItem {
    param($item, $m, [string]$groupId)
    # 红线终检（审核 P1-2）：动作层硬保护——防 targets 配置被改出含红线对象的组合
    $rhit = Test-RedlineHit -kind $item.type -name $m.Name -data ([string]$m.Data)
    if ($rhit) { Write-Log ERROR ('{0}/{1}/{2}' -f $groupId, $item.type, $m.Name) '红线终检拒绝处置' $rhit; return }
    switch ($item.type) {
        'process' {
            try {
                Stop-Process -Id $m.Ref.Id -Force -ErrorAction Stop
                Write-Log INFO ('{0}/process/{1}' -f $groupId, $m.Name) '结束进程' ('PID {0} OK' -f $m.Ref.Id)
            } catch {
                Write-Log ERROR ('{0}/process/{1}' -f $groupId, $m.Name) '结束进程' $_.Exception.Message
            }
        }
        'task' {
            $full = $m.Ref.TaskPath + $m.Ref.TaskName
            Ensure-EvidenceDir
            $evFile = Join-Path $script:evidenceDir ('task-{0}.xml' -f (Get-SafeFileName $full))
            # 证据：任务 XML（含 Hidden/触发器/Principal）；回滚 schtasks /create 必须带 /tn（XML 不含任务名）
            schtasks /query /tn $full /xml 2>$null | Out-File -FilePath $evFile -Encoding utf8
            Write-Log INFO ('{0}/task/{1}' -f $groupId, $full) '删除任务' ("evidence={0}" -f $evFile)
            $out = schtasks /delete /tn $full /f 2>&1
            Write-Log INFO $full 'schtasks /delete' ($out -join ' ')
        }
        'runkey' {
            $scope = if ($item.scope) { $item.scope } else { 'HKCU' }
            $map   = $script:scopeMap[$scope]
            $scopeTag = $scope -replace '\\', '_'
            $base  = Get-SafeFileName $m.Name
            Ensure-EvidenceDir
            # 证据 1：整键 reg export（reg.exe 只能整键导出）
            $regFile = Join-Path $script:evidenceDir ('runkey-{0}-{1}.reg' -f $scopeTag, $base)
            $null = reg export $map.reg $regFile /y 2>&1
            # 证据 2：单值名/类型/数据（DATA= 行是回滚依据）
            $txtFile = Join-Path $script:evidenceDir ('runkey-{0}-{1}.txt' -f $scopeTag, $base)
            @("KEY=$($map.reg)", "NAME=$($m.Name)", "TYPE=$($m.ValueKind)", "DATA=$($m.Data)") |
                Out-File -FilePath $txtFile -Encoding utf8
            Write-Log INFO ('{0}/runkey/{1}' -f $groupId, $m.Name) '删除 Run 键值' ("evidence={0}" -f $txtFile)
            try {
                Remove-ItemProperty -Path $map.ps -Name $m.Name -Force -ErrorAction Stop
                Write-Log INFO $m.Name 'Remove-ItemProperty' 'OK'
            } catch {
                Write-Log ERROR $m.Name 'Remove-ItemProperty' $_.Exception.Message
            }
        }
        'startup' {
            Ensure-EvidenceDir
            $scopeTag = if ($m.Dir -eq [Environment]::GetFolderPath('CommonStartup')) { 'common' } else { 'user' }
            $bak = Join-Path $script:evidenceDir ('startup-{0}-{1}' -f $scopeTag, (Get-SafeFileName $m.Name))
            try {
                Copy-Item -LiteralPath $m.FullName -Destination $bak -Force -ErrorAction Stop
            } catch {
                Write-Log ERROR ('{0}/startup/{1}' -f $groupId, $m.Name) '备份失败，中止删除' $_.Exception.Message
                return
            }
            Write-Log INFO ('{0}/startup/{1}' -f $groupId, $m.Name) ('备份并删除启动文件夹项（dir={0}）' -f $m.Dir) ("evidence={0}" -f $bak)
            try {
                Remove-Item -LiteralPath $m.FullName -Force -ErrorAction Stop
                Write-Log INFO $m.Name 'Remove-Item' 'OK'
            } catch {
                Write-Log ERROR $m.Name 'Remove-Item' $_.Exception.Message
            }
        }
        'service' {
            $name = $m.Name
            $action = if ($item.action) { $item.action } else { 'delete' }
            if ($action -notin @('delete', 'disable', 'manual')) {
                Write-Log ERROR ('{0}/service/{1}' -f $groupId, $name) ('未知处置动作={0}，跳过' -f $action) ''
                return
            }
            $safe = Get-SafeFileName $name
            Ensure-EvidenceDir
            # 证据：qc（重建依据）+ query + qfailure（失败动作不在 qc 输出内）；一律 sc.exe
            $qc = Join-Path $script:evidenceDir ('svc-{0}.qc.txt' -f $safe)
            sc.exe qc $name       | Out-File -FilePath $qc -Encoding utf8
            sc.exe query $name    | Out-File -FilePath (Join-Path $script:evidenceDir ('svc-{0}.query.txt' -f $safe)) -Encoding utf8
            sc.exe qfailure $name | Out-File -FilePath (Join-Path $script:evidenceDir ('svc-{0}.qfailure.txt' -f $safe)) -Encoding utf8
            Write-Log INFO ('{0}/service/{1}' -f $groupId, $name) ('处置动作={0}' -f $action) ("evidence={0}" -f $qc)
            $null = sc.exe stop $name 2>&1
            Start-Sleep -Seconds 1
            if ($action -eq 'disable') {
                $out = sc.exe config $name start= disabled 2>&1
                Write-Log INFO $name 'sc.exe config start= disabled' ($out -join ' ')
            } elseif ($action -eq 'manual') {
                $out = sc.exe config $name start= demand 2>&1
                Write-Log INFO $name 'sc.exe config start= demand' ($out -join ' ')
            } else {
                $out = sc.exe delete $name 2>&1
                Write-Log INFO $name 'sc.exe delete' ($out -join ' ')
            }
        }
    }
}

function Invoke-CleanGroup {
    param($group, [bool]$assumeYes = $true)
    # 固定顺序：先杀进程防自检重建（机制 1）→ 任务 → Run 键 → 启动文件夹 → 服务
    foreach ($t in @('process', 'task', 'runkey', 'startup', 'service')) {
        foreach ($item in @($group.items | Where-Object { $_.type -eq $t })) {
            # 同上：调用点强制 @() 防单元素展开（否则 .Count 为 $null）
            $ms = @(Get-TargetMatches $item)
            foreach ($m in $ms) {
                Invoke-CleanItem -item $item -m $m -groupId $group.id
            }
        }
    }
}

function Invoke-MainFlow {
    param([string]$m, [bool]$assumeYes, [string]$groupFilter = '')
    $groups = $script:allGroups
    switch ($m) {
        'Report' { Show-Report $groups }
        'Clean' {
            if (-not (Test-IsAdmin)) {
                Write-Log WARN '环境' '非管理员运行' '服务级操作（stop/config/delete）会失败，仅当前用户级对象可处理'
            }
            # 分类纪律：只处置 clean 组；accepted/watch 组绝不进入清理（§3）
            $cleanGroups = @($groups | Where-Object { $_.category -eq 'clean' })
            # -Groups：只清指定组（逗号分隔 id），供定向清理与验收使用；watch/accepted 组 id 非法，告警并忽略
            if ($groupFilter) {
                $wanted = @($groupFilter -split '[,\s]+' | Where-Object { $_ })
                $cleanGroups = @($cleanGroups | Where-Object { $wanted -contains $_.id })
                $matchedIds = @($cleanGroups | ForEach-Object { $_.id })
                $missed = @($wanted | Where-Object { $_ -notin $matchedIds })
                if ($missed.Count -gt 0) {
                    Write-Log WARN 'clean' '组过滤' ('以下组不在 clean 类、已忽略：{0}' -f ($missed -join ','))
                }
                Write-Log INFO 'clean' '组过滤' ('-Groups={0} → {1}' -f $groupFilter, ($matchedIds -join ','))
            }
            foreach ($g in $cleanGroups) {
                if ($g.id -eq 'wps' -and -not $assumeYes) {
                    $wpsDocs = @(Get-Process -Name 'wps', 'et', 'wpp', 'wpspdf' -ErrorAction SilentlyContinue)
                    if ($wpsDocs.Count -gt 0) {
                        $r = Read-Host '检测到 WPS 文档进程运行中，请确认文档已保存（y=继续清理 WPS / 其他=仅跳过 WPS 组）'
                        if ($r -ne 'y') {
                            Write-Log INFO $g.id '清理' '用户跳过（WPS 文档进程运行中）'
                            continue
                        }
                    }
                }
                Invoke-CleanGroup -group $g -assumeYes $true
            }
            Write-Host ('清理完成。日志：{0}' -f $logPath)
        }
        'UpdateBaseline' {
            $inv = Get-AutoStartInventory
            Show-InventorySummary $inv
            New-Baseline $inv
        }
        'Disable' { Invoke-DisableNewItems -assumeYes $assumeYes }
    }
}

function Invoke-SelfTest {
    # M1 验收：植入测试 Run 键 → 走真实清理管线（仅测试组，不触碰真实目标）→ 验证删除 → 从证据文件回滚 → 验证还原 → 复删清场
    $script:selfTestPass = $true
    Write-Log INFO 'selftest' '开始' '植入 → 清理 → 验证删除 → 证据回滚 → 复删'
    $scope  = 'HKCU'
    $psPath = $script:scopeMap[$scope].ps
    $name   = 'ZCodeM1SelfTest'
    $data   = '"C:\Windows\System32\notepad.exe" /zcode-m1-selftest'

    Remove-ItemProperty -Path $psPath -Name $name -ErrorAction SilentlyContinue
    New-ItemProperty -Path $psPath -Name $name -Value $data -PropertyType String -Force | Out-Null
    Write-Log INFO ('selftest/{0}' -f $name) '植入测试键' $data

    $group = [pscustomobject]@{
        id       = 'selftest'
        category = 'clean'
        notes    = 'M1 验收测试组'
        items    = @([pscustomobject]@{ type = 'runkey'; match = 'exact'; pattern = $name; scope = $scope })
    }
    Invoke-CleanGroup -group $group -assumeYes $true

    # 1) 验证已删除
    $gone = -not @((Get-Item -Path $psPath).GetValueNames()).Contains($name)
    if ($gone) {
        Write-Log PASS ('selftest/{0}' -f $name) '验证删除' '值已不存在'
    } else {
        $script:selfTestPass = $false
        Write-Log ERROR ('selftest/{0}' -f $name) '验证删除' '值仍在，清理失败'
    }

    # 2) 从证据文件回滚
    $txtFile = Join-Path $script:evidenceDir ('runkey-{0}-{1}.txt' -f $scope, $name)
    if (-not (Test-Path $txtFile)) {
        $script:selfTestPass = $false
        Write-Log ERROR 'selftest' '证据检查' ('缺失 {0}' -f $txtFile)
    } else {
        $dataLine = ((Get-Content -Path $txtFile) | Where-Object { $_ -like 'DATA=*' }) -replace '^DATA=', ''
        New-ItemProperty -Path $psPath -Name $name -Value $dataLine -PropertyType String -Force | Out-Null
        $restored = ([string](Get-Item -Path $psPath).GetValue($name)) -eq $data
        if ($restored) {
            Write-Log PASS ('selftest/{0}' -f $name) '证据回滚' '值已按 DATA= 还原且数据一致'
        } else {
            $script:selfTestPass = $false
            Write-Log ERROR ('selftest/{0}' -f $name) '证据回滚' '还原后数据不一致'
        }
        # 3) 复删清场（测试键不留系统）
        Remove-ItemProperty -Path $psPath -Name $name -Force
        Write-Log INFO ('selftest/{0}' -f $name) '复删清场' '测试键已移除，系统恢复原状'
    }

    if ($script:selfTestPass) {
        Write-Host ''
        Write-Host 'SELFTEST PASS：植入 → 清理 → 验证 → 回滚 → 清场 全链路通过。' -ForegroundColor Green
        Write-Log PASS 'selftest' '结论' 'PASS'
        exit 0
    } else {
        Write-Host ''
        Write-Host 'SELFTEST FAIL：见日志。' -ForegroundColor Red
        Write-Log ERROR 'selftest' '结论' 'FAIL'
        exit 1
    }
}

# ============================ 入口 ============================
foreach ($d in @($logDir, $backupRoot)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}
Write-Log INFO '会话' '启动' ('Mode={0} Yes={1} SelfTest={2} Admin={3} 日志={4}' -f $Mode, [bool]$Yes, [bool]$SelfTest, (Test-IsAdmin), $logPath)
# 全局加载 targets（分类器反查与各流程共用；@() 防单组展开成标量）
$script:allGroups = @(Get-TargetGroups)

if ($SelfTest) {
    Invoke-SelfTest
}
elseif (-not $Mode) {
    while ($true) {
        Write-Host ''
        Write-Host '===== 流氓后台防复活（M4）====='
        Write-Host ' [1] 报告（只读）   [2] 一键清理（含证据导出）   [3] 更新基线   [4] 处置新增项（一键禁用）   [0] 退出'
        $sel = Read-Host '选择'
        switch ($sel) {
            '1' { Invoke-MainFlow -m 'Report' -assumeYes $false }
            '2' { Invoke-MainFlow -m 'Clean'  -assumeYes $false }
            '3' { Invoke-MainFlow -m 'UpdateBaseline' -assumeYes $true }
            '4' { Invoke-MainFlow -m 'Disable' -assumeYes $false }
            '0' { break }
        }
        if ($sel -eq '0') { break }
    }
}
else {
    Invoke-MainFlow -m $Mode -assumeYes ([bool]$Yes) -groupFilter $Groups
}

Write-Log INFO '会话' '结束' $logPath
