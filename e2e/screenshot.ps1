# 只拍「剪輯程式自己的視窗」（含它跳出的對話框），不拍整個螢幕。存成 PNG。
# 公開倉庫的日誌和附件人人看得到，所以只截程式視窗範圍；程式沒有視窗時不截圖，只在同名 .txt 寫「沒有視窗」。
param([Parameter(Mandatory)][string]$Path)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace E2e -Name Shot -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr h, System.IntPtr l);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, System.IntPtr l);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int n);
[DllImport("user32.dll")] public static extern bool IsHungAppWindow(System.IntPtr h);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
public static System.Collections.Generic.List<System.IntPtr> Wins(uint[] pids) {
  var list = new System.Collections.Generic.List<System.IntPtr>();
  EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid);
    if (System.Array.IndexOf(pids, pid) >= 0 && IsWindowVisible(h)) list.Add(h); return true; }, System.IntPtr.Zero);
  return list;
}
'@ -ErrorAction SilentlyContinue
# 先把其他視窗縮到最小（雲端電腦的黑色主控台會擋住），再把程式視窗叫回來
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Milliseconds 700
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$env:LOCALAPPDATA\Programs\*" })
$pids = [uint32[]]@($procs | ForEach-Object { [uint32]$_.Id })
$info = @()
foreach ($p in $procs | Where-Object { $_.MainWindowHandle -ne 0 }) {
  [E2e.Shot]::ShowWindow($p.MainWindowHandle, 9) | Out-Null
  [E2e.Shot]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
  $info += ('window="{0}" responding={1} hung={2}' -f $p.MainWindowTitle, $p.Responding, [E2e.Shot]::IsHungAppWindow($p.MainWindowHandle))
}
Start-Sleep -Milliseconds 800
# 程式所有看得到的視窗（主視窗＋對話框）合起來的範圍
$l = [int]::MaxValue; $t = [int]::MaxValue; $r = [int]::MinValue; $b = [int]::MinValue
foreach ($h in [E2e.Shot]::Wins($pids)) {
  if ([E2e.Shot]::IsIconic($h)) { continue }
  $rc = New-Object E2e.Shot+RECT
  if (-not [E2e.Shot]::GetWindowRect($h, [ref]$rc)) { continue }
  if ($rc.R - $rc.L -lt 40 -or $rc.B - $rc.T -lt 40) { continue }
  $sb = New-Object System.Text.StringBuilder 256; [E2e.Shot]::GetWindowText($h, $sb, 256) | Out-Null
  $info += ('visible="{0}" {1}x{2}' -f $sb, ($rc.R - $rc.L), ($rc.B - $rc.T))
  $l = [math]::Min($l, $rc.L); $t = [math]::Min($t, $rc.T); $r = [math]::Max($r, $rc.R); $b = [math]::Max($b, $rc.B)
}
$vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
if ($r -gt $l -and $b -gt $t) {
  $l = [math]::Max($l, $vs.Left); $t = [math]::Max($t, $vs.Top); $r = [math]::Min($r, $vs.Right); $b = [math]::Min($b, $vs.Bottom)
  $bmp = New-Object System.Drawing.Bitmap ($r - $l), ($b - $t)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen((New-Object System.Drawing.Point $l, $t), [System.Drawing.Point]::Empty, $bmp.Size)
  $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
} else {
  $info += 'no app window (no visible window) — 沒截圖'
}
$info += ('app processes={0}' -f $procs.Count)
$info | Set-Content -Path ([IO.Path]::ChangeExtension($Path, '.txt')) -Encoding utf8
