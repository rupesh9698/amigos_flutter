# Puts the emulator window in the middle of the main screen at its smallest
# size. The emulator keeps the phone's shape and will not go below its own
# minimum, so asking for a tiny window gives the smallest one it allows.
# Usage: powershell -File tools\place-emulator.ps1 [AVD name]
param([string]$Avd = "Pixel_10_Pro", [int]$WaitSeconds = 90)

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class EmuWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
"@
Add-Type -AssemblyName System.Windows.Forms

$title = "Android Emulator - $Avd"
$handle = [IntPtr]::Zero
$deadline = (Get-Date).AddSeconds($WaitSeconds)
while ((Get-Date) -lt $deadline) {
  $p = Get-Process qemu-system-* -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowTitle -like "$title*" } | Select-Object -First 1
  if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero) { $handle = $p.MainWindowHandle; break }
  Start-Sleep -Milliseconds 500
}
if ($handle -eq [IntPtr]::Zero) { Write-Host "Emulator window not found."; exit 1 }

$NOZORDER = 0x0004; $NOMOVE = 0x0002; $SHOW = 0x0040
[EmuWin]::ShowWindow($handle, 9) | Out-Null   # restore if minimised

# Shrink: the emulator snaps up to its minimum size (it may take a moment).
[EmuWin]::SetWindowPos($handle, [IntPtr]::Zero, 0, 0, 1, 1, $NOMOVE -bor $NOZORDER) | Out-Null
Start-Sleep -Milliseconds 800

# Centre on the main screen's work area (above the taskbar).
$area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$r = New-Object EmuWin+RECT
[EmuWin]::GetWindowRect($handle, [ref]$r) | Out-Null
$w = $r.R - $r.L; $h = $r.B - $r.T
$x = $area.X + [int](($area.Width - $w) / 2)
$y = $area.Y + [int](($area.Height - $h) / 2)
[EmuWin]::SetWindowPos($handle, [IntPtr]::Zero, $x, $y, 0, 0, 0x0001 -bor $NOZORDER -bor $SHOW) | Out-Null
[EmuWin]::SetForegroundWindow($handle) | Out-Null
Write-Host "Emulator window: ${w}x${h} at $x,$y"
