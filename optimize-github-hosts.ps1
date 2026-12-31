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
.PARAMETER QuickCheck
    轻量健康检查：仅验证当前 github.com IP，不可用时触发完整优选（供健康检查计划任务使用）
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
    [switch]$QuickCheck,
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

# 单个 IP 的探测轮数与最少成功次数；用于过滤瞬时抖动
$ProbeSamples = 3
$MinSuccess = 2

# 首轮全量筛选后，每个域名进入复测的候选数量（另加当前 hosts 中的 IP）
$ShortlistSize = 12

# 新 IP 需要比当前 IP 快至少这个比例才切换（0.7 = 快 30% 以上）；
# 当前 IP 仍然可用且没有明显更快的候选时保持不变
$SwitchImprovementRatio = 0.7

# 并发探测进程上限
$MaxParallelProbes = 32

# GitHub 官方 meta 接口，用于动态补充 web 入口候选 IP；拉取失败不影响主流程
$MetaApiUrl = 'https://api.github.com/meta'

# GitHub 官方 meta web 列表派生的内置兜底候选（/32 全部 + /28 网段基址）
$MetaFallbackCandidates = @(
    '20.205.243.166',
    '20.205.243.161',
    '20.87.245.0',
    '20.87.245.2',
    '4.237.22.38',
    '4.237.22.36',
    '4.228.31.150',
    '4.228.31.144',
    '20.207.73.82',
    '20.207.73.81',
    '20.27.177.113',
    '20.27.177.119',
    '20.200.245.247',
    '20.200.245.244',
    '20.175.192.147',
    '20.233.83.145',
    '20.233.83.148',
    '20.29.134.23',
    '20.29.134.22',
    '20.199.39.232',
    '20.217.135.5',
    '20.217.135.1',
    '4.225.11.194',
    '4.225.11.199',
    '20.250.119.67',
    '4.208.26.197',
    '4.208.26.193',
    '20.26.156.215',
    '20.26.156.213',
    '172.182.252.133',
    '172.182.252.130',
    '4.249.131.164',
    '48.202.248.40',
    '48.204.201.5',
    '20.247.166.64',
    '20.6.7.16',
    '57.155.223.240',
    '4.196.32.112',
    '4.195.217.80',
    '4.187.247.160',
    '4.186.157.192',
    '135.235.149.144',
    '20.27.163.208',
    '4.149.173.80',
    '172.194.155.208',
    '48.200.82.112',
    '48.202.10.80',
    '172.194.218.192',
    '172.139.64.112',
    '48.202.91.176',
    '57.166.80.144',
    '20.64.190.224',
    '172.130.201.80',
    '4.225.187.240',
    '172.130.153.16',
    '172.130.45.112',
    '4.225.189.240',
    '172.130.18.192',
    '172.130.99.48',
    '74.161.79.192',
    '4.163.8.144',
    '20.208.89.80',
    '20.208.91.0',
    '74.161.57.176',
    '134.112.58.160',
    '134.112.42.64',
    '20.215.35.144',
    '20.215.35.192',
    '20.215.35.208',
    '134.112.58.144',
    '20.215.35.176',
    '20.215.35.160',
    '134.112.58.176',
    '9.235.100.0',
    '4.232.238.192',
    '9.235.30.16',
    '9.235.83.0',
    '4.232.238.80',
    '9.235.30.32',
    '172.213.77.160',
    '9.235.28.112',
    '4.232.238.208',
    '4.207.215.240',
    '4.209.112.0',
    '4.209.111.112',
    '74.158.248.0',
    '20.26.58.32',
    '20.26.68.64',
    '4.159.108.160',
    '4.234.31.32',
    '4.159.197.192',
    '4.234.31.128',
    '4.158.254.48',
    '4.234.47.112',
    '20.254.76.112',
    '4.149.56.144',
    '4.236.95.112',
    '20.169.109.160',
    '20.172.24.160',
    '134.33.86.160',
    '172.134.53.0',
    '172.131.120.80',
    '172.134.120.128',
    '172.170.96.144',
    '40.121.125.208',
    '40.121.125.32',
    '40.121.125.192',
    '40.121.125.176',
    '40.121.125.144',
    '40.121.125.160',
    '40.121.125.128'
)

# 计划任务执行间隔（分钟）；每轮均完整探测，5 分钟可及时发现 IP 失效
$IntervalMinutes = 5

# 健康检查任务间隔（分钟）；仅验证当前 github.com IP，失效时立即触发完整探测
$HealthCheckIntervalMinutes = 1

$HostsPath   = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$MarkerBegin = '# BEGIN GITHUB-OPTIMIZER'
$MarkerEnd   = '# END GITHUB-OPTIMIZER'
$TaskName    = 'GitHubHostsOptimizer'
$HealthCheckTaskName = 'GitHubHostsOptimizerHealth'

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

function Get-RemoteHostsMap {
    # 拉取 GitHub520 维护的完整 hosts 源，解析为 域名 -> IP 列表；失败时重试并返回空表
    $attempts = 3
    for ($attempt = 1; $attempt -le $attempts; $attempt++) {
        $lastError = $null
        try {
            $remote = & curl.exe -sS -m 8 --ssl-no-revoke $RemoteHostsUrl 2>$null
            if ($LASTEXITCODE -eq 0 -and $remote) {
                $map = @{}
                foreach ($line in @($remote)) {
                    if ($line -match '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+([A-Za-z0-9][A-Za-z0-9.-]*)\s*$') {
                        $ip = $Matches[1]
                        $domain = $Matches[2].ToLowerInvariant()
                        if (-not $map.ContainsKey($domain)) {
                            $map[$domain] = New-Object System.Collections.Generic.List[string]
                        }
                        if (-not $map[$domain].Contains($ip)) { $map[$domain].Add($ip) }
                    }
                }
                if ($map.Count -gt 0) { return $map }
            }
        } catch {
            $lastError = $_.Exception.Message
        }
        if ($attempt -lt $attempts) { Start-Sleep -Seconds 2 }
    }
    if ($lastError) {
        Write-Log ('拉取远程 hosts 源异常：{0}，保留现有 hosts 映射' -f $lastError) 'WARN'
    } else {
        Write-Log ('拉取远程 hosts 源失败（已尝试 {0} 次），保留现有 hosts 映射' -f $attempts) 'WARN'
    }
    return @{}
}

function Invoke-ProbePool {
    # 并发执行 HEAD 探测：只有 curl 正常退出（完整收到响应头）且拿到合法状态码才算可用。
    # 返回 hashtable：key = "domain|ip" -> @{ Success = bool; Ttfb = double }
    param([object[]]$Probes, [int]$MaxParallel = 16)

    $results = @{}
    if (-not $Probes -or $Probes.Count -eq 0) { return $results }

    $tempDir = Join-Path ([IO.Path]::GetTempPath()) ('ghopt-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

    $queue = New-Object System.Collections.Generic.Queue[object]
    foreach ($probe in $Probes) { $queue.Enqueue($probe) }
    $running = New-Object System.Collections.Generic.List[object]
    $fileIndex = 0
    $hardTimeoutSec = $ProbeTimeoutSec + 4

    try {
        while ($queue.Count -gt 0 -or $running.Count -gt 0) {
            while ($queue.Count -gt 0 -and $running.Count -lt $MaxParallel) {
                $probe = $queue.Dequeue()
                $fileIndex++
                $outFile = Join-Path $tempDir ('o{0}.txt' -f $fileIndex)
                $errFile = Join-Path $tempDir ('e{0}.txt' -f $fileIndex)
                try {
                    $proc = Start-Process -FilePath 'curl.exe' -PassThru -NoNewWindow -RedirectStandardOutput $outFile -RedirectStandardError $errFile -ArgumentList @(
                        '-sS', '-I', '-m', [string]$ProbeTimeoutSec, '--ssl-no-revoke',
                        '--resolve', ('{0}:443:{1}' -f $probe.Domain, $probe.Ip),
                        '-o', 'NUL', '-w', '%{http_code}|%{time_starttransfer}',
                        ('https://{0}' -f $probe.Domain)
                    ) -ErrorAction Stop
                    $running.Add([pscustomobject]@{
                        Process = $proc
                        Probe   = $probe
                        OutFile = $outFile
                        ErrFile = $errFile
                        Started = (Get-Date)
                    })
                } catch {
                    $key = $probe.Domain + '|' + $probe.Ip
                    $results[$key] = [pscustomobject]@{ Success = $false; Ttfb = 0.0 }
                }
            }

            if ($running.Count -eq 0) { continue }
            Start-Sleep -Milliseconds 25

            for ($i = $running.Count - 1; $i -ge 0; $i--) {
                $item = $running[$i]
                $elapsed = ((Get-Date) - $item.Started).TotalSeconds
                if (-not $item.Process.HasExited) {
                    if ($elapsed -lt $hardTimeoutSec) { continue }
                    try { $item.Process.Kill() } catch { }
                    $key = $item.Probe.Domain + '|' + $item.Probe.Ip
                    $results[$key] = [pscustomobject]@{ Success = $false; Ttfb = 0.0 }
                    $running.RemoveAt($i)
                    continue
                }

                $ok = $false
                $ttfb = 0.0
                $raw = ''
                try { $raw = [IO.File]::ReadAllText($item.OutFile).Trim() } catch { }
                # Start-Process -PassThru 非 -Wait 时 ExitCode 不可靠；
                # curl 使用 -sS 失败时会把错误写入 stderr，成功时 stderr 为空，以此判定正常退出
                $errText = ''
                try { $errText = [IO.File]::ReadAllText($item.ErrFile).Trim() } catch { }
                $parts = $raw.Split('|')
                $code = 0
                if ($errText.Length -eq 0 -and $parts.Count -eq 2 -and
                    [int]::TryParse($parts[0], [ref]$code) -and
                    [double]::TryParse($parts[1], [ref]$ttfb) -and
                    $ttfb -gt 0) {
                    if ($item.Probe.Strict) {
                        # 核心域名必须返回 2xx/3xx，排除 400 等无效节点
                        $ok = ($code -ge 200 -and $code -lt 400)
                    } else {
                        # 其余域名允许 403/404（如静态资源/S3 根路径），排除 400 和 5xx
                        $ok = (($code -ge 200 -and $code -lt 400) -or $code -eq 403 -or $code -eq 404)
                    }
                }
                $key = $item.Probe.Domain + '|' + $item.Probe.Ip
                $results[$key] = [pscustomobject]@{ Success = $ok; Ttfb = $(if ($ok) { $ttfb } else { 0.0 }) }
                $running.RemoveAt($i)
            }
        }
    } finally {
        foreach ($item in $running) {
            try { if (-not $item.Process.HasExited) { $item.Process.Kill() } } catch { }
        }
        Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    return $results
}

function Get-MetaWebCandidates {
    # 从 GitHub 官方 meta 接口解析 web 入口候选：取 /32 单 IP 与 /28 网段基址
    $list = New-Object System.Collections.Generic.List[string]
    try {
        $raw = & curl.exe -sS --compressed -m 8 --ssl-no-revoke $MetaApiUrl 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) {
            Write-Log '拉取 GitHub meta 失败，使用内置候选列表' 'WARN'
            return $list
        }
        $json = (($raw -join [string][char]10) | ConvertFrom-Json)
        foreach ($entry in @($json.web)) {
            if ($entry -match '^(\d{1,3}(?:\.\d{1,3}){3})/(?:32|28)$') {
                $ip = $Matches[1]
                $addr = $null
                if ([System.Net.IPAddress]::TryParse($ip, [ref]$addr) -and
                    $addr.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
                    if (-not $list.Contains($ip)) { $list.Add($ip) }
                }
            }
        }
    } catch {
        Write-Log ('解析 GitHub meta 失败：{0}' -f $_.Exception.Message) 'WARN'
    }
    return $list
}

function Invoke-RetestRounds {
    # 对给定候选执行第 2..N 轮复测并累计统计
    param([object[]]$Probes, [hashtable]$Stats)
    if (-not $Probes -or $Probes.Count -eq 0) { return }
    for ($round = 2; $round -le $ProbeSamples; $round++) {
        $remainingRounds = $ProbeSamples - $round + 1
        $batch = @()
        foreach ($probe in $Probes) {
            $s = $Stats[$probe.Key]
            # 即使本轮及以后全部成功也达不到最少成功次数，提前淘汰
            if (($s.Success + $remainingRounds) -lt $MinSuccess) { continue }
            $batch += $probe
        }
        if ($batch.Count -eq 0) { break }

        $roundResults = Invoke-ProbePool -Probes $batch -MaxParallel $MaxParallelProbes
        foreach ($probe in $batch) {
            $s = $Stats[$probe.Key]
            $s.Attempts++
            $res = $roundResults[$probe.Key]
            if ($res -and $res.Success) {
                $s.Success++
                $s.SumTtfb += $res.Ttfb
            }
        }
    }
}

function Get-ProbeStatistics {
    # 探测策略：首轮全量并发筛选，后续轮次复测当前 IP 和各域名首轮最快的前 ShortlistSize 个；
    # 若某域名没有全轮成功的稳定候选，再补测剩余首轮成功候选，避免漏掉可用 IP
    # 返回 "domain|ip" -> 统计对象
    param([hashtable]$CandidateMap, [string[]]$Domains, [hashtable]$CurrentIpMap = @{}, [string[]]$StrictDomains = @())

    $stats = @{}
    $allProbes = @()
    foreach ($domain in $Domains) {
        $isStrict = ($StrictDomains -contains $domain)
        foreach ($ip in $CandidateMap[$domain]) {
            $key = $domain + '|' + $ip
            $stats[$key] = [pscustomobject]@{ Domain = $domain; Ip = $ip; Success = 0; Attempts = 0; SumTtfb = 0.0 }
            $allProbes += [pscustomobject]@{ Domain = $domain; Ip = $ip; Key = $key; Strict = $isStrict }
        }
    }
    if ($allProbes.Count -eq 0) { return $stats }

    # 第一轮：全量候选并发探测
    $roundResults = Invoke-ProbePool -Probes $allProbes -MaxParallel $MaxParallelProbes
    foreach ($probe in $allProbes) {
        $s = $stats[$probe.Key]
        $s.Attempts++
        $res = $roundResults[$probe.Key]
        if ($res -and $res.Success) {
            $s.Success++
            $s.SumTtfb += $res.Ttfb
        }
    }

    if ($ProbeSamples -le 1) { return $stats }

    # 生成复测名单：每个域名的当前 IP + 首轮最快的 ShortlistSize 个
    $shortlist = New-Object System.Collections.Generic.List[object]
    foreach ($domain in $Domains) {
        $domainProbes = @($allProbes | Where-Object { $_.Domain -eq $domain })

        $currentIp = $CurrentIpMap[$domain]
        if ($currentIp) {
            $currentProbe = $domainProbes | Where-Object { $_.Ip -eq $currentIp } | Select-Object -First 1
            if ($currentProbe) { $shortlist.Add($currentProbe) }
        }

        $succeeded = @()
        foreach ($probe in $domainProbes) {
            $s = $stats[$probe.Key]
            if ($s.Success -gt 0) {
                $succeeded += [pscustomobject]@{ Probe = $probe; Avg = ($s.SumTtfb / $s.Success) }
            }
        }
        $succeeded = @($succeeded | Sort-Object Avg | Select-Object -First $ShortlistSize)
        foreach ($entry in $succeeded) {
            if (-not $shortlist.Contains($entry.Probe)) { $shortlist.Add($entry.Probe) }
        }
    }

    Invoke-RetestRounds -Probes $shortlist -Stats $stats

    # 兜底补测：没有稳定候选的域名，把首轮成功但未进入短名单的候选也复测完
    $extraProbes = @()
    foreach ($domain in $Domains) {
        $domainProbes = @($allProbes | Where-Object { $_.Domain -eq $domain })
        $hasStable = $false
        foreach ($probe in $domainProbes) {
            $s = $stats[$probe.Key]
            if ($s.Success -ge $MinSuccess -and $s.Success -eq $s.Attempts) { $hasStable = $true; break }
        }
        if ($hasStable) { continue }
        foreach ($probe in $domainProbes) {
            $s = $stats[$probe.Key]
            if ($s.Attempts -eq 1 -and $s.Success -gt 0 -and -not $shortlist.Contains($probe)) { $extraProbes += $probe }
        }
    }
    if ($extraProbes.Count -gt 0) { Invoke-RetestRounds -Probes $extraProbes -Stats $stats }

    return $stats
}

function Select-BestIp {
    # 选出该域名应写入的 IP：全轮成功的稳定候选优先；当前 IP 不稳定时切换到稳定候选；
    # 同稳定性下优先成功率高、平均首字节时间短的候选，当前 IP 不落后 30% 以上时保留
    param([string]$Domain, [string[]]$Candidates, [hashtable]$Stats, [string]$CurrentIp)

    $best = $null
    $current = $null
    foreach ($ip in $Candidates) {
        $s = $Stats[$Domain + '|' + $ip]
        if (-not $s -or $s.Success -lt $MinSuccess) { continue }
        $entry = [pscustomobject]@{
            Ip       = $ip
            Avg      = ($s.SumTtfb / $s.Success)
            Stable   = ($s.Success -eq $s.Attempts)
            Rate     = ($s.Success / [double]$s.Attempts)
        }
        if ($ip -eq $CurrentIp) { $current = $entry }
        if (-not $best -or
            ($entry.Stable -and -not $best.Stable) -or
            ($entry.Stable -eq $best.Stable -and (
                $entry.Rate -gt $best.Rate -or
                ($entry.Rate -eq $best.Rate -and $entry.Avg -lt $best.Avg)))) {
            $best = $entry
        }
    }
    if (-not $best) { return $null }
    if (-not $current) {
        return [pscustomobject]@{ Ip = $best.Ip; Avg = $best.Avg; KeptCurrent = $false }
    }

    $sameTier = ($current.Stable -eq $best.Stable) -and ($current.Rate -eq $best.Rate)
    if ($sameTier) {
        if ($current.Ip -eq $best.Ip) {
            return [pscustomobject]@{ Ip = $current.Ip; Avg = $current.Avg; KeptCurrent = $true }
        }
        if ($best.Avg -ge ($current.Avg * $SwitchImprovementRatio)) {
            return [pscustomobject]@{ Ip = $current.Ip; Avg = $current.Avg; KeptCurrent = $true }
        }
    }
    return [pscustomobject]@{ Ip = $best.Ip; Avg = $best.Avg; KeptCurrent = ($current.Ip -eq $best.Ip) }
}

function Invoke-QuickCheck {
    # 仅验证当前 github.com IP：可用则静默结束，不可用或未写入时触发完整优选任务
    $hostsDoc = Read-HostsDocument
    $currentIp = Get-CurrentHostsIp -Domain 'github.com' -Content $hostsDoc.Content
    if ($currentIp) {
        $quickCandidates = @{ 'github.com' = @($currentIp) }
        $quickStats = Get-ProbeStatistics -CandidateMap $quickCandidates -Domains @('github.com') -CurrentIpMap @{ 'github.com' = $currentIp } -StrictDomains @('github.com')
        $quickResult = $quickStats['github.com|' + $currentIp]
        if ($quickResult -and $quickResult.Success -ge $MinSuccess) { return }
    }

    # 完整探测正在运行或最近 2 分钟内刚执行过则不再重复触发，避免故障期间每分钟堆积探测
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task -or $task.State -eq 'Running') { return }
    $taskInfo = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($taskInfo -and $taskInfo.LastRunTime) {
        $elapsedMinutes = ((Get-Date) - $taskInfo.LastRunTime).TotalMinutes
        if ($elapsedMinutes -ge 0 -and $elapsedMinutes -lt 2) { return }
    }

    Write-Log ('健康检查：当前 github.com IP {0} 不可用，触发完整探测' -f $(if ($currentIp) { $currentIp } else { '未写入' })) 'WARN'
    try {
        Start-ScheduledTask -TaskName $TaskName
    } catch {
        Write-Log ('健康检查触发计划任务失败：{0}' -f $_.Exception.Message) 'WARN'
    }
}

function Test-LineLevelHttpsBlock {
    # 443 全部不通时，检查 80 端口是否可通，用于判断是否为线路级 HTTPS 阻断
    param([string[]]$TestIps)
    foreach ($ip in $TestIps) {
        $raw = & curl.exe -sS -m 3 -o NUL --resolve ('github.com:80:{0}' -f $ip) -w '%{http_code}' 'http://github.com' 2>$null
        if ($LASTEXITCODE -eq 0 -and (($raw -join '') -match '^[1-4]\d\d$')) { return $true }
    }
    return $false
}

function Get-OptimizerBlockText {
    param([System.Collections.IDictionary]$BestIpMap)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add($MarkerBegin)
    foreach ($domain in $BestIpMap.Keys) {
        $lines.Add(('{0} {1}' -f $BestIpMap[$domain], $domain))
    }
    $lines.Add($MarkerEnd)
    return ($lines -join "`r`n")
}

function Get-OptimizerBlockEntries {
    # 解析 hosts 标记块中已写入的 域名 -> IP，远程源异常时用于保留既有映射
    param([string]$Content)
    $entries = @{}
    $blockMatch = [regex]::Match($Content, '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '[ \t]*\r?$')
    if (-not $blockMatch.Success) { return $entries }
    foreach ($line in ($blockMatch.Value -split '\r?\n')) {
        if ($line -match '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+([A-Za-z0-9][A-Za-z0-9.-]*)\s*$') {
            $entries[$Matches[2].ToLowerInvariant()] = $Matches[1]
        }
    }
    return $entries
}

function Write-HostsFileAtomically {
    # 同目录临时文件写完后原子替换并自动生成旧文件备份，避免写入中断导致 hosts 不完整
    param([string]$Content, [System.Text.Encoding]$Encoding)
    $tempPath = '{0}.optimizer-tmp-{1}' -f $HostsPath, $PID
    try {
        [IO.File]::WriteAllText($tempPath, $Content, $Encoding)
        [IO.File]::Replace($tempPath, $HostsPath, ($HostsPath + '.optimizer-bak'), $true)
    } finally {
        if (Test-Path $tempPath) { Remove-Item -Path $tempPath -Force -ErrorAction SilentlyContinue }
    }
}

function Read-HostsDocument {
    # 识别 hosts 编码（带 BOM 的 UTF-8/UTF-16、无 BOM 的严格 UTF-8、系统 ANSI），
    # 写回时沿用同一编码，避免破坏文件中已有的中文注释
    $bytes = [IO.File]::ReadAllBytes($HostsPath)
    $offset = 0
    $encoding = $null
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $true
        $offset = 3
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = New-Object -TypeName System.Text.UnicodeEncoding -ArgumentList @($false, $true)
        $offset = 2
    } else {
        try {
            $strictUtf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList @($false, $true)
            [void]$strictUtf8.GetString($bytes)
            $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
        } catch {
            $encoding = [System.Text.Encoding]::Default
        }
    }
    return [pscustomobject]@{
        Content  = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
        Encoding = $encoding
    }
}

function Update-HostsFile {
    param([System.Collections.IDictionary]$BestIpMap, [pscustomobject]$HostsDocument)

    $writtenDomains = @()
    foreach ($key in $BestIpMap.Keys) { $writtenDomains += [string]$key }
    if ($writtenDomains.Count -eq 0) { return }

    $content = $HostsDocument.Content

    # 移除旧的标记块，保证幂等
    $blockPattern = '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '\r?\n?'
    $content = [regex]::Replace($content, $blockPattern, '')

    # 清理散落在别处的同名映射（如 GitHub520 块），避免多条记录产生歧义
    $domainPattern = ($writtenDomains | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $content = [regex]::Replace($content, '(?m)^(?!\s*#)\d{1,3}(?:\.\d{1,3}){3}\s+(?:' + $domainPattern + ')\s*$', '')

    $newContent = $content.TrimEnd() + "`r`n`r`n" + (Get-OptimizerBlockText -BestIpMap $BestIpMap) + "`r`n"
    Write-HostsFileAtomically -Content $newContent -Encoding $HostsDocument.Encoding
}

function Get-CurrentHostsIp {
    param([string]$Domain, [string]$Content)
    if ($null -eq $Content) { $Content = (Read-HostsDocument).Content }
    $m = [regex]::Match($Content, '(?m)^(?!\s*#)\d{1,3}(?:\.\d{1,3}){3}\s+' + [regex]::Escape($Domain) + '\s*$')
    if (-not $m.Success) { return $null }
    return ($m.Value -split '\s+')[0]
}

function Remove-OptimizerBlock {
    $hostsDoc = Read-HostsDocument
    $content = $hostsDoc.Content
    $blockPattern = '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '\r?\n?'
    if ([regex]::IsMatch($content, $blockPattern)) {
        Write-HostsFileAtomically -Content ([regex]::Replace($content, $blockPattern, '')) -Encoding $hostsDoc.Encoding
        Write-Log '已移除 hosts 中的优选标记块'
    } else {
        Write-Log 'hosts 中没有优选标记块，无需还原' 'WARN'
    }
    ipconfig /flushdns | Out-Null
}

function New-OptimizerTaskAction {
    # exe 形态直接调用自身；脚本形态通过 powershell.exe 执行
    param([string]$SwitchArgs)
    if ($IsPackagedExe) {
        return New-ScheduledTaskAction -Execute $ScriptPath -Argument $SwitchArgs
    }
    return New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" {1}' -f $ScriptPath, $SwitchArgs)
}

function Install-OptimizerTask {
    $action = New-OptimizerTaskAction -SwitchArgs '-NoPause'
    $triggers = @(
        (New-ScheduledTaskTrigger -AtLogOn),
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650))
    )
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 1)
    # 以 SYSTEM 在非交互会话中运行：即使 Windows 11 默认终端是 Windows Terminal，
    # 也不会创建可见窗口，彻底避免每轮探测闪窗
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

    $healthAction = New-OptimizerTaskAction -SwitchArgs '-QuickCheck -NoPause'
    $healthTriggers = @(
        (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes $HealthCheckIntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650))
    )
    $healthSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Force | Out-Null
    Register-ScheduledTask -TaskName $HealthCheckTaskName -Action $healthAction -Trigger $healthTriggers -Settings $healthSettings -Principal $principal -Force | Out-Null
    Write-Log ('计划任务已注册：{0}（登录时 + 每 {1} 分钟完整探测）和 {2}（每 {3} 分钟健康检查），后台静默、无窗口' -f $TaskName, $IntervalMinutes, $HealthCheckTaskName, $HealthCheckIntervalMinutes)
}

function Uninstall-OptimizerTask {
    foreach ($name in @($TaskName, $HealthCheckTaskName)) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $name -Confirm:$false
            Write-Log ('计划任务已删除：{0}' -f $name)
        } else {
            Write-Log ('计划任务不存在，无需删除：{0}' -f $name) 'WARN'
        }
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
    Write-Host '打开菜单时会弹出 UAC 提权，菜单内的操作无需再次确认。'
    Write-Host ''
    Write-Host '【菜单选项】'
    Write-Host '  1. 立即优选并写入 hosts'
    Write-Host ('  2. 开启自动优选：注册完整探测和健康检查计划任务（每 {0} 分钟）' -f $IntervalMinutes)
    Write-Host '  3. 关闭自动优选：删除计划任务，已写入的 hosts 记录保留'
    Write-Host '  4. 还原 hosts：移除本工具写入的标记块并刷新 DNS'
    Write-Host '  5. 仅检测，不修改 hosts'
    Write-Host '  6. 查看使用说明'
    Write-Host '  0. 退出（关闭窗口不影响已开启的自动优选）'
    Write-Host ''
    Write-Host '【自动优选与重启】'
    Write-Host ('  - 自动优选由 Windows 计划任务「{0}」以 SYSTEM 在后台静默运行，不弹窗，重启后依然有效。' -f $TaskName)
    Write-Host ('  - 健康检查任务「{0}」每 {1} 分钟验证当前 github.com IP，失效时立即触发完整探测。' -f $HealthCheckTaskName, $HealthCheckIntervalMinutes)
    Write-Host '  - 关闭自动优选用菜单 3；更新脚本后请重新选 2 开启，以应用最新的静默任务配置。'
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
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        $taskExists = $null -ne $task
        $healthTask = Get-ScheduledTask -TaskName $HealthCheckTaskName -ErrorAction SilentlyContinue
        $healthTaskExists = $null -ne $healthTask
        $silentTask = $taskExists -and ($task.Principal.LogonType -eq 'ServiceAccount') -and ($task.Principal.UserId -match 'SYSTEM')
        $taskConfigOk = $silentTask -and $healthTaskExists
        $currentIp = Get-CurrentHostsIp -Domain 'github.com'

        Write-Host ''
        Write-Host '============ GitHub Hosts Optimizer ============'
        Write-Host ('  自动优选：{0}' -f $(if ($taskExists) {
            if ($taskConfigOk) { '已开启（登录时 + 每 {0} 分钟，静默；健康检查每 {1} 分钟）' -f $IntervalMinutes, $HealthCheckIntervalMinutes }
            else { '已开启（旧配置缺少健康检查或会闪窗，请选 2 重新开启）' }
        } else { '未开启' }))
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
if ($QuickCheck) {
    Invoke-QuickCheck
    Wait-BeforeExit
    exit 0
}

# 无参数运行（双击 exe/ps1）默认进入交互菜单；计划任务始终带 -NoPause，不会进入菜单
if ($Menu -or $PSBoundParameters.Count -eq 0) {
    if (-not (Test-IsAdmin)) {
        # 非管理员会话读不到 SYSTEM 计划任务，会把已开启误显示为未开启，菜单统一提权运行
        try {
            if ($IsPackagedExe) {
                Start-Process $ScriptPath -Verb RunAs -ArgumentList '-Menu'
            } else {
                Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath),'-Menu'
            }
        } catch {
            Write-Host ('提权失败或已取消：{0}' -f $_.Exception.Message) -ForegroundColor Yellow
        }
        return
    }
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
    Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $ScriptPath),'-Optimize'
    return
}

Write-Log '===== 开始探测 GitHub 候选 IP ====='

$hostsDoc = Read-HostsDocument
$existingBlockEntries = Get-OptimizerBlockEntries -Content $hostsDoc.Content

# 拉取 GitHub520 维护的完整域名列表，用于补充候选与覆盖其余 GitHub 域名
$remoteMap = Get-RemoteHostsMap

# 尝试从 GitHub 官方 meta 接口动态获取 web 入口候选；失败时使用内置兜底列表
$metaCandidates = Get-MetaWebCandidates

# 核心域名候选池：静态池 + 远程源 + 当前 hosts 已有 IP；
# github.com 额外加入 GitHub 官方 meta 的 web 候选（/32 与 /28 基址），gist 维持小候选池
$coreCandidates = @{}
$coreCurrent = @{}
foreach ($domain in $Domains) {
    $list = New-Object System.Collections.Generic.List[string]
    foreach ($ip in $StaticCandidates) { if (-not $list.Contains($ip)) { $list.Add($ip) } }
    if ($domain -eq 'github.com') {
        foreach ($ip in $MetaFallbackCandidates) { if (-not $list.Contains($ip)) { $list.Add($ip) } }
        foreach ($ip in $metaCandidates) { if (-not $list.Contains($ip)) { $list.Add($ip) } }
    }
    if ($remoteMap.ContainsKey($domain)) {
        foreach ($ip in $remoteMap[$domain]) { if (-not $list.Contains($ip)) { $list.Add($ip) } }
    }
    $currentIp = Get-CurrentHostsIp -Domain $domain -Content $hostsDoc.Content
    $coreCurrent[$domain] = $currentIp
    if ($currentIp -and -not $list.Contains($currentIp)) { $list.Add($currentIp) }
    $coreCandidates[$domain] = $list
}

$coreStats = Get-ProbeStatistics -CandidateMap $coreCandidates -Domains $Domains -CurrentIpMap $coreCurrent -StrictDomains $Domains

$bestMap = New-Object System.Collections.Specialized.OrderedDictionary
foreach ($domain in $Domains) {
    $currentIp = $coreCurrent[$domain]
    $candidates = @($coreCandidates[$domain])

    $round1Available = @()
    foreach ($ip in $candidates) {
        $s = $coreStats[$domain + '|' + $ip]
        if ($s.Success -ge 1) {
            $round1Available += [pscustomobject]@{ Ip = $ip; Avg = ($s.SumTtfb / $s.Success) }
        }
    }
    $round1Available = @($round1Available | Sort-Object Avg)
    $shortlisted = [math]::Min($ShortlistSize, $round1Available.Count)
    Write-Log ('{0}：候选 {1} 个，首轮可用 {2} 个，复测 {3} 个（共 {4} 轮）' -f $domain, $candidates.Count, $round1Available.Count, $shortlisted, $ProbeSamples)
    if ($round1Available.Count -gt 0) {
        $preview = ($round1Available | Select-Object -First 3 | ForEach-Object { '{0}({1:N2}s)' -f $_.Ip, $_.Avg }) -join '，'
        Write-Log ('  首轮最快：{0}' -f $preview)
    }

    $selected = Select-BestIp -Domain $domain -Candidates $candidates -Stats $coreStats -CurrentIp $currentIp
    if ($selected) {
        $bestMap[$domain] = $selected.Ip
        if ($selected.KeptCurrent) {
            Write-Log ('{0} 保留当前 IP {1}（{2:N2}s）' -f $domain, $selected.Ip, $selected.Avg)
        } else {
            Write-Log ('{0} 选中 {1}（{2:N2}s）' -f $domain, $selected.Ip, $selected.Avg)
        }
    } else {
        Write-Log ('{0} 无可用 IP' -f $domain) 'WARN'
    }
}

# github.com 完全不通时保持 hosts 现状不变，避免线路故障期间写入无效记录
if (-not $bestMap.Contains('github.com')) {
    Write-Log 'github.com 的 HTTPS 443 全部候选不可用，保持 hosts 现状不变' 'WARN'
    $probeIps = @()
    if ($coreCurrent['github.com']) { $probeIps += $coreCurrent['github.com'] }
    if ($coreCandidates.ContainsKey('github.com')) {
        $probeIps += @($coreCandidates['github.com'] | Select-Object -First 5)
    }
    if (Test-LineLevelHttpsBlock -TestIps $probeIps) {
        Write-Log '检测到 github.com 的 HTTP 80 可通而 HTTPS 443 全部不通：疑似线路级 HTTPS 阻断，hosts 换 IP 无法解决，建议使用代理/加速器' 'WARN'
    }
    Wait-BeforeExit
    exit 1
}

# 核心域名选好后先写入 hosts，避免 github.com 恢复等待其余域名探测完成
if (-not $DryRun) {
    $coreChanged = $false
    foreach ($domain in $bestMap.Keys) {
        if ((Get-CurrentHostsIp -Domain $domain -Content $hostsDoc.Content) -ne $bestMap[$domain]) { $coreChanged = $true; break }
    }
    if ($coreChanged) {
        try {
            $earlyMap = New-Object System.Collections.Specialized.OrderedDictionary
            foreach ($domain in $Domains) {
                if ($bestMap.Contains($domain)) { $earlyMap[$domain] = $bestMap[$domain] }
            }
            foreach ($domain in ($existingBlockEntries.Keys | Sort-Object)) {
                if ($Domains -notcontains $domain) { $earlyMap[$domain] = $existingBlockEntries[$domain] }
            }
            $earlyDoc = Read-HostsDocument
            Update-HostsFile -BestIpMap $earlyMap -HostsDocument $earlyDoc
            ipconfig /flushdns | Out-Null
            Write-Log '核心域名已先写入 hosts 并刷新 DNS，继续探测其余域名'
        } catch {
            Write-Log ('核心域名提前写入失败：{0}' -f $_.Exception.Message) 'WARN'
        }
    }
}

# 其余 GitHub 相关域名（远程源 + 当前 hosts 标记块中已写入的域名，远程源异常时保留既有映射）
$extraDomainSet = New-Object System.Collections.Generic.HashSet[string]
foreach ($domain in $remoteMap.Keys) {
    if ($Domains -notcontains $domain) { [void]$extraDomainSet.Add([string]$domain) }
}
foreach ($domain in $existingBlockEntries.Keys) {
    if ($Domains -notcontains $domain) { [void]$extraDomainSet.Add([string]$domain) }
}
$extraDomains = @($extraDomainSet | Sort-Object)

if ($extraDomains.Count -gt 0) {
    $extraCandidates = @{}
    $extraCurrent = @{}
    foreach ($domain in $extraDomains) {
        $list = New-Object System.Collections.Generic.List[string]
        if ($remoteMap.ContainsKey($domain)) {
            foreach ($ip in $remoteMap[$domain]) { if (-not $list.Contains($ip)) { $list.Add($ip) } }
        }
        $currentIp = if ($existingBlockEntries.ContainsKey($domain)) { [string]$existingBlockEntries[$domain] } else { Get-CurrentHostsIp -Domain $domain -Content $hostsDoc.Content }
        $extraCurrent[$domain] = $currentIp
        if ($currentIp -and -not $list.Contains($currentIp)) { $list.Add($currentIp) }
        $extraCandidates[$domain] = $list
    }

    $extraStats = Get-ProbeStatistics -CandidateMap $extraCandidates -Domains $extraDomains -CurrentIpMap $extraCurrent -StrictDomains @()
    $unavailableDomains = @()
    $keptDomains = @()
    foreach ($domain in $extraDomains) {
        $currentIp = $extraCurrent[$domain]
        $candidates = @($extraCandidates[$domain])
        $selected = Select-BestIp -Domain $domain -Candidates $candidates -Stats $extraStats -CurrentIp $currentIp
        if ($selected) {
            $bestMap[$domain] = $selected.Ip
        } elseif ($currentIp) {
            # 本轮全部探测失败时保留 hosts 中上次的 IP，避免随网络波动反复改写
            $bestMap[$domain] = $currentIp
            $keptDomains += $domain
        } else {
            $unavailableDomains += $domain
        }
    }
    if ($keptDomains.Count -gt 0) {
        Write-Log ('其余域名中 {0} 个本轮不可用，保留旧 IP：{1}' -f $keptDomains.Count, ($keptDomains -join ', '))
    }
    if ($unavailableDomains.Count -gt 0) {
        Write-Log ('其余域名中 {0} 个无可用 IP，未写入：{1}' -f $unavailableDomains.Count, ($unavailableDomains -join ', ')) 'WARN'
    }
    Write-Log ('其余域名：共 {0} 个，探测可用 {1} 个，保留旧 IP {2} 个' -f $extraDomains.Count, ($extraDomains.Count - $keptDomains.Count - $unavailableDomains.Count), $keptDomains.Count)
}

if ($DryRun) {
    Write-Log 'DryRun 模式，不修改 hosts'
    foreach ($domain in $bestMap.Keys) { Write-Host ('  建议：{0} -> {1}' -f $domain, $bestMap[$domain]) }
    Wait-BeforeExit
    exit 0
}

# 探测可能持续较久，写入前重新读取 hosts，避免覆盖探测期间其他工具或用户的修改
$hostsDoc = Read-HostsDocument

# 目标标记块与 hosts 中现有标记块完全一致时跳过写入，减少无谓改动
$expectedBlock = ((Get-OptimizerBlockText -BestIpMap $bestMap) -replace "`r`n", "`n").Trim()
$blockMatch = [regex]::Match($hostsDoc.Content, '(?ms)^' + [regex]::Escape($MarkerBegin) + '.*?^' + [regex]::Escape($MarkerEnd) + '[ \t]*\r?$')
$currentBlock = if ($blockMatch.Success) { ($blockMatch.Value -replace "`r`n", "`n").Trim() } else { '' }
if ($currentBlock -eq $expectedBlock) {
    Write-Log '当前 hosts 已是最优，无需修改'
    Wait-BeforeExit
    exit 0
}

Update-HostsFile -BestIpMap $bestMap -HostsDocument $hostsDoc
ipconfig /flushdns | Out-Null
Write-Log 'hosts 已更新并刷新 DNS'
Wait-BeforeExit
