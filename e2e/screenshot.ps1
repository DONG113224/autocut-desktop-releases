# 只拍「剪輯程式自己的視窗」（含它跳出的對話框），一個視窗一張 PNG。
# 公開倉庫的日誌和附件人人看得到：用 PrintWindow 直接向那個視窗要畫面，不從螢幕上截（不會截到蓋在上面的別的視窗）；
# 程式沒有視窗時不截圖，只在同名 .txt 寫「沒有視窗」。
param([Parameter(Mandatory)][string]$Path)
Add-Type -AssemblyName System.Drawing
Add-Type -Namespace E2e -Name Shot -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr h, System.IntPtr l);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, System.IntPtr l);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int n);
[DllImport("user32.dll")] public static extern bool IsHungAppWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool PrintWindow(System.IntPtr h, System.IntPtr hdc, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
public static System.Collections.Generic.List<System.IntPtr> Wins(uint[] pids) {
  var list = new System.Collections.Generic.List<System.IntPtr>();
  EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid);
    if (System.Array.IndexOf(pids, pid) >= 0 && IsWindowVisible(h)) list.Add(h); return true; }, System.IntPtr.Zero);
  return list;
}
'@ -ErrorAction SilentlyContinue
$appDir = Join-Path $env:LOCALAPPDATA 'Programs\autocut-desktop'
$procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$appDir\*" })
$pids = [uint32[]]@($procs | ForEach-Object { [uint32]$_.Id })
$info = @()
$n = 0
$base = [IO.Path]::Combine([IO.Path]::GetDirectoryName($Path), [IO.Path]::GetFileNameWithoutExtension($Path))
foreach ($h in [E2e.Shot]::Wins($pids)) {
  if ([E2e.Shot]::IsIconic($h)) { [E2e.Shot]::ShowWindow($h, 9) | Out-Null; Start-Sleep -Milliseconds 400 }
  $rc = New-Object E2e.Shot+RECT
  if (-not [E2e.Shot]::GetWindowRect($h, [ref]$rc)) { continue }
  $w = $rc.R - $rc.L; $hh = $rc.B - $rc.T
  if ($w -lt 40 -or $hh -lt 40) { continue }
  $sb = New-Object System.Text.StringBuilder 256; [E2e.Shot]::GetWindowText($h, $sb, 256) | Out-Null
  $bmp = New-Object System.Drawing.Bitmap $w, $hh
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  $ok = [E2e.Shot]::PrintWindow($h, $hdc, 2)          # 2＝PW_RENDERFULLCONTENT（Chromium 畫面也拍得到）
  $g.ReleaseHdc($hdc)
  $file = if ($n -eq 0) { $Path } else { "{0}_w{1}.png" -f $base, ($n + 1) }
  if ($ok) { $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png); $n++ }
  $g.Dispose(); $bmp.Dispose()
  $info += ('window="{0}" {1}x{2} printed={3} hung={4}' -f $sb, $w, $hh, $ok, [E2e.Shot]::IsHungAppWindow($h))
}
if (-not $n) { $info += 'no app window (no visible window) — 沒截圖' }
$info += ('app processes={0}' -f $procs.Count)
$info | Set-Content -Path ([IO.Path]::ChangeExtension($Path, '.txt')) -Encoding utf8
exit 0
