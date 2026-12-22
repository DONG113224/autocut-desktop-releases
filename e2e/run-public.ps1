# 公開倉庫的 Windows 真機實測：只有測試步驟，不含程式原始碼。
# 要測的新版安裝檔放在這個倉庫的「草稿 release」（不公開），由 workflow 下載到 $env:E2E_SRV。
#   U  學員手上真的舊版（1.0.9 或 1.0.11，從公開下載頁抓）→ 本機更新來源放新版 → 等它下載好 → 按 Enter（＝現在更新）
#      → 看有沒有自己關掉、裝好新版、再自己打開；之後再點一次捷徑確認開得起來
#   L  剪片環境真的裝好（照程式自己的安裝流程＋15 首音樂）後，第二、三次開程式「點開到視窗看得到」幾秒、檢查中再點一次會怎樣
# 不登入、不碰任何帳號資料；截圖只拍程式視窗。
param(
  [Parameter(Mandatory)][ValidateSet('U', 'L')][string]$Kind,
  [Parameter(Mandatory)][string]$From,   # U：舊版版號；L：要量的版本（'new'＝草稿裡的新版，或公開版版號）
  [string]$Label = ''
)
$ErrorActionPreference = 'Continue'
. "$PSScriptRoot/lib.ps1"
$script:Shot = Join-Path $PSScriptRoot 'screenshot.ps1'
if (-not $env:RUNNER_TEMP) { $env:RUNNER_TEMP = $env:TEMP }
$script:Scenario = if ($Label) { $Label } else { "$Kind-$From" }
$script:Out = Join-Path (Join-Path $env:RUNNER_TEMP 'e2e-out') $script:Scenario
New-Item -ItemType Directory -Force $script:Out | Out-Null
$newExe = Get-ChildItem $env:E2E_SRV -Filter 'autocut-setup-*.exe' | Select-Object -First 1
$newVer = ([regex]::Match((Get-Content (Join-Path $env:E2E_SRV 'latest.yml') -Raw), '(?m)^version:\s*(\S+)')).Groups[1].Value

Say "情境 $script:Scenario 開始；新版 $newVer（$($newExe.Name)）"
Say ("系統：{0}" -f (Get-CimInstance Win32_OperatingSystem).Caption)
Say ("node {0}；python {1}" -f (node -v), (python --version 2>&1))

function Install-Env {
  # 用程式自己的安裝流程把剪片環境裝好（-Yes 不跳視窗）；雲端電腦的 Python 3.12 由 workflow 先裝，ffmpeg 用 choco 先裝
  Say '照程式自己的安裝流程裝環境（install_win.ps1 -Yes -NoPause）'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:Kit 'tools\install_win.ps1') -Yes -NoPause *>&1 | Tee-Object -FilePath (Join-Path $script:Out 'install-env.log') | Out-Null
  $code = $LASTEXITCODE
  if ($code -ne 0 -or -not (Test-Path (Join-Path $script:Kit '.venv\Scripts\python.exe'))) { throw "裝剪片環境失敗（結束碼 $code）" }
  Say ("裝環境結束：結束碼 {0}，花 {1:N0} 秒；.venv 在不在：{2}" -f $LASTEXITCODE, $sw.Elapsed.TotalSeconds, (Test-Path (Join-Path $script:Kit '.venv\Scripts\python.exe')))
  $bgm = Join-Path $script:Kit 'bgm'; New-Item -ItemType Directory -Force $bgm | Out-Null
  $ff = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
  for ($i = @(Get-ChildItem $bgm -Filter *.mp3).Count; $i -lt 15; $i++) { & $ff -v error -y -f lavfi -i "sine=frequency=$(200 + $i * 30):duration=90" -b:a 128k (Join-Path $bgm "e2e-$i.mp3") }
  Say ("音樂 {0} 首" -f @(Get-ChildItem $bgm -Filter *.mp3).Count)
}

# 正常關閉：點開、等視窗出現、按右上角關閉（不是強制殺），看程式和剪片引擎有沒有全部結束
function Test-NormalClose([string]$exe, [string]$label) {
  Stop-App
  $p = Start-Process -FilePath $exe -PassThru
  $t0 = Get-Date; $win = $null
  while (((Get-Date) - $t0).TotalSeconds -lt 60 -and -not $win) { Start-Sleep -Milliseconds 500; $win = Get-AppProcesses | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1 }
  if (-not $win) { Say "$label：60 秒內沒看到視窗"; return [ordered]@{ windowSeen = $false; closed = $false } }
  Start-Sleep -Seconds 8
  # 按關閉前先記下程式開著哪些視窗（有對話框擋著時，Windows 會不理主視窗的關閉）
  $titles = @(Get-AppProcesses | Where-Object { $_.MainWindowHandle -ne 0 } | ForEach-Object { "[{0}]" -f $_.MainWindowTitle }) -join ' '
  Say "$label：按關閉前開著的視窗 $titles"
  & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-before-close.png")
  $sent = $win.CloseMainWindow()
  Say "$label：關閉要求送出去了嗎：$sent"
  $t1 = Get-Date
  while (((Get-Date) - $t1).TotalSeconds -lt 30 -and (@(Get-AppProcesses).Count -or (Get-EngineProcesses).Count)) { Start-Sleep -Milliseconds 500 }
  $left = @(Get-AppProcesses).Count; $engs = Get-EngineProcesses
  if ($left) {
    $after = @(Get-AppProcesses | Where-Object { $_.MainWindowHandle -ne 0 } | ForEach-Object { "[{0}]" -f $_.MainWindowTitle }) -join ' '
    Say "$label：關不掉，還開著的視窗 $after"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script:Shot -Path (Join-Path $script:Out "$label-after-close.png")
  }
  $eng = if ($null -eq $engs) { '無法確認' } else { $engs.Count }
  # 注意：公開實測不登入，引擎不會啟動；這格驗的是「外殼按關閉會真的結束、沒有殘留」。登入後開著引擎再關閉，要用測試版另外驗。
  $r = [ordered]@{ windowSeen = $true; closed = ($left -eq 0 -and $eng -eq 0); appLeft = $left; engineLeft = $eng; engineStarted = $false; seconds = [math]::Round(((Get-Date) - $t1).TotalSeconds, 1) }
  Say ("$label：按關閉後 {0} 秒，程式剩 {1} 個、剪片引擎剩 {2} 個" -f $r.seconds, $left, $eng)
  return $r
}

# 每一格的「通過條件」：有一項不符合就記下來，最後結束碼不是 0（Actions 顯示紅燈）
$script:Fails = @(); $script:Flaky = @()
# 停在這些畫面＝正常（雲端電腦沒有剪片環境、也不登入）；error 或一直在檢查＝不正常
$okScreens = 'need-setup', 'need-login'
function Expect([bool]$ok, [string]$what) { if (-not $ok) { $script:Fails += $what; Say "❌ 沒通過：$what" } }

$summary = [ordered]@{ scenario = $script:Scenario; newVersion = $newVer }
try {
  if ($Kind -eq 'U') {
    Install-Version $From | Out-Null
    Run-App (Get-AppExe) "$script:Scenario-0-first-launch" @('--timeout', '180')
    Stop-App
    Use-LocalUpdateServer $env:E2E_SRV
    $r = Test-UpdateNow "$script:Scenario-update" $From $newVer
    $summary.update = $r.result; $summary.installedVersion = $r.installedVersion; $summary.secondsToRelaunch = $r.secondsToRelaunch
    # 重開的真的是新版、而且停在正常畫面（不是錯誤、不是一直檢查）
    # 版本看程式自己寫的啟動紀錄（主程式檔的版本資訊沒改寫，會是 Electron 的版本）
    $summary.screenAfterUpdate = Wait-Screen 60
    $summary.runningVersion = if ($summary.screenAfterUpdate) { $summary.screenAfterUpdate.version } else { $null }
    Say ("更新後跑的版本：{0}；畫面：{1}" -f $summary.runningVersion, $(if ($summary.screenAfterUpdate) { "$($summary.screenAfterUpdate.phase)｜$($summary.screenAfterUpdate.title)" } else { '沒有畫面紀錄' }))
    Stop-App
    $click = Test-ShortcutAfterStuck "$script:Scenario-after"
    $summary.shortcutOpens = $click.opens
    Dump-Registry "$script:Scenario-after"; Dump-Shortcuts "$script:Scenario-after" | Out-Null
    Expect ($r.result -eq 'updated-and-reopened') "按「現在更新」要自己關掉、裝好、再打開（實際：$($r.result)）"
    Expect ($r.installedVersion -eq $newVer) "裝好的版本要是 $newVer（實際：$($r.installedVersion)）"
    Expect ([bool]$click.opens) '更新後點捷徑要打得開'
    Expect ("$($summary.runningVersion)" -eq "$newVer") "重開的程式要是 $newVer（實際：$($summary.runningVersion)）"
    Expect ($summary.screenAfterUpdate -and $summary.screenAfterUpdate.phase -in $okScreens) "更新重開後要停在正常畫面（實際：$($summary.screenAfterUpdate.phase)｜$($summary.screenAfterUpdate.title)）"
    Expect ($click.screen -and $click.screen.phase -in $okScreens) "點捷徑後要停在正常畫面（實際：$($click.screen.phase)｜$($click.screen.title)）"
    $line = "- **$script:Scenario**：$From → $newVer 按「現在更新」＝**$($r.result)**（裝好的版本 $($r.installedVersion)、$($r.secondsToRelaunch) 秒）；之後點捷徑會開：**$($click.opens)**"
  } else {
    $exe = if ($From -eq 'new') { Install-Version $newVer $newExe.FullName } else { Install-Version $From }
    Run-App $exe "$script:Scenario-1-first-launch" @('--timeout', '300')
    Stop-App
    Install-Env
    Run-App $exe "$script:Scenario-2-second-launch" @('--timeout', '400', '--second-click-when', 'early')
    Stop-App
    Run-App $exe "$script:Scenario-3-third-launch" @('--timeout', '400')
    Stop-App
    Copy-Item (Join-Path $script:Kit 'shell.log') (Join-Path $script:Out 'shell.log') -ErrorAction SilentlyContinue
    foreach ($n in 2, 3) {
      $j = Get-Content (Join-Path $script:Out ("$script:Scenario-$n-" + $(if ($n -eq 2) { 'second' } else { 'third' }) + '-launch.json')) -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json
      if ($j) { $summary["launch$n"] = [ordered]@{ result = $j.result; windowVisibleSec = if ($null -ne $j.msToWindowVisible) { [math]::Round($j.msToWindowVisible / 1000, 1) } else { $null }; leaveCheckingSec = if ($null -ne $j.msToLeaveChecking) { [math]::Round($j.msToLeaveChecking / 1000, 1) } else { $null }; finalTitle = $j.finalTitle; secondClick = $j.secondClick } }
    }
    $l2 = $summary.launch2; $l3 = $summary.launch3
    $baseline = $From -ne 'new'     # L-old＝舊版對照組：只記錄、不判通過
    if ($baseline) {
      Say '這格是舊版對照組：只記錄數字，不判通過'
    } else {
      $summary.normalClose = Test-NormalClose $exe "$script:Scenario-4-normal-close"
      foreach ($n in 2, 3) {
        $j = $summary["launch$n"]
        Expect ($null -ne $j) "第 $n 次開要有量測結果"
        if ($j) {
          Expect ($j.result -eq 'left-checking') "第 $n 次開要離開檢查畫面（實際：$($j.result)）"
          Expect ($null -ne $j.windowVisibleSec -and $j.windowVisibleSec -le 10) "第 $n 次開，視窗 10 秒內要出現（實際：$($j.windowVisibleSec)）"
          Expect ($null -ne $j.leaveCheckingSec -and $j.leaveCheckingSec -le 60) "第 $n 次開，60 秒內要離開檢查（實際：$($j.leaveCheckingSec)）"
          Expect ($j.finalTitle -eq '請先登入帳號') "第 $n 次開，沒登入要停在「請先登入帳號」（實際：$($j.finalTitle)）"
        }
      }
      Expect ($null -ne $l2.secondClick -and $null -ne $l2.secondClick.secondProcessExitedAt) '檢查中再點一次程式，第二個要自己結束（把原本的視窗叫到前面）'
      Expect ([bool]$summary.normalClose.closed) '按右上角關閉後，程式要全部結束、沒有殘留（剪片引擎查詢失敗也算沒過）'
    }
    $line = "- **$script:Scenario**：環境裝好後第 2 次開：視窗出現 **$($l2.windowVisibleSec) 秒**、離開檢查 $($l2.leaveCheckingSec) 秒（$($l2.finalTitle)）；第 3 次開：視窗 **$($l3.windowVisibleSec) 秒**、離開檢查 $($l3.leaveCheckingSec) 秒"
  }
  if ($script:Fails.Count) { $line += "　❌ 沒通過：" + ($script:Fails -join '；') } else { $line += '　✅' }
  Say $line
  if ($env:GITHUB_STEP_SUMMARY) { Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value $line -Encoding utf8 }
} catch {
  Say ("實測腳本出錯：{0}" -f $_)
  $summary.error = "$_"
  $script:Failed = $true
} finally {
  Stop-App
  $summary.fails = @($script:Fails)
  $summary.flaky = @($script:Flaky)
  $summary.passed = (-not $script:Failed) -and ($script:Fails.Count -eq 0)
  $summary | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $script:Out 'result.json') -Encoding utf8
  # 公開附件另放一個資料夾，只放允許公開的東西（結果、截圖、遮過的紀錄、程式畫面變化），原始紀錄不上傳
  $pub = Join-Path (Join-Path $env:RUNNER_TEMP 'e2e-public') $script:Scenario
  New-Item -ItemType Directory -Force $pub | Out-Null
  Get-ChildItem $script:Out -File | Where-Object { $_.Extension -in '.png' } | Copy-Item -Destination $pub
  foreach ($f in Get-ChildItem $script:Out -File | Where-Object { $_.Name -eq 'result.json' -or $_.Name -eq 'scenario.log' -or ($_.Extension -eq '.txt' -and (Test-Path ([IO.Path]::ChangeExtension($_.FullName, '.png')))) -or $_.Name -like '*-launch.json' -or $_.Name -like '*-update.json' -or $_.Name -like '*-shortcut.json' }) {
    Mask (Get-Content $f.FullName -Raw -Encoding utf8) | Set-Content (Join-Path $pub $f.Name) -Encoding utf8
  }
  $kitLog = Join-Path $script:Kit 'shell.log'
  if (Test-Path $kitLog) { (Get-Content $kitLog -Encoding utf8 | Where-Object { $_ -match '畫面：|啟動#|按了|視窗|關閉' } | ForEach-Object { Mask $_ }) | Set-Content (Join-Path $pub 'shell-畫面變化.txt') -Encoding utf8 }
}
# 結束碼只看通過條件（不看中間截圖等外部指令的結束碼）
if ($script:Failed -or $script:Fails.Count) { exit 1 }
exit 0
