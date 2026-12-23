# ============================================================
# 流氓后台防复活脚本 · 主逻辑
# 设计与里程碑见 docs/开发文档.md；本文件必须 UTF-8 with BOM + CRLF（PS 5.1 硬规矩）
# M1 范围：targets.json 驱动 / Report 只读 / Clean 含证据导出 / SelfTest 清理+回滚演练
# 硬规矩：ps1 内操作服务一律 sc.exe（裸 sc 是 Set-Content 别名）
# ============================================================
#requires -Version 5.1
param(
    [ValidateSet('Report', 'Clean', 'UpdateBaseline')]
    [string]$Mode,
    [switch]$Yes,
    [switch]$SelfTest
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

# Run 键 scope 映射（ps = PowerShell 提供器路径；reg = reg.exe 路径）
$script:scopeMap = @{
    'HKCU'         = @{ ps = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKLM'         = @{ ps = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKU\.DEFAULT' = @{ ps = 'Registry::HKEY_USERS\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\.DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run' }
    'HKU\S-1-5-18' = @{ ps = 'Registry::HKEY_USERS\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run'; reg = 'HKU\S-1-5-18\Software\Microsoft\Windows\CurrentVersion\Run' }
}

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

function Get-TargetGroups {
    if (-not (Test-Path $targetsPath)) { throw ("targets.json 不存在：{0}" -f $targetsPath) }
    # UTF-8 无 BOM 必须 ReadAllText（默认按 UTF-8 读）；json 不带 BOM 是仓库约定
    $json = [IO.File]::ReadAllText($targetsPath) | ConvertFrom-Json
    return @($json.targets)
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
            $psPath = $script:scopeMap[$scope].ps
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
    }
    return @()
}

function Show-Report {
    param($groups)
    $total = 0
    foreach ($g in $groups) {
        Write-Host ''
        Write-Host ('===== {0} —— {1} =====' -f $g.id, $g.notes)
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
                }
                Write-Log INFO ('{0}/{1}/{2}' -f $g.id, $item.type, $m.Name) '枚举' '命中'
            }
        }
    }
    Write-Host ''
    Write-Host ('报告完成：命中 {0} 项（只读，未做任何处置）。' -f $total)
    Write-Log INFO '报告' '完成' ('命中 {0} 项，只读' -f $total)
}

function Invoke-CleanItem {
    param($item, $m, [string]$groupId)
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
            $base  = Get-SafeFileName $m.Name
            Ensure-EvidenceDir
            # 证据 1：整键 reg export（reg.exe 只能整键导出）
            $regFile = Join-Path $script:evidenceDir ('runkey-{0}-{1}.reg' -f $scope, $base)
            $null = reg export $map.reg $regFile /y 2>&1
            # 证据 2：单值名/类型/数据（DATA= 行是回滚依据）
            $txtFile = Join-Path $script:evidenceDir ('runkey-{0}-{1}.txt' -f $scope, $base)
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
        'service' {
            $name = $m.Name
            $safe = Get-SafeFileName $name
            Ensure-EvidenceDir
            # 证据：qc（重建依据）+ query + qfailure（失败动作不在 qc 输出内）；一律 sc.exe
            $qc = Join-Path $script:evidenceDir ('svc-{0}.qc.txt' -f $safe)
            sc.exe qc $name       | Out-File -FilePath $qc -Encoding utf8
            sc.exe query $name    | Out-File -FilePath (Join-Path $script:evidenceDir ('svc-{0}.query.txt' -f $safe)) -Encoding utf8
            sc.exe qfailure $name | Out-File -FilePath (Join-Path $script:evidenceDir ('svc-{0}.qfailure.txt' -f $safe)) -Encoding utf8
            $action = if ($item.action) { $item.action } else { 'delete' }
            Write-Log INFO ('{0}/service/{1}' -f $groupId, $name) ('处置动作={0}' -f $action) ("evidence={0}" -f $qc)
            $null = sc.exe stop $name 2>&1
            Start-Sleep -Seconds 1
            if ($action -eq 'disable') {
                $out = sc.exe config $name start= disabled 2>&1
                Write-Log INFO $name 'sc.exe config start= disabled' ($out -join ' ')
            } else {
                $out = sc.exe delete $name 2>&1
                Write-Log INFO $name 'sc.exe delete' ($out -join ' ')
            }
        }
    }
}

function Invoke-CleanGroup {
    param($group, [bool]$assumeYes)
    # 固定顺序：先杀进程防自检重建（机制 1）→ 任务 → Run 键 → 服务
    foreach ($t in @('process', 'task', 'runkey', 'service')) {
        foreach ($item in @($group.items | Where-Object { $_.type -eq $t })) {
            # 同上：调用点强制 @() 防单元素展开（否则 .Count 为 $null）
            $ms = @(Get-TargetMatches $item)
            foreach ($m in $ms) {
                if (-not $assumeYes) {
                    $r = Read-Host ('  执行 {0} {1} ? (y=执行 / n=跳过)' -f $t, $m.Name)
                    if ($r -ne 'y') {
                        Write-Log WARN ('{0}/{1}/{2}' -f $group.id, $t, $m.Name) '清理' '用户跳过'
                        continue
                    }
                }
                Invoke-CleanItem -item $item -m $m -groupId $group.id
            }
        }
    }
}

function Invoke-MainFlow {
    param([string]$m, [bool]$assumeYes)
    $groups = Get-TargetGroups
    switch ($m) {
        'Report' { Show-Report $groups }
        'Clean' {
            if (-not (Test-IsAdmin)) {
                Write-Log WARN '环境' '非管理员运行' '服务级操作（stop/config/delete）会失败，仅当前用户级对象可处理'
            }
            foreach ($g in $groups) {
                if (-not $assumeYes) {
                    $r = Read-Host ('清理组 [{0}] {1} ? (y/N)' -f $g.id, $g.notes)
                    if ($r -ne 'y') {
                        Write-Log INFO $g.id '清理' '用户跳过'
                        continue
                    }
                }
                if ($g.id -eq 'wps' -and -not $assumeYes) {
                    # taskkill 有未保存数据丢失风险，保留基础脚本的确认提示
                    Read-Host 'WPS 组：请确认文档已保存，回车继续（Ctrl+C 取消）' | Out-Null
                }
                Invoke-CleanGroup -group $g -assumeYes $assumeYes
            }
            Write-Host ('清理完成。日志：{0}' -f $logPath)
        }
        'UpdateBaseline' {
            Write-Host '基线快照（data\baseline.json）将在 M2 提供：四类自启项全量枚举 + 基线落盘。'
            Write-Log INFO 'baseline' 'UpdateBaseline' 'M2 提供'
        }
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

if ($SelfTest) {
    Invoke-SelfTest
}
elseif (-not $Mode) {
    while ($true) {
        Write-Host ''
        Write-Host '===== 流氓后台防复活（M1）====='
        Write-Host ' [1] 报告（只读）   [2] 清理（含证据导出）   [3] 更新基线（M2 提供）   [0] 退出'
        $sel = Read-Host '选择'
        switch ($sel) {
            '1' { Invoke-MainFlow -m 'Report' -assumeYes $false }
            '2' { Invoke-MainFlow -m 'Clean'  -assumeYes $false }
            '3' { Invoke-MainFlow -m 'UpdateBaseline' -assumeYes $true }
            '0' { break }
        }
        if ($sel -eq '0') { break }
    }
}
else {
    Invoke-MainFlow -m $Mode -assumeYes ([bool]$Yes)
}

Write-Log INFO '会话' '结束' $logPath
