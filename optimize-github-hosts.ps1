<#
.SYNOPSIS
    GitHub hosts 自动优选脚本（Windows PowerShell 5.1）
.DESCRIPTION
    定时探测候选 IP 的可用性与延迟，把当前最快的 IP 写入 hosts，
    避免因单个 IP 被临时封锁导致 GitHub 打不开。
    写入内容集中在固定标记块内，可随时还原，重复执行结果一致。
.PARAMETER DryRun
    只探测并打印结果，不修改 hosts（无需管理员权限）
.PARAMETER Install
    注册计划任务，按设定间隔自动执行
.PARAMETER Uninstall
    删除计划任务
.PARAMETER Restore
    从 hosts 中移除本脚本写入的标记块，并刷新 DNS
.PARAMETER Optimize
    直接执行一次优选并写入 hosts（无参数运行时默认显示交互菜单）
.PARAMETER Menu
    显示交互式编号菜单（普通用户双击 OptimizerMenu.cmd 使用）
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File optimize-github-hosts.ps1 -DryRun
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File optimize-github-hosts.ps1 -Install
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File optimize-github-hosts.ps1 -Menu
#>
param(
    [switch]$DryRun,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Restore,
    [switch]$Optimize,
    [switch]$Menu,
    [switch]$NoPause
)

# ==================== 配置区 ====================
# 需要优选的域名
$Domains = @('github.com', 'gist.github.com')

# 内置候选 IP 池（GitHub 各区域的官方前端节点）
$StaticCandidates = @(
    '20.205.243.166',
    '20.205.243.168',
    '20.27.177.113',
    '20.27.177.116',
    '140.82.112.3',
    '140.82.113.3',
    '140.82.114.3',
    '140.82.116.3',
    '4.237.22.38',
    '20.200.245.247'
)

# 社区维护的 hosts 源，用于动态补充候选池；拉取失败不影响主流程
$RemoteHostsUrl = 'https://raw.hellogithub.com/hosts'

# 单个 IP 的探测超时（秒）
$ProbeTimeoutSec = 6

# 单个 IP 探测次数，取最快的一次；网络抖动大时可调大
$ProbeSamples = 1

# 计划任务执行间隔（分钟）；间隔过短容易触发限流，不建议小于 10
$IntervalMinutes = 15

$HostsPath   = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$MarkerBegin = '# BEGIN GITHUB-OPTIMIZER'
$MarkerEnd   = '# END GITHUB-OPTIMIZER'
$TaskName    = 'GitHubHostsOptimizer'

# 兼容脚本与打包 exe 两种形态：exe 下 $PSCommandPath 指向临时解压路径，
# 必须改用进程主模块路径，否则注册的计划任务会指向不存在的文件
$processPath   = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$IsPackagedExe = ($processPath -notlike '*\powershell.exe') -and ($processPath -notlike '*\pwsh.exe')
$ScriptPath    = if ($IsPackagedExe) { $processPath } else { $PSCommandPath }

# exe 形态下 $PSScriptRoot 为空，日志目录必须基于可执行文件所在目录
$LogDir = Join-Path (Split-Path $ScriptPath -Parent) 'logs'

# ==================== 函数 ====================
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $line
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    Add-Content -Path (Join-Path $LogDir ('optimizer-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))) -Value $line -Encoding UTF8
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal $identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-IpEndpoint {
    # 用 GET 请求探测：只要拿到 2xx/3xx 状态码即视为连通。
    # 线路很慢时靠 --speed-limit 提前断开，避免整页下载导致超时误判。
    param([string]$Domain, [string]$Ip)

    $resolve = '{0}:443:{1}' -f $Domain, $Ip
    $raw = & curl.exe -sS -m $ProbeTimeoutSec --speed-limit 512 --speed-time 3 `
        --ssl-no-revoke --resolve $resolve -o NUL `
        -w '%{http_code}|%{time_starttransfer}' "https://$Domain" 2>$null

    if (-not $raw) { return $null }
    $parts = ($raw -join '').Split('|')
    if ($parts.Count -ne 2) { return $null }

    $code = 0
    $ttfb = 0.0
    if (-not [int]::TryParse($parts[0], [ref]$code)) { return $null }
    if (-not [double]::TryParse($parts[1], [ref]$ttfb)) { return $null }
    if ($code -lt 200 -or $code -ge 400 -or $ttfb -le 0) { return $null }
    return $ttfb
}

function Get-CandidateIps {
    param([string]$Domain)

    $list = New-Object System.Collections.Generic.List[string]
    foreach ($ip in $StaticCandidates) { $list.Add($ip) }

    # 远程源可能给出已失效的 IP，交给探测环节淘汰
    try {
        $remote = & curl.exe -sS -m 8 --ssl-no-revoke $RemoteHostsUrl 2>$null
        $pattern = '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+' + [regex]::Escape($Domain) + '\s*$'
        foreach ($line in ($remote -split "`n")) {
            if ($line -match $pattern) { $list.Add($Matches[1]) }
        }
    } catch {
        Write-Log ('拉取远程候选池失败：{0}' -f $_.Exception.Message) 'WARN'
    }

    return $list | Select-Object -Unique
}

function Update-HostsFile {
    param([hashtable]$BestIpMap)

    $content = [IO.File]::ReadAllText($HostsPath)

    # 移除旧的标记块，保证幂等
    $blockPattern = '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '\r?\n?'
    $content = [regex]::Replace($content, $blockPattern, '')

    # 清理散落在别处的同名映射，避免多条记录产生歧义
    $domainPattern = ($Domains | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $content = [regex]::Replace($content, '(?m)^(?!\s*#)\d{1,3}(?:\.\d{1,3}){3}\s+(?:' + $domainPattern + ')\s*$', '')

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add($MarkerBegin)
    foreach ($domain in $Domains) {
        if ($BestIpMap.ContainsKey($domain)) { $lines.Add(('{0} {1}' -f $BestIpMap[$domain], $domain)) }
    }
    $lines.Add($MarkerEnd)

    $newContent = $content.TrimEnd() + "`r`n`r`n" + ($lines -join "`r`n") + "`r`n"
    Copy-Item $HostsPath ($HostsPath + '.optimizer-bak') -Force
    [IO.File]::WriteAllText($HostsPath, $newContent, (New-Object System.Text.ASCIIEncoding))
}

function Get-CurrentHostsIp {
    param([string]$Domain)
    $content = [IO.File]::ReadAllText($HostsPath)
    $m = [regex]::Match($content, '(?m)^(?!\s*#)\d{1,3}(?:\.\d{1,3}){3}\s+' + [regex]::Escape($Domain) + '\s*$')
    if (-not $m.Success) { return $null }
    return ($m.Value -split '\s+')[0]
}

function Remove-OptimizerBlock {
    $content = [IO.File]::ReadAllText($HostsPath)
    $blockPattern = '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '\r?\n?'
    if ([regex]::IsMatch($content, $blockPattern)) {
        [IO.File]::WriteAllText($HostsPath, [regex]::Replace($content, $blockPattern, ''), (New-Object System.Text.ASCIIEncoding))
        Write-Log '已移除 hosts 中的优选标记块'
    } else {
        Write-Log 'hosts 中没有优选标记块，无需还原' 'WARN'
    }
    ipconfig /flushdns | Out-Null
}

function Install-OptimizerTask {
    # exe 形态直接调用自身；脚本形态通过 powershell.exe 执行
    if ($IsPackagedExe) {
        $action = New-ScheduledTaskAction -Execute $ScriptPath -Argument '-NoPause'
    } else {
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -NoPause' -f $ScriptPath)
    }
    $triggers = @(
        (New-ScheduledTaskTrigger -AtLogOn),
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650))
    )
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -RunLevel Highest -Force | Out-Null
    Write-Log ('计划任务已注册：{0}，每 {1} 分钟执行一次，登录时也会运行' -f $TaskName, $IntervalMinutes)
}

function Uninstall-OptimizerTask {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Log ('计划任务已删除：{0}' -f $TaskName)
    } else {
        Write-Log '计划任务不存在，无需删除' 'WARN'
    }
}

function Wait-BeforeExit {
    # 双击运行（无 -NoPause）时暂停，避免窗口一闪而过看不到结果；计划任务始终带 -NoPause
    if ($NoPause) { return }
    if ($Host.Name -ne 'ConsoleHost') { return }
    Write-Host ''
    Read-Host '按回车键退出'
}

function Show-Usage {
    Write-Host ''
    Write-Host '================ 使用说明 ================'
    Write-Host '功能：自动探测可用的 GitHub 节点，将首字节最快的 IP 写入系统 hosts。'
    Write-Host ''
    Write-Host '【菜单选项】'
    Write-Host '  1. 立即优选并写入 hosts（需要管理员权限时自动弹出 UAC）'
    Write-Host ('  2. 开启自动优选：注册计划任务，登录时和每 {0} 分钟自动执行' -f $IntervalMinutes)
    Write-Host '  3. 关闭自动优选：删除计划任务，已写入的 hosts 记录保留'
    Write-Host '  4. 还原 hosts：移除本工具写入的标记块并刷新 DNS'
    Write-Host '  5. 仅检测，不修改 hosts'
    Write-Host '  6. 查看使用说明'
    Write-Host '  0. 退出（关闭窗口不影响已开启的自动优选）'
    Write-Host ''
    Write-Host '【自动优选与重启】'
    Write-Host ('  - 自动优选由 Windows 计划任务「{0}」执行，重启后依然有效，无需重新开启。' -f $TaskName)
    Write-Host '  - 关闭自动优选用菜单 3；开机后需登录同一用户才会开始执行。'
    Write-Host ''
    Write-Host '【写入与还原】'
    Write-Host ('  - hosts：{0}' -f $HostsPath)
    Write-Host '  - 记录集中在 # BEGIN/END GITHUB-OPTIMIZER 标记块内，写入前自动备份 hosts.optimizer-bak。'
    Write-Host ('  - 日志目录：{0}' -f $LogDir)
    Write-Host ''
    Write-Host '【常见问题】'
    Write-Host '  - gist.github.com 提示无可用 IP 通常是网络侧 HTTPS 阻断，hosts 无法解决，脚本会自动跳过。'
    Write-Host '  - 杀毒软件可能误报打包生成的 exe，可改用 OptimizerMenu.cmd / ps1 或添加信任。'
    Write-Host '  - GitHub520、SwitchHosts 等工具会重写 hosts，与本工具请二选一。'
    Write-Host ''
    Write-Host '【命令行参数】'
    Write-Host '  -Optimize 立即执行一次   -DryRun 仅检测不修改   -Menu 打开菜单'
    Write-Host '  -Install 开启自动优选   -Uninstall 关闭自动优选  -Restore 还原 hosts'
    Write-Host '  -NoPause 执行完不等待按键（供计划任务调用）'
    Write-Host '=========================================='
}

function Invoke-MenuAction {
    # 返回 $true 表示操作在当前窗口完成，需要暂停后回菜单；$false 表示已提权到独立窗口执行
    param([string]$Action)

    if ($Action -eq 'usage') {
        Show-Usage
        return $true
    }

    if ($Action -eq 'dryrun') {
        & $ScriptPath -DryRun -NoPause
        return $true
    }

    if (Test-IsAdmin) {
        switch ($Action) {
            'optimize'  { & $ScriptPath -Optimize -NoPause }
            'install'   { Install-OptimizerTask }
            'uninstall' { Uninstall-OptimizerTask }
            'restore'   { Remove-OptimizerBlock }
        }
        return $true
    }

    # 普通权限下把单个操作提权到新窗口执行，子窗口结束后自行暂停
    $switchMap = @{
        optimize  = '-Optimize'
        install   = '-Install'
        uninstall = '-Uninstall'
        restore   = '-Restore'
    }
    $argumentList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $ScriptPath))
    if ($switchMap[$Action]) { $argumentList += $switchMap[$Action] }
    try {
        Start-Process powershell -Verb RunAs -ArgumentList $argumentList -Wait
        return $false
    } catch {
        Write-Host ('提权失败或已取消：{0}' -f $_.Exception.Message) -ForegroundColor Yellow
        return $true
    }
}

function Show-InteractiveMenu {
    while ($true) {
        $taskExists = $null -ne (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
        $currentIp = Get-CurrentHostsIp -Domain 'github.com'

        Write-Host ''
        Write-Host '============ GitHub Hosts Optimizer ============'
        Write-Host ('  自动优选：{0}' -f $(if ($taskExists) { '已开启（登录时 + 每 {0} 分钟）' -f $IntervalMinutes } else { '未开启' }))
        Write-Host ('  hosts 中 github.com：{0}' -f $(if ($currentIp) { $currentIp } else { '未写入' }))
        Write-Host '------------------------------------------------'
        Write-Host '  1. 立即优选并写入 hosts'
        Write-Host '  2. 开启自动优选'
        Write-Host '  3. 关闭自动优选'
        Write-Host '  4. 还原 hosts（移除本工具写入的记录）'
        Write-Host '  5. 仅检测，不修改 hosts'
        Write-Host '  6. 查看使用说明'
        Write-Host '  0. 退出'

        $choice = Read-Host '请输入序号'
        if ($null -eq $choice) { return }
        $choice = $choice.Trim()
        if ($choice -eq '0') { return }

        $action = switch ($choice) {
            '1' { 'optimize' }
            '2' { 'install' }
            '3' { 'uninstall' }
            '4' { 'restore' }
            '5' { 'dryrun' }
            '6' { 'usage' }
        }
        if (-not $action) {
            Write-Host '无效序号，请重新输入' -ForegroundColor Yellow
            continue
        }

        if ($action -eq 'restore') {
            $confirm = Read-Host '确认移除 hosts 中本工具写入的记录？(y/N)'
            if ($null -eq $confirm -or $confirm.Trim() -notmatch '^(y|yes)$') {
                Write-Log '已取消还原' 'WARN'
                continue
            }
        }

        if (Invoke-MenuAction -Action $action) {
            Read-Host '按回车键返回菜单' | Out-Null
        }
    }
}

# ==================== 主流程 ====================
# 无参数运行（双击 exe/ps1）默认进入交互菜单；计划任务始终带 -NoPause，不会进入菜单
if ($Menu -or $PSBoundParameters.Count -eq 0) {
    Show-InteractiveMenu
    return
}

if ($Uninstall) {
    if (-not (Test-IsAdmin)) { Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath),'-Uninstall'; return }
    Uninstall-OptimizerTask
    Wait-BeforeExit
    return
}

if ($Install) {
    if (-not (Test-IsAdmin)) { Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath),'-Install'; return }
    Install-OptimizerTask
    Wait-BeforeExit
    return
}

if ($Restore) {
    if (-not (Test-IsAdmin)) { Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath),'-Restore'; return }
    Remove-OptimizerBlock
    Wait-BeforeExit
    return
}

# 写 hosts 需要管理员；DryRun 只探测，普通权限即可
if (-not $DryRun -and -not (Test-IsAdmin)) {
    Write-Host '需要管理员权限才能修改 hosts，正在提权...'
    Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath)
    return
}

Write-Log '===== 开始探测 GitHub 候选 IP ====='
$bestMap = @{}
$hasAvailable = $false

foreach ($domain in $Domains) {
    $candidates = Get-CandidateIps -Domain $domain
    Write-Log ('{0}：候选 {1} 个' -f $domain, $candidates.Count)

    $bestIp = $null
    $bestTtfb = [double]::MaxValue

    foreach ($ip in $candidates) {
        $ipBest = $null
        for ($i = 1; $i -le $ProbeSamples; $i++) {
            $ttfb = Test-IpEndpoint -Domain $domain -Ip $ip
            if ($null -ne $ttfb -and ($null -eq $ipBest -or $ttfb -lt $ipBest)) { $ipBest = $ttfb }
        }
        if ($null -eq $ipBest) {
            Write-Log ('  {0} 不可用' -f $ip) 'WARN'
            continue
        }
        Write-Log ('  {0} 可用，首字节 {1:N2}s' -f $ip, $ipBest)
        if ($ipBest -lt $bestTtfb) { $bestTtfb = $ipBest; $bestIp = $ip }
    }

    if ($bestIp) {
        $hasAvailable = $true
        $bestMap[$domain] = $bestIp
        Write-Log ('{0} 选中 {1}（{2:N2}s）' -f $domain, $bestIp, $bestTtfb)
    } else {
        Write-Log ('{0} 无可用 IP' -f $domain) 'WARN'
    }
}

if (-not $hasAvailable) {
    Write-Log '所有候选均不可用，保持 hosts 现状不变' 'WARN'
    Wait-BeforeExit
    exit 1
}

if ($DryRun) {
    Write-Log 'DryRun 模式，不修改 hosts'
    foreach ($domain in $bestMap.Keys) { Write-Host ('  建议：{0} -> {1}' -f $domain, $bestMap[$domain]) }
    Wait-BeforeExit
    exit 0
}

# 选出的 IP 与当前一致时跳过写入，减少无谓改动
$changed = $false
foreach ($domain in $bestMap.Keys) {
    if ((Get-CurrentHostsIp -Domain $domain) -ne $bestMap[$domain]) { $changed = $true }
}
if (-not $changed) {
    Write-Log '当前 hosts 已是最优，无需修改'
    Wait-BeforeExit
    exit 0
}

Update-HostsFile -BestIpMap $bestMap
ipconfig /flushdns | Out-Null
Write-Log 'hosts 已更新并刷新 DNS'
Wait-BeforeExit
