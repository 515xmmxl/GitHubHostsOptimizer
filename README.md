# GitHub Hosts Optimizer

Windows 下自动优选 GitHub 访问 IP 的小工具。原理是定时探测一组候选 IP，把当前延迟最低、真实可用的那个写入系统 hosts，避免因单个 IP 被临时封锁导致 GitHub 打不开。

## 解决什么问题

`github.com` 的多个入口 IP 在国内网络下的可用性是不断变化的：同一时刻 A 不通 B 通，十几分钟后可能正好反过来。手动往 hosts 里固定写一个 IP，迟早会失效。本工具的做法是持续探测、自动切换。

## 功能特点

- **真实可用性探测**：并发发送 HTTPS HEAD 请求，要求 curl 正常退出；`github.com` / `gist.github.com` 只接受 2xx/3xx，排除返回 400 的无效边缘节点，其余域名允许 403/404（如静态资源/S3 根路径），拒绝 400 和 5xx。
- **大候选池 + 多轮采样防误判**：`github.com` 从 GitHub 官方 `meta` 的 web 列表扩充候选（内置 111 个 `/32` 与 `/28` 基址兜底，运行时再尝试动态补充）；首轮全量并发筛选，只对当前 IP 和各域名首轮最快的前 12 个复测 2 轮；若某域名没有全轮成功的稳定候选，会补测其余首轮成功候选，避免漏掉可用 IP。
- **稳定优先与保留**：全轮成功的稳定候选优先；当前 IP 不稳定时直接切换到稳定候选；同稳定性下当前 IP 未落后 30% 以上时保持不变，减少切换抖动。
- **完整域名覆盖与容错**：`gist.github.com` 维持小候选池（原 10 个节点），其余 GitHub 域名（api、assets、avatars 等）从 GitHub520 的 hosts 源获取并一并本地探测后写入；远程源拉取带重试，失败或缺失时保留 hosts 标记块中已有的域名与 IP，不会清空既有映射。
- **安全兜底**：github.com 的所有候选都不可用时保持 hosts 现状不变，不会把文件改坏；若检测到 80 端口可通而 443 全部不通，会提示线路级 HTTPS 阻断。
- **幂等原子写入**：所有记录集中在固定标记块内，重复执行结果一致，可一键移除；写入采用临时文件原子替换，避免中途中断损坏 hosts。
- **自动定时与健康检查**：注册完整探测任务（登录时 + 每 5 分钟执行，超时 30 分钟，失败后 1 分钟重试最多 2 次）和健康检查任务（每 1 分钟仅验证当前 `github.com` IP，不可用时立即触发完整探测）；任务以 `SYSTEM` 在非交互会话中运行，后台静默，不弹窗。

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

直接双击 `OptimizerMenu.cmd`（或新版 exe），弹出 UAC 提权后进入控制台菜单，按序号操作，无需记参数：

| 序号 | 操作 |
|---|---|
| 1 | 立即优选并写入 hosts |
| 2 | 开启自动优选（注册计划任务） |
| 3 | 关闭自动优选（删除计划任务） |
| 4 | 还原 hosts（移除本工具写入的记录） |
| 5 | 仅检测，不修改 hosts |
| 6 | 查看使用说明（菜单用法、自动任务、还原与常见问题） |
| 0 | 退出 |

菜单顶部会显示当前自动优选是否开启（旧版交互任务或缺少健康检查任务时会提示“请选 2 重新开启”）、hosts 中 `github.com` 当前指向的 IP。

### 方式三：命令行

```powershell
# 只探测，不修改 hosts（推荐先用这个确认效果）
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -DryRun

# 直接执行一次优选并写入 hosts（不等回车请用 -NoPause）
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -Optimize

# 注册计划任务，之后每 5 分钟自动优选
powershell -ExecutionPolicy Bypass -File .\optimize-github-hosts.ps1 -Install
```

exe 与 ps1 用法完全一致，把命令里的脚本路径换成 `GitHubHostsOptimizer.exe` 即可。

## 命令行参数

| 参数 | 说明 |
|---|---|
| 无参数 | 显示交互式编号菜单 |
| `-Optimize` | 直接执行一次优选并写入 hosts，结束后等待按键 |
| `-DryRun` | 只探测并打印结果，不修改 hosts，无需管理员权限 |
| `-Install` | 注册完整探测任务和健康检查任务（登录时 + 每 5 分钟完整探测，每 1 分钟健康检查） |
| `-Uninstall` | 删除计划任务 |
| `-Restore` | 从 hosts 中移除本工具写入的标记块 |
| `-Menu` | 显示交互式编号菜单 |
| `-NoPause` | 执行完不等待按键，供计划任务调用 |
| `-QuickCheck` | 仅验证当前 `github.com` IP，不可用时触发完整探测（供健康检查任务调用） |

## 工作原理

1. 组装候选：`github.com` 使用静态小池 + 内置 meta 兜底列表 + 运行时从 `https://api.github.com/meta`（压缩传输，失败不影响）补充的 web 候选 `/32`、`/28` 基址 + 远程 hosts 源 + 当前 hosts 中的 IP；`gist.github.com` 仅使用静态小池 + 远程源 + 当前 IP；其余 GitHub 相关域名来自 `https://raw.hellogithub.com/hosts`（GitHub520，失败最多尝试 3 次），并合并当前 hosts 标记块中已写入的域名与 IP 作为候选兜底。
2. 首轮全量探测：对每个候选通过 `--resolve` 强制指定 IP 发起 HTTPS HEAD 请求，要求 curl 正常退出（无 stderr 错误）且状态码合法（核心域名 2xx/3xx；其他域名 2xx/3xx/403/404）。
3. 复测筛选：第 2、3 轮复测当前 hosts IP 和每个域名首轮最快的前 12 个候选；若某域名没有全轮成功的稳定候选，补测其余首轮成功候选。至少成功 2 轮才视为可用，全轮成功视为稳定候选。
4. 选择与保留：稳定候选优先，当前 IP 不稳定时切换到稳定候选；同稳定性下当前 IP 未落后新候选 30% 以上时保留当前 IP，否则切换到更优候选；其余域名本轮全部探测失败时保留 hosts 中上次写入的 IP，避免反复改写；与当前 hosts 标记块比对无变化则跳过写入。github.com 全部候选不可用时不改 hosts，并检测是否为 HTTP 80 可通但 HTTPS 443 全部不通的线路级阻断。核心域名选定后若有变化会先写入 hosts 并刷新 DNS，再继续探测其余域名，缩短恢复时间。
5. 通过同目录临时文件原子写入 hosts 的固定标记块（写入前自动备份），并执行 `ipconfig /flushdns`：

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
| `$StaticCandidates` | 内置小候选池（用于 gist 与兜底） | 10 个 GitHub 官方节点 |
| `$MetaFallbackCandidates` | GitHub meta web 列表派生的内置兜底候选（`/32` + `/28` 基址） | 111 个 |
| `$MetaApiUrl` | 动态补充 web 候选的官方接口（失败时使用兜底列表） | `https://api.github.com/meta` |
| `$RemoteHostsUrl` | 动态补充候选与其余域名列表的远程源 | `https://raw.hellogithub.com/hosts` |
| `$ProbeTimeoutSec` | 单 IP 探测超时（秒） | 6 |
| `$ProbeSamples` | 探测总轮数（首轮全量 + 后续复测） | 3 |
| `$MinSuccess` | 判定可用所需的最少成功轮数 | 2 |
| `$ShortlistSize` | 每个域名首轮后优先复测的候选数量（另加当前 IP；无稳定候选时补测其余成功候选） | 12 |
| `$SwitchImprovementRatio` | 同稳定性下新 IP 需快于当前 IP 的比例才切换（0.7 = 快 30%） | 0.7 |
| `$MaxParallelProbes` | 并发探测进程上限 | 32 |
| `$IntervalMinutes` | 完整探测任务执行间隔（分钟） | 5 |
| `$HealthCheckIntervalMinutes` | 健康检查任务执行间隔（分钟） | 1 |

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

**每 5 分钟探测时会闪一下窗口？**
新版脚本注册的计划任务以 `SYSTEM` 账户在非交互会话中运行，正常情况下完全无窗口。如果之前用旧版脚本开启过自动优选，需要重新选菜单 2（或执行 `-Install`）一次，把旧任务替换成新的静默任务并注册每分钟的健康检查任务。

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

- 本工具只能解决"单个 IP 被临时封锁"的问题。当整条线路到 GitHub 的 443 端口都在抖动或被阻断时（表现为所有候选同时不可用，而 HTTP 80 可通），任何 IP 都无效，hosts 方案无法解决，需要代理/加速器或等待线路恢复。
- 依赖系统 `curl.exe`，Windows 10 1803 以下版本需要自行安装。
