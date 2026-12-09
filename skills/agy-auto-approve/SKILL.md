---
name: agy-auto-approve
description: 盯住 VS Code 里 Antigravity(agy) 弹出的权限审批卡片，自动选 "Yes, and always allow" 并 Submit，直到 agy 把任务做完；出现异常时介入处理。当用户说"帮我盯着 agy""自动审批""一直 always allow""agy 卡在审批/弹窗"时使用。
whenToUse: 用户要求持续监控并自动批准 Antigravity（agy）在 VS Code 插件面板里弹出的权限请求时。
---

# agy 自动审批（Antigravity / VS Code 面板）

背景：agy 的权限弹窗渲染在 VS Code 的 Antigravity 面板 webview 里，没有"永久自动批准"开关。
本 skill 用一个常驻 PowerShell 监听脚本，通过 UI Automation **直接触发控件**（不移动鼠标、不抢焦点）
把卡片批掉。脚本已在作者本机验证可用（单轮任务连续自动批准 40+ 次、0 次误点）。

脚本：`approve_watcher.ps1`（唯一入口，内含 v6 内核：定点 UIA 查找 + RuntimeId 判重 + 窗口缓存，
单张卡 0.3~1.5 s）。历史 v5 的"整窗扫树"实现已被替换——那种写法实测单张卡 8~22 s，不要再用。

## 一、快速启动（标准流程）

1. 确认前置条件（三条都要看）：
   - `agy.exe` 在跑：`Get-CimInstance Win32_Process -Filter "Name='agy.exe'"`
   - VS Code 窗口在：标题以 `Visual Studio Code` 结尾
   - 面板里有 `Antigravity` 标签页（脚本靠它定位面板区域）
2. 用 **WMI 创建脱离进程** 启动监听（父进程是 WmiPrvSE，DSH 重启不会把它带走）：

```powershell
$cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $env:USERPROFILE + '\.dsh\skills\agy-auto-approve\approve_watcher.ps1"'
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $env:USERPROFILE }
"ReturnValue=$($r.ReturnValue) PID=$($r.ProcessId)"
```

3. 验证启动成功：读日志应出现 `=== watcher v6 started`（v6 内核、文件仍是 `approve_watcher.ps1`），
   随后每分钟一条 `heartbeat: alive screen=WxH poll=..ms win=..ms rad=..ms cards=N`（`poll` 正常 60~100 ms）。

```powershell
Get-Content "$env:USERPROFILE\_dsh_shots\watcher.log" -Tail 5
```

> 不要用后台 job 方式启动：DSH 重启会杀掉整棵进程树，监听会静默消失（踩过一次）。

## 二、巡检节奏

每 3~5 分钟看一次日志和 agy 的 transcript：

```powershell
Get-Content "$env:USERPROFILE\_dsh_shots\watcher.log" -Tail 10
# 最新会话目录
$brain = "$env:USERPROFILE\.gemini\antigravity\brain"
$d = Get-ChildItem $brain -Directory | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$t = Join-Path $d.FullName ".system_generated\logs\transcript.jsonl"
"lines: " + (Get-Content $t | Measure-Object -Line).Lines + "  last write: " + (Get-Item $t).LastWriteTime
```

判读：

| 日志内容 | 含义 | 动作 |
|---|---|---|
| `AUTO-ALLOW ok row=radio-select submit=invoke ... seen2done=NNNms` | 纯后台批准成功（最佳），NNN 是"看到卡片→关闭"的耗时 | 无 |
| `AUTO-ALLOW ok row=click(...)` | 控件不支持模式，退回鼠标点击 | 无，但可留意 |
| `ALERT still present after ...` | 同一张卡（RuntimeId 未变）点完仍在 | 通常重试会成功；连续出现则人工介入 |
| `MANUAL NEEDED ...` | 结构校验没过，脚本拒绝点击 | 立刻人工处理（见第四节） |
| `PATTERN-NOOP ...` | 模式调用未生效，脚本改用实时坐标的鼠标兜底 | 一般自适应；频繁出现说明面板变了 |
| `heartbeat` 停止 | 监听已死 | 重新启动 |

`seen2done` 正常 300~1500 ms。若 `poll` 连续几秒，说明 VS Code 侧 UIA 供应器变慢
（面板在长时间流式渲染或分辨率切换），此时审批会慢到 3~4 s，属环境抖动而非脚本问题。

agy 长时间没有新 transcript 也可能是**模型在长思考**（实测每次 5~9 分钟），不一定是卡死；
判断依据：面板有无 `Thinking`/`Running` 标记、有没有新起的子进程、有没有未批的卡片。

## 三、停止监听

```powershell
$me = $PID
Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $me -and $_.Name -like 'powershell*' -and $_.CommandLine -like '*approve_watcher*' -and $_.CommandLine -notlike '*-Command*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```

> 一定要带 `-notlike '*-Command*'`：你自己这条查询命令的命令行里也含 `approve_watcher`，
> 不加就会把自己（或 DSH 的工具 shell）杀掉。

## 四、人工兜底（脚本点不动时）

弹窗结构（已实测）：标题 `Allow ...?`，选项是 `1 Yes, allow this time` / `2 Yes, and always allow '...'` /
`3 Yes, and always allow ...` / `4 No (tell the agent what to do instead)`，底部 `Skip` 和 `Submit ↵`。

用 UIA 抓元素再点，不要用固定坐标（面板会随窗口/分辨率变化）：

```powershell
Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes
$root = [System.Windows.Automation.AutomationElement]::RootElement
$win = $null
foreach ($w in $root.FindAll([System.Windows.Automation.TreeScope]::Children,[System.Windows.Automation.Condition]::TrueCondition)) {
  try { if ($w.Current.Name -match 'Visual Studio Code$') { $win = $w; break } } catch {} }
$all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,[System.Windows.Automation.Condition]::TrueCondition)
foreach ($e in $all) {
  try { $n=$e.Current.Name; $r=$e.Current.BoundingRectangle } catch { continue }
  if ([double]::IsInfinity($r.Y) -or $r.X -lt 1200) { continue }
  if ($n -match 'always allow|^(Submit|Skip)|^(Allow|Approve) .+\?$') { "[$($e.Current.ControlType.ProgrammaticName)] $n @ $([int]$r.X),$([int]$r.Y)" }
}
```

拿到 `Yes, and always allow` 文本行的坐标 → 点 `(X+200, Y+10)` 选中 → 再点 `Submit`；
或对 RadioButton 调 `SelectionItemPattern.Select()`、对 Submit 调 `InvokePattern.Invoke()`。
**只批 yes / always allow，绝不点 `4 No`。**

## 五、必须知道的坑

1. 选项在 UIA 里的名字带序号前缀（`"2 Yes, and always allow ..."`），用 `^Yes, and always allow` 匹配会漏；
   Submit 的名字是 `"Submit ↵"`，不是 `"Submit"`。
2. **不要用固定坐标**：面板位置随窗口大小变化；远程控制会来回切换分辨率（2048×1152 ↔ 2560×1440），
   切换瞬间 UIA 坐标是陈旧的，点下去会点到编辑器里。脚本因此加了"连续两次扫描几何一致才动手"。
3. 命令很长时选项行会换行到 300px 高，`Submit` 会浮在选项行内侧——不要用"Submit 在行下方"这类判断，
   改为"Submit 与 Skip 同一水平线（±12px）"。
4. 面板可能整块跑到屏幕外（窗口比屏幕宽）。纯后台 `invoke` 不受影响，鼠标兜底会 `BLOCKED`，这时让用户把窗口拉回来。
5. 截图证据在 `%USERPROFILE%\_dsh_shots\hit_*.png`，日志在 `watcher.log`。
6. **别整窗扫树**：`FindAll(TrueCondition)` 在 2200+ 元素上实测 2.5~3.5 s，v5 每张卡扫 5 次就是 10~20 s。
   v6 改成按 Name/ControlType 直接 `FindFirst`/`FindAll`（Submit `Submit ↵`、Skip `Skip`、RadioButton），
   单次 50~250 ms。
7. **判断"同一张卡"要用 RuntimeId**，不要只看"Submit 还在不在"：agy 连续发命令时，上一张卡关掉的瞬间
   下一张同文案的卡就会顶上来，只比较文本/坐标会把新卡误判成旧卡没关。
8. **缓存 VS Code 窗口元素**：`RootElement.FindAll(Children)` 在某些应用提供程序变慢时会耗 3 s+，
   每轮都做等于给每张卡加 3 s。v6 缓存窗口元素，只在 `.Current.Name` 抛异常（窗口没了）时才重新找。
9. `Submit ↵` 里那个 `↵` 是 U+21B5：脚本文件必须保持 **纯 ASCII**（用 `'Submit ' + [char]0x21B5` 拼），
   否则在 GBK(936) 代码页下 PowerShell 按 ANSI 读文件会解析失败。

## 六、可选：是否要长期驻留

用户通常只要"这一轮盯着"，任务结束就停。若要长期驻留，需先征得用户同意再注册计划任务（持久改动）。
