# CI only ([taskbar-test] in the commit message): which nudge makes Explorer drop the cached icon of an app pinned to the taskbar?
$win = (Get-Location).Path; $shots = New-Item -ItemType Directory -Force "$win/shots"; $tmp = "$env:RUNNER_TEMP/tb"; New-Item -ItemType Directory -Force $tmp | Out-Null
$app = "$env:LOCALAPPDATA\Programs\Fusebox"; $log = "$shots/taskbar.txt"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class N {
 [DllImport("shell32.dll", CharSet=CharSet.Unicode)] public static extern void SHChangeNotify(int e, uint f, string a, string b);
 [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, string l, uint f, uint t, out IntPtr r);
}
"@
function Say($t) { $t | Out-File -Append -Encoding utf8 $log }
function Shot($n) { Start-Sleep 4; $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $bmp = New-Object System.Drawing.Bitmap $b.Width, 60
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen(0, $b.Height - 60, 0, 0, $bmp.Size); $bmp.Save("$shots/tb-$n.png") }
function Cast($s) { $r = [IntPtr]::Zero; [N]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [IntPtr]::Zero, $s, 2, 3000, [ref]$r) | Out-Null }
try {
  Invoke-WebRequest https://github.com/JoelonHTML/Fusebox/releases/download/win-v0.3.0-beta-202612201152/Fusebox-Windows-x64.zip -OutFile "$tmp/old.zip"
  Expand-Archive "$tmp/old.zip" "$tmp/old" -Force; New-Item -ItemType Directory -Force (Split-Path $app) | Out-Null; Copy-Item "$tmp/old/Fusebox" $app -Recurse
  $new = "$app\Assets\FuseboxBars.ico"; Copy-Item "$win/src/Fusebox.App/Assets/FuseboxBars.ico" $new
  $sh = New-Object -ComObject WScript.Shell; $start = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk"
  $k = $sh.CreateShortcut($start); $k.TargetPath = "$app\Fusebox.exe"; $k.WorkingDirectory = $app; $k.IconLocation = "$app\Fusebox.exe,0"; $k.Save()
  @"
<?xml version="1.0" encoding="utf-8"?>
<LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">
<CustomTaskbarLayoutCollection PinListPlacement="Replace"><defaultlayout:TaskbarLayout><taskbar:TaskbarPinList><taskbar:DesktopApp DesktopApplicationLinkPath="%APPDATA%\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk"/></taskbar:TaskbarPinList></defaultlayout:TaskbarLayout></CustomTaskbarLayoutCollection></LayoutModificationTemplate>
"@ | Set-Content "$tmp/layout.xml"
  $pol = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'; New-Item -Force $pol | Out-Null
  Set-ItemProperty $pol StartLayoutFile "$tmp\layout.xml".Replace('/', '\') -Type ExpandString; Set-ItemProperty $pol LockedStartLayout 1 -Type DWord
  Stop-Process -Name explorer -Force; Start-Sleep 10
  Shot '0-old'
  $lnks = @(Get-ChildItem "$env:APPDATA\Microsoft\Internet Explorer\Quick Launch", "$env:APPDATA\Microsoft\Windows\Start Menu" -Recurse -Force -Filter *.lnk | ? { $sh.CreateShortcut($_.FullName).TargetPath -like '*Fusebox.exe' } | % FullName)
  Say "shortcuts to Fusebox: $($lnks -join ' ; ')"
  foreach ($l in $lnks) { $k = $sh.CreateShortcut($l); $k.IconLocation = "$new,0"; $k.Save(); [N]::SHChangeNotify(0x2000, 0x1005, $l, $null) }
  [N]::SHChangeNotify(0x08000000, 0x1000, $null, $null); ie4uinit.exe -ClearIconCache; ie4uinit.exe -show
  Shot '1-updateitem'
  foreach ($l in $lnks) { Move-Item $l "$l.x"; [N]::SHChangeNotify(4, 0x1005, $l, $null); Start-Sleep 1; Move-Item "$l.x" $l; [N]::SHChangeNotify(2, 0x1005, $l, $null) }
  Shot '2-recreate'
  Cast 'TraySettings'; Shot '3-traysettings'
  Cast 'ImmersiveColorSet'; Cast 'WindowMetrics'; Shot '4-colorset'
  $th = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'; $o = (Get-ItemProperty $th).SystemUsesLightTheme
  Set-ItemProperty $th SystemUsesLightTheme ([int](-not $o)) -Type DWord; Cast 'ImmersiveColorSet'; Shot '5a-theme'; Set-ItemProperty $th SystemUsesLightTheme $o -Type DWord; Cast 'ImmersiveColorSet'; Shot '5b-themeback'
  Stop-Process -Name explorer -Force; Start-Sleep 10; Say "explorer back by itself: $([bool](Get-Process explorer -ErrorAction SilentlyContinue))"
  Shot '6-restart'
} catch { Say "ERROR $_ $($_.ScriptStackTrace)" }
finally {
  Remove-Item $app, "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk" -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item HKCU:\Software\Policies\Microsoft\Windows\Explorer -Recurse -Force -ErrorAction SilentlyContinue
}
