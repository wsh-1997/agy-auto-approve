# agy-auto-approve

Antigravity（agy）在 VS Code 里每次要执行命令都会弹一张权限卡，没有"永久允许"的开关。这个脚本常驻后台，看到卡片就选 "Yes, and always allow" 再 Submit，让 agy 一直跑下去。

它是 DSH（DeepSeek Harness）的一个 skill，也可以单独当 PowerShell 脚本用。

## 怎么做的

走 Windows UI Automation，直接对控件调 Invoke / Select，正常情况下不碰鼠标、不抢焦点；只有控件不支持这些 pattern 时才退回点鼠标。

下面几条都是踩过坑之后改的：

- 用 RuntimeId 判断是不是同一张卡。agy 连续发命令时，上一张刚关、下一张同文案的卡片立刻顶上来，只比文字或坐标会把新卡当成旧卡没关。
- 不用固定坐标。面板位置跟着窗口大小变，远程桌面切分辨率那一下 UIA 里的坐标是旧的，照着点会点到编辑器里。
- 按名字定点找 Submit / Skip / 单选框，不扫整棵 UI 树。整树扫一遍要 2~3 秒，一张卡扫几次就是十几秒；定点找单张 0.3~1.5 秒。
- 结构对不上就不点，日志里写一行 MANUAL NEEDED 交给人，不去猜坐标，也不会去点 No。

## 环境

Windows，PowerShell 5.1；`agy.exe` 在跑；VS Code 窗口标题以 `Visual Studio Code` 结尾；Antigravity 面板是打开的。卡片文案按英文匹配。

## 安装

```powershell
git clone https://github.com/wsh-1997/agy-auto-approve.git
cd agy-auto-approve
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

默认复制到 `%USERPROFILE%\.dsh\skills\agy-auto-approve`。

- `-Link`：不复制，建 junction 指向仓库里的 skill 目录，以后 `git pull` 就生效
- `-Uninstall`：卸掉

不想装到用户目录的话，也可以把仓库的 `skills` 目录加进 DSH profile 的 `customSkillDirs`。它的优先级是 300，比 `~/.dsh/skills`（400）高，同名会覆盖旧副本。

## 用

在 DSH 里说一句"盯着 agy"就行。手动起的话：

```powershell
$cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $env:USERPROFILE + '\.dsh\skills\agy-auto-approve\approve_watcher.ps1"'
$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $env:USERPROFILE }
"ReturnValue=$($r.ReturnValue) PID=$($r.ProcessId)"
```

用 WMI 起，父进程是 WmiPrvSE，DSH 重启不会顺手带走它。别用后台 job 起，会话重建会把整棵进程树杀掉，监听就静默没了。

日志在 `%USERPROFILE%\_dsh_shots\watcher.log`，卡片截图也在同一个目录（`hit_*.png`）。起来后第一行是 `=== watcher v6 started`，之后每分钟一条心跳：

```
heartbeat: alive  screen=2560x1440  poll=82ms  win=12ms rad=41ms  cards=7
```

`poll` 正常 60~100ms。

## 日志怎么看

- `AUTO-ALLOW ok row=radio-select submit=invoke ... seen2done=NNNms`：后台批掉了，NNN 是从看到卡片到关掉的耗时，300~1500ms 正常
- `AUTO-ALLOW ok row=click(...)`：控件不支持 pattern，用了鼠标，偶尔出现无所谓
- `ALERT still present after ...`：同一张卡（RuntimeId 没变）点完还在，一般重试就过；连着出现自己去点一下
- `MANUAL NEEDED ...`：结构校验没过，脚本故意不点，等人工
- `PATTERN-NOOP ...`：调用没生效，改用实时坐标单击，通常能自适应
- heartbeat 停了：进程没了，重开

`poll` 连续几秒说明 VS Code 那边的 UIA 卡住了（长流式输出，或者切分辨率），不是脚本的问题，审批会慢到三四秒，过一阵自己会好。

agy 长时间没有新 transcript 也不一定是卡死，可能是模型在想事情（实测一次 5~9 分钟）。看面板有没有 Thinking / Running、有没有新起的子进程、有没有没批的卡片再判断。

## 停

```powershell
$me = $PID
Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $me -and $_.Name -like 'powershell*' -and $_.CommandLine -like '*approve_watcher*' -and $_.CommandLine -notlike '*-Command*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```

`-notlike '*-Command*'` 别删。你自己这条查询命令的命令行里也带 `approve_watcher`，删了会把正在执行的 shell 一起杀掉。

## 注意

- 只支持 Windows，匹配规则假设卡片是英文，换语言要改 `Get-AllowRadio` 里的正则
- Submit 在 UIA 里的名字是 `Submit ↵`，那个 `↵` 是 U+21B5，脚本里用 `'Submit ' + [char]0x21B5` 拼出来，不要直接写字符
- `approve_watcher.ps1` 必须保持纯 ASCII。PowerShell 5.1 在 GBK 代码页下按 ANSI 读 .ps1，文件里真有一个 `↵` 会直接解析失败
- 面板整块跑到屏幕外时（窗口比屏幕宽），后台 invoke 还能用，鼠标兜底会记 `BLOCKED`

## License

Unlicense（public domain）。随便用，不用署名。
