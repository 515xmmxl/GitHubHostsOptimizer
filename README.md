# GitHub Hosts Optimizer

Windows 下自动优选 GitHub 访问 IP 的小工具。原理是定时探测一组候选 IP，把当前延迟最低、真实可用的那个写入系统 hosts，避免因单个 IP 被临时封锁导致 GitHub 打不开。

## 解决什么问题

`github.com` 的多个入口 IP 在国内网络下的可用性是不断变化的：同一时刻 A 不通 B 通，十几分钟后可能正好反过来。手动往 hosts 里固定写一个 IP，迟早会失效。本工具的做法是持续探测、自动切换。

## 功能特点

- **真实可用性探测**：用 HTTP 请求拿状态码，而不是只测 TCP 端口。很多情况下端口能连上但 HTTPS 握手会被重置，只测端口会误判。
- **双候选池**：内置 10 个 GitHub 官方节点，启动时还会从社区维护的 hosts 源动态补充。
- **安全兜底**：所有候选都不可用时保持 hosts 现状不变，不会把文件改坏。
- **幂等写入**：所有记录集中在固定标记块内，重复执行结果一致，可一键移除。
- **自动定时**：可注册计划任务，每 15 分钟自动执行一次。

## 环境要求

| 项目 | 要求 |
|---|---|
| 系统 | Windows 10 1803 及以上 / Windows 11（需要系统自带 `curl.exe`） |
| PowerShell | 5.1（系统自带） |
| 权限 | 管理员（写 hosts、注册计划任务时需要） |

## 快速开始

### 方式一：双击 exe

从 GitHub Releases 下载 `GitHubHostsOptimizer.exe`，直接双击，接受 UAC 提权提示后会进入操作菜单，按序号选择即可（菜单内容同方式二）。

> 注：仓库本地旧的 `GitHubHostsOptimizer.exe` 内嵌的是旧版脚本，尚未包含交互菜单；需要菜单请用方式二，或使用 GitHub Actions 新构建的 Release。

### 方式二：双击操作菜单（推荐）

直接双击 `OptimizerMenu.cmd`（或新版 exe），在控制台按序号操作，无需记参数：

| 序号 | 操作 |
|---|---|
| 1 | 立即优选并写入 hosts（需要管理员时自动弹出 UAC） |
| 2 | 开启自动优选（注册计划任务） |
| 3 | 关闭自动优选（删除计划任务） |
| 4 | 还原 hosts（移除本工具写入的记录） |
| 5 | 仅检测，不修改 hosts |
| 6 | 查看使用说明（菜单用法、自动任务、还原与常见问题） |
| 0 | 退出 |

菜单顶部会显示当前自动优选是否开启、hosts 中 `github.com` 当前指向的 IP。

### 方式三：命令行

```powershell
# 只探测，不修改 hosts（推荐先用这个确认效果）
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -DryRun

# 直接执行一次优选并写入 hosts（不等回车请用 -NoPause）
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -Optimize

# 注册计划任务，之后每 15 分钟自动优选
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -Install
```

exe 与 ps1 用法完全一致，把命令里的脚本路径换成 `GitHubHostsOptimizer.exe` 即可。

## 命令行参数

| 参数 | 说明 |
|---|---|
| 无参数 | 显示交互式编号菜单 |
| `-Optimize` | 直接执行一次优选并写入 hosts，结束后等待按键 |
| `-DryRun` | 只探测并打印结果，不修改 hosts，无需管理员权限 |
| `-Install` | 注册计划任务（登录时 + 每 15 分钟执行一次） |
| `-Uninstall` | 删除计划任务 |
| `-Restore` | 从 hosts 中移除本工具写入的标记块 |
| `-Menu` | 显示交互式编号菜单 |
| `-NoPause` | 执行完不等待按键，供计划任务调用 |

## 工作原理

1. 组装候选 IP：内置列表 + 从 `https://raw.hellogithub.com/hosts` 抓取对应域名的记录。
2. 逐个探测：对每个 IP 发起 HTTPS GET 请求，通过 `--resolve` 强制指定目标 IP，校验 HTTP 状态码是否为 2xx/3xx。线路很慢时用 `--speed-limit` 主动断开，避免整页下载导致超时误判。
3. 选取首字节时间最短的 IP，与当前 hosts 中的记录比对，无变化则跳过写入。
4. 写入 hosts 的固定标记块，并执行 `ipconfig /flushdns`：

```
# BEGIN GITHUB-OPTIMIZER
20.247.166.64 github.com
# END GITHUB-OPTIMIZER
```

## 文件与路径

| 路径 | 说明 |
|---|---|
| `optimize-github-hosts.ps1` | 主脚本（源码，改逻辑用这个） |
| `OptimizerMenu.cmd` | 双击入口，带菜单运行主脚本 |
| `GitHubHostsOptimizer.exe` | 打包版，脚本与菜单已内嵌（由 GitHub Actions 构建） |
| `logs\optimizer-日期.log` | 运行日志，按天生成 |
| `C:\Windows\System32\drivers\etc\hosts.optimizer-bak` | 每次写入 hosts 前的自动备份 |

## 配置调整

打开 `optimize-github-hosts.ps1` 顶部的配置区即可修改：

| 变量 | 作用 | 默认值 |
|---|---|---|
| `$Domains` | 需要优选的域名 | `github.com`、`gist.github.com` |
| `$StaticCandidates` | 内置候选 IP 池 | 10 个 GitHub 官方节点 |
| `$RemoteHostsUrl` | 动态补充候选的远程源 | `https://raw.hellogithub.com/hosts` |
| `$ProbeTimeoutSec` | 单 IP 探测超时（秒） | 6 |
| `$ProbeSamples` | 单 IP 探测次数 | 1 |
| `$IntervalMinutes` | 计划任务执行间隔（分钟） | 15 |

如果某台机器上发现某些 IP 长期不可用，可以把它从 `$StaticCandidates` 里删掉，减少无谓等待。

修改脚本后推荐通过 GitHub Actions 自动打包发布（见下节）；本地临时打包：

```powershell
Install-Module ps2exe -Scope CurrentUser -Force -RequiredVersion 1.0.18
Invoke-ps2exe -InputFile .\optimize-github-hosts.ps1 `
    -OutputFile .\GitHubHostsOptimizer.exe `
    -RequireAdmin -Version '1.0.0.0'
```

## 发布版本（GitHub Actions）

仓库配置了 `.github/workflows/release.yml`，在 `windows-latest` 上使用 ps2exe 1.0.18 打包并自动创建 Release：

- **推送标签发布**：`git tag v1.0.0 && git push origin v1.0.0`
- **手动触发**：在 Actions 页面运行「发布版本」，版本号留空会自动取最高版本补丁号 +1

发布产物为 `GitHubHostsOptimizer.exe`，双击即进入操作菜单。同名版本不可重复发布，失败重试请先确认未产生同名标签/Release。

## 常见问题

**gist.github.com 一直显示"无可用 IP"？**
该域名在当前网络下存在 TLS 层的 SNI 阻断（80 端口正常、443 端口握手被重置，所有 IP 都一样），hosts 改 IP 无解，需要代理。脚本会自动跳过它，不写入无效记录。

**双击后窗口闪退 / 没有任何输出？**
检查 exe 是否放在有写权限的目录。放在 `C:\Program Files` 下会导致日志和备份无法生成。建议放在桌面或用户目录。

**杀毒软件报毒？**
PS2EXE 这类"脚本转 exe"的产物容易被启发式引擎误报，属正常现象，添加信任即可。介意的话可以直接用 ps1 版本。

**和其他 hosts 工具冲突？**
GitHub520、SwitchHosts 等工具会重写整个 hosts 文件，覆盖本工具的标记块。二者只能保留一个。

**修改脚本后出现语法错误？**
脚本必须保存为 **UTF-8 with BOM** 编码。用记事本"另存为 ANSI"或某些编辑器保存成无 BOM 的 UTF-8，会导致中文被错误解码而报语法错误。

**如何彻底还原？**

```powershell
# 移除自动任务
GitHubHostsOptimizer.exe -Uninstall

# 移除 hosts 中的记录
GitHubHostsOptimizer.exe -Restore
```

## 局限性

- 本工具只能解决"单个 IP 被临时封锁"的问题。当整条线路到 GitHub 的 443 端口都在抖动时（表现为所有候选同时不可用），任何 IP 都无效，只能等下一轮或换网络。
- 依赖系统 `curl.exe`，Windows 10 1803 以下版本需要自行安装。
