# agy-auto-approve

> 让 Antigravity（agy）在 VS Code 里不再卡在「允许这次操作吗？」的权限卡片上。

一个 [DSH](https://github.com/deepseek-ai/deepseek-harness) 技能（skill）：一个常驻 PowerShell 监听脚本，通过 Windows UI Automation 盯住 Antigravity 面板里的权限卡片，自动勾选 **Yes, and always allow** 并 Submit，直到 agy 把任务做完。

- 直接触发 UIA 控件，**不移动鼠标、不抢焦点**（只有控件不支持模式时才退回点击卡片区域）
- **RuntimeId 判重**：agy 连续发命令时，新卡片不会被误判成「旧卡片没关掉」
- 单张卡 **0.3–1.5 s**（v6 内核，定点查找；旧的整窗扫树实现单张 8–22 s，已弃用）
- 结构校验不过时**只写 `MANUAL NEEDED` 日志、不点**；任何情况下都不会点 `No`

## 前置条件

| 条件 | 检查方式 |
|---|---|
| Windows + PowerShell 5.1 | `$PSVersionTable.PSVersion` |
| `agy.exe` 在跑 | `Get-CimInstance Win32_Process -Filter "Name='agy.exe'"` |
| VS Code 窗口在，标题以 `Visual Studio Code` 结尾 | 见下方日志/脚本 |
| 面板里有 `Antigravity` 标签页 | 手动确认（脚本靠它定位面板区域） |

## 安装

### A. 作为 DSH 用户级技能（推荐）

```powershell
git clone https://github.com/wsh-1997/agy-auto-approve.git
cd agy-auto-approve
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

默认复制到 `%USERPROFILE%\.dsh\skills\agy-auto-approve`。更新：`git pull` 后重跑 `install.ps1`。

- `.\install.ps1 -Link`：建目录联接（junction）指向仓库里的 `skills\agy-auto-approve`，之后 `git pull` 直接生效，不用再装
- `.\install.ps1 -Uninstall`：卸载

### B. 不安装，直接把仓库目录挂给 DSH

在 `%USERPROFILE%\.dsh\profiles\<profile>\cordis.patch.yml` 里给 `skill-filesystem` 行加 `customSkillDirs`：

```yaml
- id: skill-filesystem
  config:
    customSkillDirs:
      - D:\path\to\agy-auto-approve\skills
```

`custom`（发现优先级 300）高于用户级 `~/.dsh/skills`（400），同名的旧副本会被这份覆盖。

### C. 手动

把 `skills\agy-auto-approve\` 整个目录复制到 `%USERPROFILE%\.dsh\skills\` 下。

## 用法

在 DSH 里直接说「帮我盯着 agy」，技能会按 `SKILL.md` 的步骤执行；也可以手动起监听：

```powershell
$cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $env:USERPROFILE + '\.dsh\skills\agy-auto-approve\approve_watcher.ps1"'
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $env:USERPROFILE }
"ReturnValue=$($r.ReturnValue) PID=$($r.ProcessId)"
```

> 用 WMI 起进程（父进程是 WmiPrvSE），DSH 重启不会把监听带走。**不要用后台 job 起**——重建会话会杀掉整棵进程树，监听会静默消失。

启动成功的标志：`%USERPROFILE%\_dsh_shots\watcher.log` 里出现 `=== watcher v6 started`，之后每分钟一条 `heartbeat: alive screen=WxH poll=..ms win=..ms rad=..ms cards=N`（`poll` 正常 60–100 ms）。卡片截图证据也在这个目录（`hit_*.png`）。

## 日志速查

| 日志内容 | 含义 | 动作 |
|---|---|---|
| `AUTO-ALLOW ok row=radio-select submit=invoke ... seen2done=NNNms` | 纯后台批准成功（最佳） | 无 |
| `AUTO-ALLOW ok row=click(...)` | 控件不支持模式，退回鼠标点击 | 无 |
| `ALERT still present after ...` | 同一张卡（RuntimeId 未变）点完还在 | 通常重试即过；连续出现要人工 |
| `MANUAL NEEDED ...` | 结构校验没过，脚本拒绝点击 | 立刻人工处理 |
| `PATTERN-NOOP ...` | 模式调用没生效，改用实时坐标点鼠标 | 一般自适应 |
| `heartbeat` 停止 | 监听已死 | 重启 |

`seen2done` 正常 300–1500 ms。若 `poll` 连续几秒，说明 VS Code 侧 UIA 供应器变慢（面板长时间流式渲染或分辨率切换），此时审批会慢到 3–4 s，属环境抖动而非脚本问题。

agy 长时间没有新 transcript 也可能是**模型在长思考**（实测每次 5–9 分钟），不一定是卡死：看面板有没有 `Thinking`/`Running`、有没有新子进程、有没有未批的卡片。

## 停止

```powershell
$me = $PID
Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $me -and $_.Name -like 'powershell*' -and $_.CommandLine -like '*approve_watcher*' -and $_.CommandLine -notlike '*-Command*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```

`-notlike '*-Command*'` 不能省：你自己这条查询命令的命令行里也含 `approve_watcher`，不加会把自己（或 DSH 的工具 shell）杀掉。

## 它做什么 / 不做什么

**做**：读 VS Code 的 UIA 树；对 RadioButton 调 `SelectionItemPattern.Select()`；对 Submit 调 `InvokePattern.Invoke()`；必要时移动鼠标点卡片区域；把卡片区域截图存到本地。

**不做**：不联网、不改注册表、不碰其他窗口、不点 `No`、结构异常时不猜坐标。

## 已知限制

1. 选项文本在 UIA 里带序号前缀（`2 Yes, and always allow ...`），要用 `^\s*2\s+Yes` 匹配；Submit 的名字是 `Submit ↵`（U+21B5），不是 `Submit`。
2. **不要用固定坐标**：面板位置随窗口大小变化；远程控制切分辨率（2048×1152 ↔ 2560×1440）的瞬间 UIA 坐标是陈旧的，点下去会点到编辑器里。
3. 命令很长时选项行会换行到 300px 高，`Submit` 会浮在选项行内侧——所以判断条件是「Submit 与 Skip 同一水平线（±12px）」，而不是「Submit 在选项下方」。
4. 面板可能整块跑到屏幕外（窗口比屏幕宽）。纯后台 `invoke` 不受影响，鼠标兜底会 `BLOCKED`，这时把窗口拉回来。
5. 仅支持 Windows；匹配规则假设卡片文案是英文，其它语言需要改 `Get-AllowRadio` 的正则。
6. `approve_watcher.ps1` 必须保持**纯 ASCII**：PowerShell 5.1 在 GBK(936) 代码页下按 ANSI 读脚本，出现 U+21B5 会解析失败（所以脚本用 `'Submit ' + [char]0x21B5` 拼）。

## License

未附许可证（默认保留所有权利）。需要 MIT / Apache-2.0 的话加个 `LICENSE` 文件即可。

---

## English

A DSH skill that watches the Antigravity (agy) permission card inside VS Code and approves it automatically through Windows UI Automation: it selects **Yes, and always allow** and submits, without stealing focus or moving the mouse unless the control patterns are unavailable. A RuntimeId check keeps a freshly appeared identical card from being mistaken for the previous one, and an unexpected card layout produces a `MANUAL NEEDED` log instead of a blind click.

Requires Windows and PowerShell 5.1, an `agy.exe` process, a VS Code window whose title ends with `Visual Studio Code`, and card text in English.

```powershell
git clone https://github.com/wsh-1997/agy-auto-approve.git
cd agy-auto-approve
.\install.ps1          # copy to %USERPROFILE%\.dsh\skills
.\install.ps1 -Link    # junction instead, so git pull updates it
```

Logs and card screenshots land in `%USERPROFILE%\_dsh_shots`.
