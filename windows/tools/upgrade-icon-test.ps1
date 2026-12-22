# CI only (Fusebox.Probe starts it when the commit message has [upgrade-test]): a real upgrade from 0.3.0 (the old fuse logo) to this
# code, with Explorer running all the time. Shots before and after, plus what the registry and the shortcuts point at.
# The new version is built from a copy of the repository, so nothing of it can end up in the released files.
$ErrorActionPreference = 'Stop'
$win = (Get-Location).Path
$shots = New-Item -ItemType Directory -Force "$win/shots"
$tmp = "$env:RUNNER_TEMP/upgrade"; New-Item -ItemType Directory -Force $tmp | Out-Null
$app = "$env:LOCALAPPDATA\Programs\Fusebox"; $data = "$env:LOCALAPPDATA\Fusebox"
$log = "$shots/upgrade.txt"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
function Say($t) { $t | Out-File -Append -Encoding utf8 $log }
function Shot($n) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$shots/upgrade-$n.png")
}
# Without admin rights, like a normal user: elevated, Windows' notification registration does nothing
function Launch { runas.exe /trustlevel:0x20000 "$app\Fusebox.exe" | Out-Null; Start-Sleep 6
  $q = Get-Process Fusebox -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $q) { Say 'not started as a normal user: started elevated'; $q = Start-Process "$app\Fusebox.exe" -PassThru }
  $q }
function State($n) {
  Say "== $n"
  $sh = New-Object -ComObject WScript.Shell
  foreach ($l in @("$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk", "$([Environment]::GetFolderPath('Desktop'))\Fusebox.lnk") + @(Get-ChildItem "$env:APPDATA\Microsoft\Internet Explorer\Quick Launch\User Pinned" -Recurse -Force -Filter *.lnk -ErrorAction SilentlyContinue | % FullName)) {
    if (Test-Path $l) { $k = $sh.CreateShortcut($l); Say "lnk $l | $($k.TargetPath) | icon $($k.IconLocation)" } }
  Get-ChildItem HKCU:\Software\Classes\AppUserModelId -ErrorAction SilentlyContinue | % {
    $p = Get-ItemProperty $_.PSPath; Say "notify $($_.PSChildName) | $($p.DisplayName) | $($p.IconUri)"
    if ($p.IconUri -and (Test-Path $p.IconUri)) { Copy-Item $p.IconUri "$shots/upgrade-$n-notify-$($_.PSChildName -replace '[^\w]','')$([IO.Path]::GetExtension($p.IconUri))" } }
  (reg query HKCU\Software\Classes\AppUserModelId /s 2>&1 | Select-String -NotMatch ServiceFabric) -join "`n" | % { Say $_ }
  Say "apps list icon: $((Get-ItemProperty HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Fusebox -ErrorAction SilentlyContinue).DisplayIcon)"
  Say "assets: $((Get-ChildItem "$app\Assets" -File -ErrorAction SilentlyContinue | % Name) -join ', ')"
}
try {
  $src = "$tmp/src"
  robocopy (Split-Path $win) $src /E /XD .git bin obj out shots /NFL /NDL /NJH /NJS | Out-Null
  Push-Location "$src/windows"
  dotnet publish src/Fusebox.App -c Release -r win-x64 -p:Platform=x64 -p:FuseboxBuild=209912312359 -o "$tmp/new" 2>&1 | Out-File "$shots/upgrade-publish.txt"
  if ($LASTEXITCODE -ne 0) { throw 'publish failed' }
  Pop-Location
  Invoke-WebRequest https://github.com/JoelonHTML/Fusebox/releases/download/win-v0.3.0-beta-202612201152/Fusebox-Windows-x64.zip -OutFile "$tmp/old.zip"
  Expand-Archive "$tmp/old.zip" "$tmp/old" -Force
  New-Item -ItemType Directory -Force (Split-Path $app), $data | Out-Null
  Copy-Item "$tmp/old/Fusebox" $app -Recurse
  '{"setupDone":true,"autoUpdate":false,"installAsked":true}' | Set-Content "$data/settings.json"
  $sh = New-Object -ComObject WScript.Shell
  $start = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk"
  foreach ($l in $start, "$([Environment]::GetFolderPath('Desktop'))\Fusebox.lnk") {
    $k = $sh.CreateShortcut($l); $k.TargetPath = "$app\Fusebox.exe"; $k.WorkingDirectory = $app; $k.IconLocation = "$app\Fusebox.exe,0"; $k.Save() }
  # Pin it to the taskbar (layout policy; needs one Explorer restart BEFORE the upgrade)
  @"
<?xml version="1.0" encoding="utf-8"?>
<LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">
<CustomTaskbarLayoutCollection PinListPlacement="Replace"><defaultlayout:TaskbarLayout><taskbar:TaskbarPinList><taskbar:DesktopApp DesktopApplicationLinkPath="%APPDATA%\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk"/></taskbar:TaskbarPinList></defaultlayout:TaskbarLayout></CustomTaskbarLayoutCollection></LayoutModificationTemplate>
"@ | Set-Content "$tmp/layout.xml"
  $pol = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'
  New-Item -Force $pol | Out-Null
  Set-ItemProperty $pol StartLayoutFile "$tmp\layout.xml".Replace('/', '\') -Type ExpandString
  Set-ItemProperty $pol LockedStartLayout 1 -Type DWord
  Stop-Process -Name explorer -Force; Start-Sleep 12
  if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer; Start-Sleep 10 }

  $p = Launch; Start-Sleep 20
  State 'old'; Shot 'old-running'
  Stop-Process -Id $p.Id -Force; Start-Sleep 2
  (New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 3; Shot 'old-desktop'
  Start-Process explorer (Split-Path $start); Start-Sleep 5; Shot 'old-folder'
  $ex = (Get-Process explorer | Sort-Object StartTime | Select-Object -First 1).Id

  # A normal PC has the notification entry with a copy of the old icon (this server doesn't support app notifications): make it
  $au = 'HKCU:\Software\Classes\AppUserModelId'
  $id = (Get-ChildItem $au | ? { $_.PSChildName -like '*Fusebox.exe' } | Select-Object -First 1).GetValue('NotificationGUID')
  Copy-Item "$app\Assets\Fusebox-256.png" "$tmp\old-notify.png"
  New-Item "$au\$id" -Force | Out-Null; Set-ItemProperty "$au\$id" DisplayName 'Fusebox'; Set-ItemProperty "$au\$id" IconUri "$tmp\old-notify.png"
  State 'old-notify'

  # The updater's swap: running files become *.old, the new ones move in, other files stay
  Get-ChildItem "$tmp/new" -Recurse -File | % {
    $dest = Join-Path $app ([IO.Path]::GetRelativePath("$tmp/new", $_.FullName)); New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
    if (Test-Path $dest) { Move-Item $dest "$dest.old" -Force }; Copy-Item $_.FullName $dest }
  $p = Launch; Start-Sleep 40
  State 'new'; Shot 'new-running'
  Say "iconMark: $((Get-Content "$data/settings.json" -Raw | ConvertFrom-Json).iconMark); crash.log: $(Test-Path "$data/crash.log"); running: $(-not $p.HasExited)"
  Stop-Process -Id $p.Id -Force; Start-Sleep 2
  Shot 'new-folder'
  (New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 3; Shot 'new-desktop'
  Say "same Explorer process: $((Get-Process explorer | Sort-Object StartTime | Select-Object -First 1).Id -eq $ex)"
} catch { Say "ERROR $_ $($_.ScriptStackTrace)" }
finally {
  Get-Process Fusebox -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep 2
  Remove-Item $app, $data, "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Fusebox.lnk", "$([Environment]::GetFolderPath('Desktop'))\Fusebox.lnk" -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item HKCU:\Software\Policies\Microsoft\Windows\Explorer -Recurse -Force -ErrorAction SilentlyContinue
}
