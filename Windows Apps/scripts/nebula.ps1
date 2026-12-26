# Runs the wallpaper with separate settings and measures it. -Part desktop|cover|game|explorer|settings (each about a minute or less)
param([string]$Part='desktop')
$t="$env:TEMP\claude\s\358408157706\scratchpad"; $x="$t\t\release\nebula.exe"; $f="$t\neb"; [void](New-Item -ItemType Directory -Force $f,"$f\steamapps\common\Pretend")
if(Get-Process FortniteClient-Win64-Shipping -ea 0){ 'Fortnite is open'; return }
Add-Type -ReferencedAssemblies System.Drawing 'using System;using System.Drawing;using System.Runtime.InteropServices;public static class T{[DllImport("user32.dll")]public static extern bool SetProcessDPIAware();[DllImport("user32.dll",CharSet=CharSet.Unicode)]public static extern IntPtr FindWindow(string c,string n);[DllImport("user32.dll")]public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);public static string Shot(string p){try{using(var b=new Bitmap(5120,1440))using(var g=Graphics.FromImage(b)){g.CopyFromScreen(0,0,0,0,b.Size);b.Save(p);int lit=0;for(int i=0;i<4000;i++){var c=b.GetPixel((i*1237)%5120,(i*769)%1390);if(c.R+c.G+c.B>24)lit++;}return (lit/40)+"% lit";}}catch(Exception e){return e.Message;}}}'
[void][T]::SetProcessDPIAware()
if(!(Test-Path "$f\cover.exe")){ 'cover.exe missing'; return }
function Card { (& nvidia-smi --query-gpu=power.draw,clocks.gr,clocks.mem,temperature.gpu,fan.speed,utilization.gpu,pstate --format=csv,noheader) }
function Cost($name,$secs=6){ $p=Get-Process nebula -ea 0; if(!$p){"$name`: not running";return}; $a=$p.CPU; $s=Get-Date; $id="pid_$($p.Id)_"
 $g=(Get-Counter '\GPU Engine(*)\Utilization Percentage' -SampleInterval $secs -ea 0).CounterSamples | ? { $_.InstanceName.StartsWith($id) }; $p.Refresh()
 $v=(Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ea 0).CounterSamples | ? { $_.InstanceName.StartsWith($id) }
 "$name`: $([math]::Round($p.PrivateMemorySize64/1MB)) MB private, $([math]::Round($p.WorkingSet64/1MB)) MB in use, $($p.Threads.Count) threads, CPU $([math]::Round(($p.CPU-$a)/((Get-Date)-$s).TotalSeconds*100,2))% of one core, GPU $([math]::Round(($g | measure CookedValue -Sum).Sum,2))%, video memory $([math]::Round(($v | measure CookedValue -Sum).Sum/1MB)) MB | card $(Card)" }
$shell=New-Object -ComObject Shell.Application; $shell.MinimizeAll(); Start-Sleep 2; try{
Remove-Item "$f\log.txt","$f\scene.bin","$f\settings.txt" -ea 0; "card before: $(Card)"
Start-Process $x "--tray --test `"$f`""; Start-Sleep 6
if($Part -eq 'desktop'){ Cost 'desktop open' 8; "screen: $([T]::Shot("$f\open.png"))"; Start-Sleep 12
 Start-Process "$f\cover.exe" '1280 0 2560 1390 16'; Start-Sleep 4; Cost 'half covered' 6; Start-Sleep 9 }
if($Part -eq 'cover'){ Start-Process "$f\cover.exe" '0 0 5120 1440 44'; Start-Sleep 4; Cost 'covered, first seconds' 4; Start-Sleep 26; Cost 'covered over 30 s' 3; Start-Sleep 11; Cost 'uncovered again' 2 }
if($Part -eq 'game'){ Start-Process "$f\steamapps\common\Pretend\game.exe" '1280 0 2560 1440 14'; Start-Sleep 4; Cost 'pretend game in the middle' 5; Start-Sleep 14; Cost 'after the game' 3 }
if($Part -eq 'settings'){ Start-Process $x "--test `"$f`""; Start-Sleep 3; $h=[T]::FindWindow('NebulaSettings',[NullString]::Value); "settings window open: $($h -ne [IntPtr]::Zero)"; "screen: $([T]::Shot("$f\settings.png"))"
 # clicks on: Twinkle Off, 30 fps, Black holes 5
 foreach($c in @(@(250,346),@(380,478),@(470,258))){ [void][T]::PostMessage($h,0x201,[IntPtr]1,[IntPtr]($c[1]*65536+$c[0])); Start-Sleep -m 900 }; Get-Content "$f\settings.txt" | Out-String; Start-Sleep 3; "after clicks: $([T]::Shot("$f\settings2.png"))"; Start-Process $x "--test `"$f`""; Start-Sleep 1; "processes with a second start: $(@(Get-Process nebula).Count)"; Cost 'settings open, 30 fps' 3; [void][T]::PostMessage($h,0x100,[IntPtr]0x1B,[IntPtr]::Zero); Start-Sleep 1; "closed by Escape: $([T]::FindWindow('NebulaSettings',[NullString]::Value) -eq [IntPtr]::Zero)" }
if($Part -eq 'explorer'){ Stop-Process -Name explorer -Force; Start-Sleep 14; "explorer back: $(@(Get-Process explorer -ea 0).Count)"; $shell.MinimizeAll(); Start-Sleep 2; Cost 'after Explorer restarted' 3; "screen: $([T]::Shot("$f\explorer.png"))" }
[void][T]::PostMessage([T]::FindWindow('NebulaCore',[NullString]::Value),0x10,[IntPtr]::Zero,[IntPtr]::Zero); Start-Sleep 2; "after quitting: $(@(Get-Process nebula -ea 0).Count) processes, scene saved $((Get-Item "$f\scene.bin" -ea 0).Length) bytes, screen $([T]::Shot("$f\after.png")), card $(Card)"
} finally { $shell.UndoMinimizeALL() }
Get-Content "$f\log.txt" -ea 0
