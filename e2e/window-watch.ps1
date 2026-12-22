# 從程式啟動開始盯著：程式的視窗「真的看得到」（可見、有標題）的那一刻印一行 VISIBLE|標題，然後結束。
# 給 e2e.cjs 量「點開到視窗出現」幾秒用（學員看到的是視窗，不是背景程式）。
param([int]$Seconds = 900, [string]$Exe = '')
Add-Type -TypeDefinition @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
namespace E2e { public static class Vis {
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  public static string Find(int[] pids) {
    var set = new HashSet<uint>(); foreach (var p in pids) set.Add((uint)p);
    string found = null;
    EnumWindows((h, l) => { uint pid; GetWindowThreadProcessId(h, out pid);
      if (set.Contains(pid) && IsWindowVisible(h)) { var sb = new StringBuilder(256); GetWindowText(h, sb, 256); if (sb.Length > 0) { found = sb.ToString(); return false; } }
      return true; }, IntPtr.Zero);
    return found;
  } } }
'@
$prog = Join-Path $env:LOCALAPPDATA 'Programs'
$end = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $end) {
  # 只認這次啟動的那支程式（完整路徑一樣），不把同資料夾的別的程式算進來
  $pids = @(Get-CimInstance Win32_Process -Filter "Name like '%.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and $(if ($Exe) { $_.ExecutablePath -ieq $Exe } else { $_.ExecutablePath.StartsWith($prog) }) } | ForEach-Object { [int]$_.ProcessId })
  if ($pids.Count) { $t = [E2e.Vis]::Find($pids); if ($t) { Write-Output "VISIBLE|$t"; exit 0 } }
  Start-Sleep -Milliseconds 200
}
Write-Output 'NEVER'
