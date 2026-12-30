# Windows 安装包冒烟测试(2026-11-07):在一次性的 GitHub runner 上真装、真升级、真卸载。
#   · 安装目录故意带空格、单引号、方括号和中文;
#   · TUN 组件按 App 真正的注册脚本建服务(源码里的 tool/print_win_helper.dart 生成,不在这里另抄规则);
#   · 升级前先以管理员直跑一份 TUN 组件占着文件,看安装器能不能把它结束掉;
#   · 升级后服务还在不在、还能不能用(2026-11-07 起升级保留服务)。
#     注意:这里的"升级"是同一个安装包覆盖自己,旧卸载程序就是新代码;
#     从老版本(≤5.2.6,旧卸载程序会删服务)升上来的路径这里测不到。
# 只在 CI 里跑(会装服务、改系统),本机不要跑。
param(
  [Parameter(Mandatory)][string]$Installer,
  [Parameter(Mandatory)][string]$Bin,        # 主程序文件名(不带 .exe)
  [Parameter(Mandatory)][string]$AppName,
  [Parameter(Mandatory)][string]$AppNameEn,
  [Parameter(Mandatory)][string]$AppId
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw '只在一次性的 CI runner 上跑' }

$fail = [System.Collections.Generic.List[string]]::new()
$warn = [System.Collections.Generic.List[string]]::new()
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { "✅ $name" } else { "❌ $name $detail"; $script:fail.Add($name) }
}
function Note([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { "✅ $name" } else { "⚠️ $name $detail"; $script:warn.Add($name) }
}
function Retry([scriptblock]$cond, [int]$sec = 30) {
  $end = (Get-Date).AddSeconds($sec)
  while ((Get-Date) -lt $end) { try { if (& $cond) { return $true } } catch {} ; Start-Sleep -Milliseconds 500 }
  return $false
}
function Run([string]$exe, [string]$argLine, [int]$sec = 600) {
  $p = Start-Process -FilePath $exe -ArgumentList $argLine -PassThru
  if (-not $p.WaitForExit($sec * 1000)) { throw "超时: $exe" }
  return $p.ExitCode
}
function PeMachine([string]$f) {
  $r = [IO.BinaryReader]::new([IO.File]::OpenRead($f))
  try { $r.BaseStream.Position = 0x3c; $o = $r.ReadInt32(); $r.BaseStream.Position = $o + 4; return $r.ReadUInt16() } finally { $r.Dispose() }
}
# 经命名管道发一个 HTTP 请求。客户端是这个 PowerShell,不是登记的 App —— 组件应该拒绝(这正好证明它在跑、在核对)。
function PipeGet([string]$pipe, [string]$path) {
  $name = $pipe -replace '^\\\\\.\\pipe\\', ''
  $c = [System.IO.Pipes.NamedPipeClientStream]::new('.', $name, [System.IO.Pipes.PipeDirection]::InOut)
  try {
    $c.Connect(5000)
    $req = [Text.Encoding]::ASCII.GetBytes("GET $path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $c.Write($req, 0, $req.Length); $c.Flush()
    $buf = New-Object byte[] 4096; $sb = [Text.StringBuilder]::new()
    while (($n = $c.Read($buf, 0, $buf.Length)) -gt 0) { [void]$sb.Append([Text.Encoding]::ASCII.GetString($buf, 0, $n)) }
    return $sb.ToString()
  } finally { $c.Dispose() }
}

# 失败时打印现场。公开仓库的日志:Inno 日志只留和服务/报错相关的行,不整份贴。
function ShowInnoLog([string]$file) {
  try {
    "--- $(Split-Path -Leaf $file)"
    if (-not (Test-Path -LiteralPath $file)) { '(没有这个日志)'; return }
    Get-Content -LiteralPath $file | Where-Object { $_ -match 'helper service|not restoring|error|failed|unable|Exit code|Deferring|in use|Cannot|Failed to' } |
      Select-Object -Last 60
  } catch { "读日志失败: $_" }
}
# 失败时看原始日志最后几十行(上面的过滤会漏掉没带关键字的那行,2026-11-30)
function ShowLogTail([string]$file, [int]$n = 40) {
  try {
    "--- $(Split-Path -Leaf $file) 最后 $n 行"
    if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file | Select-Object -Last $n }
  } catch { "读日志失败: $_" }
}
function ShowServiceState([string]$name) {
  try {
    $s = Get-CimInstance Win32_Service -Filter "Name='$name'"
    if ($s) { "--- 服务状态: State=$($s.State) ExitCode=$($s.ExitCode) ServiceSpecificExitCode=$($s.ServiceSpecificExitCode) ProcessId=$($s.ProcessId)" }
    else { '--- 服务不存在' }
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = (Get-Date).AddMinutes(-15) } -MaxEvents 80 -ErrorAction SilentlyContinue |
      Where-Object { $_.Message -match [regex]::Escape($name) } | Select-Object -First 10 |
      ForEach-Object { "$($_.TimeCreated.ToString('HH:mm:ss')) id=$($_.Id) $($_.Message -replace '\s+', ' ')" }
  } catch { "读服务状态失败: $_" }
}

$root = "C:\Apex CI\O'Brien’s [x] 测试"  # ’ 是 PowerShell 的另一种单引号(2026-11-08 审计)
$log = Join-Path $env:RUNNER_TEMP 'apex-smoke'
New-Item -ItemType Directory -Force -Path $log | Out-Null
"installer=$Installer  bin=$Bin  appName=$AppName  dir=$root"

# ─── A. 全新安装 ─────────────────────────────────────────────────────────
$code = Run $Installer "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR=`"$root`" /LOG=`"$log\install.log`""
Check '静默安装退出码 0' ($code -eq 0) "exit=$code"
$main = Join-Path $root "$Bin.exe"
Check '主程序装上了' (Test-Path -LiteralPath $main) $main
$helper = Get-ChildItem -LiteralPath $root -Filter '*HelperService.exe' | Select-Object -First 1
$core = Get-ChildItem -LiteralPath $root -Filter '*Core.exe' | Select-Object -First 1
Check 'TUN 组件装上了' ($null -ne $helper)
Check '内核装上了' ($null -ne $core)
foreach ($f in @($main, $helper.FullName, $core.FullName, (Join-Path $root 'flutter_windows.dll'))) {
  if ($f -and (Test-Path -LiteralPath $f)) { Check "64 位: $(Split-Path -Leaf $f)" ((PeMachine $f) -eq 0x8664) }
}
Check '卸载程序在' (Test-Path -LiteralPath (Join-Path $root 'unins000.exe'))
$k64 = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{$AppId}_is1"
$k32 = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{$AppId}_is1"
$key = if (Test-Path $k64) { $k64 } elseif (Test-Path $k32) { $k32 } else { $null }
Check '「应用和功能」里有这一项' ($null -ne $key)
if ($key) { "  卸载项在 $(if ($key -eq $k32) {'32 位'} else {'64 位'}) 视图" }

# ─── B. 按 App 的方式注册 TUN 组件 ───────────────────────────────────────
$svcName = $null
if (Test-Path 'tool/print_win_helper.dart') {
  $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $keyFile = Join-Path $log 'key'
  Set-Content -NoNewline -LiteralPath $keyFile -Value (-join ((1..32) | ForEach-Object { '{0:x2}' -f (Get-Random -Maximum 256) }))
  $done = Join-Path $log 'done'
  $j = dart tool/print_win_helper.dart --app-name-en $AppNameEn --app-name $AppName --install-dir $root `
         --client-exe-name $Bin --client-sid $sid --auth-source $keyFile --done $done | ConvertFrom-Json
  $svcName = $j.service
  Check 'App 算出的组件路径就是装上的那个' ($j.helperExe -eq $helper.FullName) "app=$($j.helperExe) installed=$($helper.FullName)"
  powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $j.encoded
  Check '注册脚本跑完' (Retry { Test-Path -LiteralPath $done } 60)
  $svc = Get-CimInstance Win32_Service -Filter "Name='$svcName'"
  Check '服务命令行逐字一致' ($svc.PathName -eq $j.binPath) "got: $($svc.PathName)"
  Check '服务在跑' (Retry { (Get-Service $svcName).Status -eq 'Running' } 20)
  Start-Sleep -Seconds 1
  $r = ''
  try { $r = PipeGet $j.pipe '/version' } catch { $r = "$_" }
  Check '组件在管道上答话,并拒绝冒充的程序' ($r -match 'x-apex-helper-reject: exe_mismatch') $r
} else {
  Note '源码里没有 tool/print_win_helper.dart(老版本),跳过组件注册' $false
}

# ─── C. 覆盖升级 ─────────────────────────────────────────────────────────
# 升级前以管理员直跑一份组件(App 装服务失败时的兜底形态),看安装器能不能结束它
# 带全套参数、换一个服务名(不和上面的服务抢管道名),否则它一启动就因缺参数自己退出,这项就测了个寂寞
$sid2 = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$k2 = Join-Path $log 'key2'; Set-Content -NoNewline -LiteralPath $k2 -Value 'smoke'
$direct = Start-Process -FilePath $helper.FullName -PassThru -ArgumentList `
  "--auth-file `"$k2`" --service-name smokeDirect --client-exe `"$main`" --client-sid $sid2"
Start-Sleep -Seconds 2
$directUp = -not $direct.HasExited
Note '直跑的组件起来了(下面这项才有意义)' $directUp
$code = Run $Installer "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /LOG=`"$log\upgrade.log`""
Check '覆盖升级退出码 0' ($code -eq 0) "exit=$code"
Check '升级后主程序还在' (Test-Path -LiteralPath $main)
# 普通升级不能留下"重启后删除 / 替换"(2026-12-28:旧卸载程序带 uninsrestartdelete 时,把一时没放开的
# TUN 组件登记成重启后删除 → 重启就删掉新装的;再装一次被 Inno 以"上次安装没完成"拦下,退出码 8)
$pfro = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
$pendC = @((Get-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations | Where-Object { $_ -and $_.Contains($root) })
Check '普通升级后没有待重启处理的文件' ($pendC.Count -eq 0) ($pendC -join ' | ')
if ($pendC.Count -gt 0) {
  Get-Content -LiteralPath "$log\upgrade.log" -Encoding UTF8 | Where-Object { $_ -match 'in use|restart|Restart Manager|pending' } | Select-Object -Last 30
}
if ($directUp) { Note '升级时结束了直跑的组件' ($direct.HasExited) '(安装器没能结束占着文件的组件)' }
if (-not $direct.HasExited) { Stop-Process -Id $direct.Id -Force -ErrorAction SilentlyContinue }
if ($svcName) {
  # 2026-11-07 起升级保留服务(update_installer.iss RestoreHelperService);同版本覆盖时服务没被删,这里实际测的是停了之后重新启动
  $failBeforeUpgradeChecks = $fail.Count
  Check '升级后 TUN 服务还在(不用重新授权)' ($null -ne (Get-Service $svcName -ErrorAction SilentlyContinue))
  Check '升级后 TUN 服务在跑' (Retry { (Get-Service $svcName).Status -eq 'Running' } 20)
  $r2 = ''
  try { $r2 = PipeGet $j.pipe '/version' } catch { $r2 = "$_" }
  Check '升级后组件照常在管道上答话' ($r2 -match 'x-apex-helper-reject: exe_mismatch') $r2
  $p2 = (Get-CimInstance Win32_Service -Filter "Name='$svcName'").PathName
  Check '升级后服务命令行没变' ($p2 -eq $j.binPath) "got: $p2"
  if ($fail.Count -gt $failBeforeUpgradeChecks) {
    ShowServiceState $svcName; ShowInnoLog (Join-Path $log 'upgrade.log')
    Get-Content -LiteralPath (Join-Path $log 'upgrade.log') | Where-Object { $_ -match 'app dir|saved cmd|dir-hit' }
  }
}

# ─── E. 升级时主程序被别的程序占着(2026-12-28) ─────────────────────────
# 用户现场:升级弹「MoveFile 失败;错误代码 5。拒绝访问」+ 重试 / 跳过 / 关闭。占着的不是我们的进程
# (杀毒软件、别的用户账号里开着的 App)。这里用 SYSTEM 身份的进程只读占住主程序(安装器按名字结束的
# 只有我们自己的进程),进程名带中文,看:安装器不弹框、换不掉的登记成重启后替换、日志里查出是谁占着。
# 旧版安装脚本在这里会因 /SUPPRESSMSGBOXES 默认选"中止"而失败。
$lockExe = Join-Path $log '占用测试.exe'
Copy-Item -LiteralPath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Destination $lockExe -Force
Set-Content -LiteralPath (Join-Path $log 'lock-target.txt') -Value $main -Encoding UTF8
$ready = Join-Path $log 'lock-ready'
Remove-Item -LiteralPath $ready -ErrorAction SilentlyContinue
Set-Content -LiteralPath (Join-Path $log 'lock.ps1') -Encoding UTF8 -Value @'
$t = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'lock-target.txt') -Encoding UTF8 | Select-Object -First 1)
$f = [IO.File]::Open($t, 'Open', 'Read', 'Read')
Set-Content -LiteralPath (Join-Path $PSScriptRoot 'lock-ready') -Value $PID
Start-Sleep -Seconds 600
$f.Close()
'@
$task = 'ApexSmokeLock'
$act = New-ScheduledTaskAction -Execute $lockExe -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $log 'lock.ps1')`""
Register-ScheduledTask -TaskName $task -Action $act -User 'NT AUTHORITY\SYSTEM' -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName $task
$locked = Retry { Test-Path -LiteralPath $ready } 30
Note '占用进程起来了(下面几项才有意义)' $locked
$code = Run $Installer "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /LOG=`"$log\inuse.log`""
Check '主程序被占着时升级退出码 0(不弹重试/跳过框)' ($code -eq 0) "exit=$code"
$lockAlive = $locked -and (Get-Process -Id ([int](Get-Content -LiteralPath $ready | Select-Object -First 1)) -ErrorAction SilentlyContinue)
$inuse = if (Test-Path -LiteralPath "$log\inuse.log") { Get-Content -LiteralPath "$log\inuse.log" -Encoding UTF8 } else { @() }
if ($lockAlive) {
  Check '日志记下了被占着的主程序' ([bool]($inuse | Where-Object { $_ -match "file in use: $([regex]::Escape("$Bin.exe"))" }))
  Check '日志查出了占用的程序(中文名没乱码)' ([bool]($inuse | Where-Object { $_ -match 'files in use by: .*占用测试\.exe' })) (($inuse | Where-Object { $_ -match 'files in use by|who-locks' }) -join ' / ')
  $pend = @((Get-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations)
  Check '主程序登记成了重启后替换' ([bool]($pend | Where-Object { $_ -like "*\$Bin.exe" -and $_.Contains($root) })) (($pend | Where-Object { $_.Contains($root) }) -join ' | ')
} else {
  Note '占用进程在安装时被结束了,重启后替换这条路没测到' $false
  ($inuse | Where-Object { $_ -match 'in use|who-locks|Restart Manager' }) | Select-Object -Last 20
}
if ($fail.Count -gt 0) { ShowLogTail "$log\inuse.log" 60 }
Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
Get-Process | Where-Object { $_.Path -eq $lockExe } | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
# 还没重启就再装一次:这时登记表里留着上一次的"重启后替换",安装程序并不会拒绝(CI 实测 exit=0)。
# 新安装包要在装之前删掉上一次的临时文件,否则下次重启系统会把它盖到刚装的文件上(新旧混装)。
if ($lockAlive) {
  $pend = @((Get-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations)
  $staleSrc = @(for ($i = 0; $i + 1 -lt $pend.Count; $i += 2) { $x = $pend[$i] -replace '^[*!\d]*\\\?\?\\', ''; if ($x.StartsWith($root)) { $x } })
  Note '再装之前确实留着上一次的临时文件(下面两项才有意义)' ($staleSrc.Count -gt 0 -and (Test-Path -LiteralPath $staleSrc[0]))
  $code2 = Run $Installer "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /LOG=`"$log\again.log`""
  Check '没重启就再装一次退出码 0' ($code2 -eq 0) "exit=$code2"
  $alive = @($staleSrc | Where-Object { Test-Path -LiteralPath $_ })
  Check '再装时删掉了上一次的临时文件(重启不会把旧文件盖回来)' ($alive.Count -eq 0) ($alive -join ' | ')
  if ($fail.Count -gt 0) { ShowLogTail "$log\again.log" 60 }
}
# 模拟重启:把登记在本安装目录下的替换现在做掉,并从登记表里删掉(否则 D 里安装目录删不干净)
$pend = @((Get-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations)
if ($pend.Count -ge 2) {
  $keep = [System.Collections.Generic.List[string]]::new()
  for ($i = 0; $i + 1 -lt $pend.Count; $i += 2) {
    # 条目形如 \??\C:\x;新版 Windows 带标记前缀:来源 *1\??\C:\x,目标 *1!\??\C:\y(CI 实测)。目标为空 = 删除
    $src = $pend[$i] -replace '^[*!\d]*\\\?\?\\', ''
    $dst = $pend[$i + 1] -replace '^[*!\d]*\\\?\?\\', ''
    if ($src.StartsWith($root) -or ($dst -and $dst.StartsWith($root))) {
      # 来源已经不在的条目系统会直接跳过(目标不动),这里照做
      if (-not (Test-Path -LiteralPath $src)) { continue }
      try {
        if ($dst) { Move-Item -LiteralPath $src -Destination $dst -Force } else { Remove-Item -LiteralPath $src -Force }
      } catch { "模拟重启替换失败: $src -> $dst : $_" }
    } else { $keep.Add($pend[$i]); $keep.Add($pend[$i + 1]) }
  }
  if ($keep.Count -gt 0) { Set-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -Value ([string[]]$keep) -Type MultiString }
  else { Remove-ItemProperty -LiteralPath $pfro -Name PendingFileRenameOperations -ErrorAction SilentlyContinue }
}
if ($lockAlive) {
  $left = @(Get-ChildItem -LiteralPath $root -Filter 'is-*.tmp' -Force -ErrorAction SilentlyContinue)
  Check '模拟重启后主程序就位(没有临时文件留下)' ((Test-Path -LiteralPath $main) -and $left.Count -eq 0) (($left | ForEach-Object Name) -join ', ')
}

# ─── D. 卸载 ─────────────────────────────────────────────────────────────
$code = Run (Join-Path $root 'unins000.exe') "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log\uninstall.log`""
"卸载程序第一段退出码 $code"
# 第一段马上退出,真正干活的是带 /SECONDPHASE 的子进程
Check '卸载跑完(卸载项消失)' (Retry { -not ($key -and (Test-Path $key)) } 180)
Check '安装目录删掉了' (Retry { -not (Test-Path -LiteralPath $root) } 60) ((Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 10 | ForEach-Object FullName) -join '; ')
if ($fail -contains '安装目录删掉了') {
  ShowInnoLog (Join-Path $log 'uninstall.log')
  ShowLogTail (Join-Path $log 'uninstall.log') 40
  # 目录还在但上面列不出东西:用 cmd 再列一遍(含隐藏 / 系统属性),再看是谁占着这个目录
  "--- 目录剩余(cmd dir /a /s)"; cmd /c "dir /a /s /b `"$root`"" 2>&1 | Select-Object -First 20
  "--- 当前工作目录在里面的进程"
  Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root) } | ForEach-Object { "$($_.ProcessId) $($_.Name)" }
}
if ($svcName) { Check '服务删掉了' (Retry { -not (Get-Service $svcName -ErrorAction SilentlyContinue) } 30) }
Check '没有残留进程' (-not (Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($root) }))

# ─── 收尾 ────────────────────────────────────────────────────────────────
if ($svcName) { sc.exe delete $svcName *> $null }
Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
""
"警告 $($warn.Count) 项: $($warn -join ' / ')"
"失败 $($fail.Count) 项: $($fail -join ' / ')"
if ($fail.Count -gt 0) { exit 1 }
# 明确以 0 结束:不写的话 GitHub 用最后一个外部命令的退出码(上面收尾的 sc.exe delete
# 在服务已被卸载删掉时返回非 0),全部通过也显示 exit code 1(2026-11-30)。
exit 0
