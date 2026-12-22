# Windows 真機實測的共用函式（被 run-scenario.ps1 引用）
$script:Kit = Join-Path $env:LOCALAPPDATA 'AutoCutKit'
$script:E2e = Join-Path $PSScriptRoot 'e2e.cjs'
$script:Shot = Join-Path $PSScriptRoot 'screenshot.ps1'
$script:Releases = 'https://github.com/DONG113224/autocut-desktop-releases/releases/download'

# 公開日誌／附件的文字一律先過這個：網址參數遮掉、使用者資料夾換成 ~
function Mask([string]$m) {
  $m = $m -replace '(https?://[^\s?#]+)[?#]\S*', '$1?…'
  if ($env:USERPROFILE) { $m = $m.Replace($env:USERPROFILE, '~') }
  return $m
}
function Say([string]$m) {
  $m = Mask $m
  $l = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $m
  Write-Host $l
  if ($script:Out) { Add-Content -Path (Join-Path $script:Out 'scenario.log') -Value $l -Encoding utf8 }
}

# 只算這個程式自己的安裝資料夾（不要把雲端電腦上別的程式算進來）
$script:AppDir = Join-Path $env:LOCALAPPDATA 'Programs\autocut-desktop'
function Get-AppProcesses {
  Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like "$script:AppDir\*" }
}
# 剪片引擎（工具包裡的 Python）有沒有殘留
# 查詢失敗回 $null（＝無法確認），不能當成「沒有殘留」
function Get-EngineProcesses {
  try { return ,@(Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction Stop | Where-Object { $_.CommandLine -like "*AutoCutKit*app.py*" }) } catch { return $null }
}
# shell.log 裡「現在開著的這支程式」最後一次啟動之後的最後一個「畫面：階段｜標題」＋版本
# （只認正在跑的程式 pid 寫的啟動紀錄：舊紀錄、上一次的成功畫面不能讓這次假綠燈；Codex 第三輪 57、58）
function Get-LastScreen {
  $f = Join-Path $script:Kit 'shell.log'
  if (-not (Test-Path $f)) { return $null }
  $text = Get-Content $f -Raw -Encoding utf8
  $pids = @(Get-AppProcesses | ForEach-Object { [int]$_.Id })
  $starts = @([regex]::Matches($text, '啟動#\d+ 開始（版本 ([^、]+)、pid (\d+)') | Where-Object { $pids -contains [int]$_.Groups[2].Value })
  if (-not $starts.Count) { return $null }
  $st = $starts[$starts.Count - 1]
  $m = [regex]::Matches($text.Substring($st.Index), '畫面：([^｜\r\n]*)｜([^\r\n]*)')
  if (-not $m.Count) { return [pscustomobject]@{ phase = ''; title = ''; version = $st.Groups[1].Value; pid = [int]$st.Groups[2].Value } }
  $l = $m[$m.Count - 1]
  return [pscustomobject]@{ phase = $l.Groups[1].Value.Trim(); title = $l.Groups[2].Value.Trim(); version = $st.Groups[1].Value; pid = [int]$st.Groups[2].Value }
}
# 等程式離開檢查、停在一個畫面（最多 $sec 秒）
function Wait-Screen([int]$sec = 60) {
  $t0 = Get-Date
  do { $s = Get-LastScreen; if ($s -and $s.phase -notin 'checking', 'updating', 'starting', '') { return $s }; Start-Sleep -Seconds 1 } while (((Get-Date) - $t0).TotalSeconds -lt $sec)
  return $s
}
function Stop-App {
  $p = @(Get-AppProcesses)
  if ($p.Count) { Say ("關掉殘留的程式 {0} 個行程" -f $p.Count); $p | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Seconds 2 }
}

function Get-Installer([string]$ver) {
  $dir = Join-Path $env:RUNNER_TEMP 'installers'; New-Item -ItemType Directory -Force $dir | Out-Null
  $f = Join-Path $dir "autocut-setup-$ver.exe"
  if (-not (Test-Path $f)) {
    $url = "$script:Releases/v$ver/autocut-setup-$ver.exe"
    Say "下載 $url"
    Invoke-WebRequest -Uri $url -OutFile $f -UseBasicParsing
  }
  # 對 latest.yml 裡的 sha512，確認下載的安裝檔完整（排除「下載壞掉」造成的假問題）
  try {
    $ymlFile = "$f.latest.yml"
    Invoke-WebRequest -Uri "$script:Releases/v$ver/latest.yml" -OutFile $ymlFile -UseBasicParsing
    $yml = [IO.File]::ReadAllText($ymlFile, [Text.Encoding]::UTF8)
    $want = ([regex]::Match($yml, '(?m)^sha512:\s*(\S+)')).Groups[1].Value
    $sha = [Security.Cryptography.SHA512]::Create()
    $fs = [IO.File]::OpenRead($f); try { $got = [Convert]::ToBase64String($sha.ComputeHash($fs)) } finally { $fs.Dispose() }
    Say ("安裝檔 $ver 檢查碼：{0}" -f $(if ($got -eq $want) { '跟官方一致' } else { "不一致！官方 $want 實際 $got" }))
    if ($want -and $got -ne $want) { Remove-Item $f -Force; throw "安裝檔 $ver 下載不完整" }
  } catch { Say ("檢查碼比對失敗：{0}" -f $_) ; if ("$_" -match '不完整') { throw } }
  return $f
}

function Get-AppExe {
  $root = Join-Path $env:LOCALAPPDATA 'Programs'
  $c = Get-ChildItem $root -Recurse -Filter *.exe -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch 'nstall|elevate|crashpad' -and $_.Length -gt 50MB } | Sort-Object Length -Descending
  if (-not $c) { throw '找不到安裝好的主程式' }
  return $c[0].FullName
}

function Dump-Registry([string]$label) {
  $rows = foreach ($h in 'HKCU:', 'HKLM:') {
    Get-ChildItem "$h\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue | ForEach-Object {
      $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      if ($p.DisplayName -match 'AI|剪|autocut') { [pscustomobject]@{ hive = $h; key = $_.PSChildName; name = $p.DisplayName; version = $p.DisplayVersion; location = $p.InstallLocation; uninstall = $p.UninstallString } }
    }
  }
  $rows | ConvertTo-Json -Depth 3 | Set-Content -Path (Join-Path $script:Out "registry_$label.json") -Encoding utf8
  foreach ($r in $rows) { Say ("登錄檔：{0} 版本 {1} 位置 {2}" -f $r.name, $r.version, $r.location) }
}

function Dump-Shortcuts([string]$label) {
  $dirs = @('Desktop', 'CommonDesktopDirectory', 'Programs', 'CommonPrograms') | ForEach-Object { [Environment]::GetFolderPath($_) } | Where-Object { $_ -and (Test-Path $_) }
  $sh = New-Object -ComObject WScript.Shell
  $rows = foreach ($d in $dirs) {
    Get-ChildItem $d -Recurse -Filter *.lnk -ErrorAction SilentlyContinue | ForEach-Object {
      $l = $sh.CreateShortcut($_.FullName)
      $tp = $l.TargetPath
      if (-not $tp) {   # WScript.Shell 讀不到中文路徑時，改用 Shell.Application 讀捷徑目標
        try { $tp = (New-Object -ComObject Shell.Application).Namespace($_.DirectoryName).ParseName($_.Name).GetLink.Path } catch { $tp = '' }
      }
      if ($_.Name -cmatch 'AI |剪輯' -or $tp -like "*\Programs\autocut*") {
        [pscustomobject]@{ shortcut = $_.FullName; name = $_.BaseName; target = $tp; targetExists = [bool]($tp -and (Test-Path -LiteralPath $tp)); workingDir = $l.WorkingDirectory }
      }
    }
  }
  $rows | ConvertTo-Json -Depth 3 | Set-Content -Path (Join-Path $script:Out "shortcuts_$label.json") -Encoding utf8
  if (-not $rows) { Say "捷徑（$label）：沒有任何相關捷徑" }
  foreach ($r in @($rows)) { if ($r) { Say ("捷徑（{0}）：{1} → {2}（目標存在：{3}）" -f $label, $r.shortcut, $r.target, $r.targetExists) } }
  return @($rows)
}

function Dump-InstallDirs([string]$label) {
  $root = Join-Path $env:LOCALAPPDATA 'Programs'
  $lines = Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object { '{0}  ({1} 個檔案)' -f $_.FullName, (Get-ChildItem $_.FullName -Recurse -File -ErrorAction SilentlyContinue | Measure-Object).Count }
  $lines | Set-Content -Path (Join-Path $script:Out "installdirs_$label.txt") -Encoding utf8
  foreach ($l in $lines) { Say "安裝資料夾（$label）：$l" }
}

function Install-Version([string]$ver, [string]$file = '', [switch]$KeepRunning) {
  # -KeepRunning：裝之前不先關掉程式（模擬學員在殘留程式還在的情況下直接裝新版）
  $f = if ($file) { $file } else { Get-Installer $ver }
  if (-not $KeepRunning) { Stop-App }
  Say "靜默安裝 $ver（/S）"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath $f -ArgumentList '/S' -Wait -PassThru
  $sw.Stop()
  Say ("安裝 $ver 完成：結束碼 {0}，花 {1:N1} 秒" -f $p.ExitCode, $sw.Elapsed.TotalSeconds)
  for ($try = 2; $p.ExitCode -ne 0 -and $try -le 4; $try++) {
    # 記下來（這本身就是要回報的發現），再重裝一次看是不是偶發
    Add-Content -Path (Join-Path $script:Out 'installer-failures.txt') -Value ("{0}`t{1}`texit={2}`t{3:N1}s" -f (Get-Date -Format o), $ver, $p.ExitCode, $sw.Elapsed.TotalSeconds) -Encoding utf8
    # 找 Windows「應用程式錯誤」紀錄，看是哪個模組當掉
    try {
      $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = (Get-Date).AddMinutes(-2) } -MaxEvents 3 -ErrorAction Stop
      foreach ($e in $ev) { $m = ($e.Message -split "`r?`n" | Select-Object -First 6) -join ' / '; Say "Windows 錯誤紀錄：$m"; Add-Content (Join-Path $script:Out 'installer-failures.txt') $m -Encoding utf8 }
    } catch { Say "沒有找到 Windows 錯誤紀錄（$($_.Exception.Message)）" }
    Say "⚠️ 安裝程式結束碼不是 0（$($p.ExitCode)），等 10 秒重裝一次"
    Start-Sleep -Seconds 10
    $sw.Restart(); $p = Start-Process -FilePath $f -ArgumentList '/S' -Wait -PassThru; $sw.Stop()
    Say ("第 $try 次裝 $ver：結束碼 {0}，花 {1:N1} 秒" -f $p.ExitCode, $sw.Elapsed.TotalSeconds)
  }
  if ($p.ExitCode -ne 0) { throw "安裝 $ver 試了好幾次都失敗（結束碼 $($p.ExitCode)）" }
  if ($try -gt 2) { $script:Flaky += "安裝 $ver 第一次失敗、重裝才成功" }
  Start-Sleep -Seconds 5
  $running = @(Get-AppProcesses)
  if ($running.Count) { Say ("安裝完程式自己開起來了（{0} 個行程）：靜默安裝會自動執行；先關掉" -f $running.Count); Stop-App } else { Say '安裝完沒有自動開程式' }
  Add-Content -Path (Join-Path $script:Out 'install-times.txt') -Value ("{0}`t{1:N1}s`texit={2}" -f $ver, $sw.Elapsed.TotalSeconds, $p.ExitCode) -Encoding utf8
  return (Get-AppExe)
}

function Run-App([string]$exe, [string]$label, [string[]]$extra = @()) {
  Say "▶ 開程式量測：$label"
  & node $script:E2e run --exe $exe --label $label --out $script:Out --kit $script:Kit --shot $script:Shot @extra 2>&1 | ForEach-Object { $line = Mask "$_"; Write-Host $line; Add-Content -Path (Join-Path $script:Out 'scenario.log') -Value $line -Encoding utf8 }
  if ($LASTEXITCODE) { $script:Fails += "量測工具在 $label 出錯（結束碼 $LASTEXITCODE）" }
  Start-Sleep -Seconds 2
}

function Snap([string]$label, [switch]$Compare) {
  $a = @('snapshot', '--kit', $script:Kit, '--out', (Join-Path $script:Out "snapshot_$label.json"))
  if ($Compare) { $a += @('--compare', (Join-Path $script:Out 'dirty-manifest.json')) }
  & node $script:E2e @a 2>&1 | ForEach-Object { Write-Host $_; Add-Content -Path (Join-Path $script:Out 'scenario.log') -Value $_ -Encoding utf8 }
  $log = Join-Path $script:Kit 'shell.log'
  if (Test-Path $log) { Copy-Item $log (Join-Path $script:Out "shell_$label.log") -Force }
}

function New-DirtyBaseline {
  # 模擬「裝了 1.0.8、用過、資料很多」的學員
  $exe = Install-Version '1.0.8'
  Dump-Registry 'baseline-1.0.8'
  Dump-Shortcuts 'baseline-1.0.8' | Out-Null
  Run-App $exe 'baseline-1.0.8-first-launch' @('--timeout', '300', '--linger', '2000')
  if (-not (Test-Path $script:Kit)) { throw '1.0.8 開過一次後，使用者資料夾沒有出現' }
  Stop-App
  Snap 'baseline-clean'
  & node $script:E2e prep --kit $script:Kit --out $script:Out 2>&1 | ForEach-Object { Write-Host $_ }
  Snap 'baseline-dirty'
}

function Write-Summary {
  $md = @("## 情境 $script:Scenario", '', '| 量測 | 結果 | 視窗首次回應（秒） | 離開「正在檢查」（秒） | 最後畫面 |', '|---|---|---|---|---|')
  Get-ChildItem $script:Out -Filter '*.json' | Where-Object { $_.Name -notmatch '^(snapshot_|shortcuts_|registry_|dirty-)' } | Sort-Object LastWriteTime | ForEach-Object {
    $j = Get-Content $_.FullName -Raw | ConvertFrom-Json
    if ($j.label) {
      $f = if ($null -ne $j.msToFirstResponse) { '{0:N1}' -f ($j.msToFirstResponse / 1000) } else { '—' }
      $l = if ($null -ne $j.msToLeaveChecking) { '{0:N1}' -f ($j.msToLeaveChecking / 1000) } else { '—' }
      $md += "| $($j.label) | $($j.result) | $f | $l | $($j.finalTitle) |"
    }
  }
  $md += ''
  Get-ChildItem $script:Out -Filter 'snapshot_*.json' | Sort-Object LastWriteTime | ForEach-Object {
    $s = Get-Content $_.FullName -Raw | ConvertFrom-Json
    $md += ("- {0}：兄弟資料夾 {1}；VERSION={2}；資料完整={3}" -f $_.BaseName, (($s.siblings) -join ', '), $s.VERSION, $s.dataIntact)
  }
  $md | Set-Content -Path (Join-Path $script:Out 'summary.md') -Encoding utf8
  if ($env:GITHUB_STEP_SUMMARY) { $md | Add-Content -Path $env:GITHUB_STEP_SUMMARY -Encoding utf8 }
}

function Send-Keys([string]$keys) {
  # 模擬學員在鍵盤上按鍵：先把剪輯程式跳出的對話框（Windows 對話框類別 #32770）拉到最前面再按
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -Namespace E2e -Name Dlg -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr h, System.IntPtr l);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, System.IntPtr l);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
public static System.Collections.Generic.List<string> Found = new System.Collections.Generic.List<string>();
public static System.IntPtr FindDialog(uint[] pids) {
  System.IntPtr hit = System.IntPtr.Zero; Found.Clear();
  EnumWindows((h, l) => {
    uint pid; GetWindowThreadProcessId(h, out pid);
    if (System.Array.IndexOf(pids, pid) < 0 || !IsWindowVisible(h)) return true;
    var c = new System.Text.StringBuilder(256); GetClassName(h, c, 256);
    var t = new System.Text.StringBuilder(512); GetWindowText(h, t, 512);
    Found.Add(c + " | " + t);
    if (c.ToString() == "#32770" && hit == System.IntPtr.Zero) hit = h;
    return true; }, System.IntPtr.Zero);
  return hit;
}
'@ -ErrorAction SilentlyContinue
  $pids = [uint32[]]@(Get-AppProcesses | ForEach-Object { [uint32]$_.Id })
  $h = [E2e.Dlg]::FindDialog($pids)
  foreach ($w in [E2e.Dlg]::Found) { Say "程式的視窗：$w" }
  if ($h -ne [IntPtr]::Zero) { [E2e.Dlg]::SetForegroundWindow($h) | Out-Null; Start-Sleep -Milliseconds 600; Say '找到對話框，已拉到最前面' } else { Say '沒找到對話框（#32770），照樣按鍵' }
  [System.Windows.Forms.SendKeys]::SendWait($keys)
}

function Get-InstalledVersion {
  $r = foreach ($h in 'HKCU:', 'HKLM:') { Get-ChildItem "$h\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue | ForEach-Object { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } | Where-Object { $_.DisplayName -like 'AI *' } }
  return (@($r) | Select-Object -First 1).DisplayVersion
}

function Test-UpdateNow([string]$label, [string]$fromVer, [string]$expectVer) {
  # 學員實際會遇到的：程式開著 → 背景下載新版 → 跳「新版本已經下載好了」→ 按 Enter（預設＝現在更新）
  # 成功＝程式自己關掉、裝好新版、再自己打開；失敗＝跳錯誤、留下沒視窗的程式、版本沒變
  $exe = Get-AppExe
  Run-App $exe "$label-launch" @('--timeout', '300', '--linger', '1000', '--keep')
  $pending = Join-Path $env:LOCALAPPDATA 'autocut-desktop-updater\pending'
  Say "等 $fromVer 背景下載 $expectVer（看 $pending）"
  $sw = [Diagnostics.Stopwatch]::StartNew(); $got = $null
  while ($sw.Elapsed.TotalSeconds -lt 300 -and -not $got) {
    Start-Sleep -Seconds 5
    $got = Get-ChildItem $pending -Filter *.exe -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'temp-*' -and $_.Length -gt 50MB } | Select-Object -First 1
  }
  $res = [ordered]@{ label = $label; from = $fromVer; expect = $expectVer; downloaded = [bool]$got }
  if (-not $got) {
    Say '5 分鐘內沒有下載到新版安裝檔，截圖留證'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-no-download.png")
    $res.result = 'no-download'
  } else {
    Say ("新版安裝檔已下載：{0}（{1:N0} MB），{2:N0} 秒" -f $got.Name, ($got.Length / 1MB), $sw.Elapsed.TotalSeconds)
    Start-Sleep -Seconds 12
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-1-dialog.png")
    Say '模擬學員按 Enter（預設按鈕＝現在更新）'
    Send-Keys '{ENTER}'
    $t0 = Get-Date
    Start-Sleep -Seconds 8
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-2-after-enter.png")
    $ok = $false
    while (((Get-Date) - $t0).TotalSeconds -lt 120) {
      Start-Sleep -Seconds 5
      $v = Get-InstalledVersion
      $win = @(Get-AppProcesses | Where-Object { $_.MainWindowTitle })
      if ($v -eq $expectVer -and $win.Count) { $ok = $true; break }
    }
    $res.secondsToRelaunch = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
    Start-Sleep -Seconds 3
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-3-final.png")
    $procs = @(Get-AppProcesses)
    $res.installedVersion = Get-InstalledVersion
    $res.appProcesses = $procs.Count
    $res.windows = @($procs | Where-Object { $_.MainWindowTitle } | ForEach-Object { $_.MainWindowTitle })
    $res.result = if ($ok) { 'updated-and-reopened' } else { 'FAILED' }
    if (-not $ok) {
      $res.dialogs = @(Get-WindowsOfApp)
      # 殘留的程式是哪幾個、有沒有回應（找原因用）
      # 只記程式種類（--type=…）和有沒有回應，不記完整指令（公開日誌）
      $res.leftover = @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -like "$script:AppDir\*" } | ForEach-Object { $gp = Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue; $ty = ([regex]::Match([string]$_.CommandLine, '--type=(\S+)')).Groups[1].Value; '{0} responding={1} type={2}' -f $_.ProcessId, $gp.Responding, $(if ($ty) { $ty } else { 'main' }) })
      foreach ($l in $res.leftover) { Say "殘留程式：$l" }
    }
    Say ("按 Enter 後：結果 {0}；裝好的版本 {1}；程式行程 {2} 個；視窗 {3}；花 {4} 秒" -f $res.result, $res.installedVersion, $res.appProcesses, ($res.windows -join ' | '), $res.secondsToRelaunch)
  }
  $res | ConvertTo-Json -Depth 3 | Set-Content (Join-Path $script:Out "$label-update.json") -Encoding utf8
  Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value ("- 按「現在更新」{0}：{1} → {2}，結果 **{3}**，裝好的版本 {4}，視窗 {5}" -f $label, $fromVer, $expectVer, $res.result, $res.installedVersion, ($res.windows -join ' | ')) -Encoding utf8 -ErrorAction SilentlyContinue
  return $res
}

function Use-LocalUpdateServer([string]$dir) {
  # 不發佈任何東西：把本機資料夾當成更新來源，再把裝好的程式的更新設定指過來
  if (-not (Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction SilentlyContinue)) { Start-Process -FilePath python -ArgumentList '-m', 'http.server', '8765', '--bind', '127.0.0.1' -WorkingDirectory $dir -WindowStyle Hidden | Out-Null; Start-Sleep -Seconds 3 }
  $yml = Join-Path (Split-Path (Get-AppExe)) 'resources\app-update.yml'
  # 公開日誌不印原本的更新設定內容，只說有沒有、改成本機來源
  Say ('原本的更新設定在不在：' + (Test-Path $yml))
  "provider: generic`nurl: http://127.0.0.1:8765/`nupdaterCacheDirName: autocut-desktop-updater`n" | Set-Content -Path $yml -Encoding utf8 -NoNewline
  Say '更新設定改成本機來源（127.0.0.1:8765）'
  try { $r = Invoke-WebRequest 'http://127.0.0.1:8765/latest.yml' -UseBasicParsing; Say ('本機更新來源 latest.yml 讀得到：' + ([Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) -split "`n")[0]) } catch { Say "本機更新來源讀不到：$_" }
}

function Get-WindowsOfApp {
  # 列出畫面上看得到的錯誤／詢問視窗（含安裝程式跳的）
  Add-Type -AssemblyName System.Windows.Forms
  $sh = New-Object -ComObject Shell.Application
  @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -and ($_.MainWindowTitle -match 'AI|剪輯' -or $_.ProcessName -match 'setup|Au_|Uninstall') } | ForEach-Object { '{0} | {1}' -f $_.ProcessName, $_.MainWindowTitle })
}

function Test-ShortcutAfterStuck([string]$label) {
  # 學員卡住後最常做的事：把錯誤視窗按掉、再點桌面捷徑
  foreach ($w in Get-WindowsOfApp) { Say "畫面上的視窗：$w" }
  Send-Keys '{ENTER}'
  Start-Sleep -Seconds 3
  $lnk = Get-ChildItem ([Environment]::GetFolderPath('Desktop')) -Filter '*.lnk' | Where-Object { $_.Name -match '剪輯' } | Select-Object -First 1
  $before = @(Get-AppProcesses).Count
  Say "點桌面捷徑：$($lnk.Name)（點之前程式行程 $before 個）"
  Start-Process -FilePath $lnk.FullName
  Start-Sleep -Seconds 25
  $procs = @(Get-AppProcesses)
  $wins = @($procs | Where-Object { $_.MainWindowTitle } | ForEach-Object { $_.MainWindowTitle })
  & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-click-shortcut.png")
  $opens = $wins.Count -gt 0
  $scr = Wait-Screen 30
  Say ("點捷徑後程式停在：{0}" -f $(if ($scr) { "$($scr.phase)｜$($scr.title)" } else { '（shell.log 沒有畫面紀錄）' }))
  Say ("點捷徑 25 秒後：程式行程 {0} 個、看得到的視窗 {1}（{2}）" -f $procs.Count, $wins.Count, $(if ($opens) { '有打開' } else { '打不開' }))
  $r = [pscustomobject]@{ label = $label; processesBefore = $before; processesAfter = $procs.Count; windows = $wins; opens = $opens; screen = $scr }
  $r | ConvertTo-Json | Set-Content (Join-Path $script:Out "$label-shortcut.json") -Encoding utf8
  return $r
}

function Remove-App {
  # 整個解除安裝（使用者資料夾 AutoCutKit 不動），讓下一輪從頭開始
  Stop-App
  $u = foreach ($h in 'HKCU:', 'HKLM:') { Get-ChildItem "$h\Software\Microsoft\Windows\CurrentVersion\Uninstall" -ErrorAction SilentlyContinue | ForEach-Object { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } | Where-Object { $_.DisplayName -like 'AI *' } }
  foreach ($x in @($u)) {
    if (-not $x) { continue }
    $exe = ([regex]::Match($x.UninstallString, '^"([^"]+)"')).Groups[1].Value
    Say "解除安裝 $($x.DisplayName)"
    Start-Process -FilePath $exe -ArgumentList '/S', '/currentuser' -Wait
    Start-Sleep -Seconds 5
  }
  Remove-Item (Join-Path $env:LOCALAPPDATA 'autocut-desktop-updater') -Recurse -Force -ErrorAction SilentlyContinue
}
