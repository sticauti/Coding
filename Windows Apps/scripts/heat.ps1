# Heat and fans: 4 minutes with the nebula off, then 10 with it on, desktop open. Puts the windows back afterwards.
$t="$env:TEMP\claude\s\358408157706\scratchpad"; $f="$t\neb"
if(Get-Process FortniteClient-Win64-Shipping -ea 0){ 'Fortnite is open'; return }
Add-Type 'using System;using System.Runtime.InteropServices;public static class T{[DllImport("user32.dll",CharSet=CharSet.Unicode)]public static extern IntPtr FindWindow(string c,string n);[DllImport("user32.dll")]public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);}'
function Watch($name,$secs){ $r=@(); $end=(Get-Date).AddSeconds($secs); while((Get-Date) -lt $end){ $r+=,((& nvidia-smi --query-gpu=power.draw,clocks.gr,temperature.gpu,fan.speed,utilization.gpu --format=csv,noheader,nounits) -split ', ' | % {[double]$_}); Start-Sleep 5; if(Get-Process FortniteClient-Win64-Shipping -ea 0){ 'Fortnite opened, stopping'; break } }
 $k=0; $o=foreach($n in 'watts','MHz','degrees','fan %','busy %'){ $m=$r | % { $_[$k] } | measure -Average -Minimum -Maximum; "$n $([math]::Round($m.Average,1)) ($($m.Minimum) to $($m.Maximum))"; $k++ }; "$name, $($r.Count) samples: $($o -join ', ')" }
$s=New-Object -ComObject Shell.Application; $s.MinimizeAll(); Start-Sleep 3; Remove-Item "$f\log.txt","$f\settings.txt" -ea 0
try { Watch 'off' 240; Start-Process "$t\t\release\nebula.exe" "--tray --test `"$f`""; Start-Sleep 5; $p=Get-Process nebula; $a=$p.CPU; $b=Get-Date; Watch 'on, first half' 300; Watch 'on, second half' 300; $p.Refresh(); "processor $([math]::Round(($p.CPU-$a)/((Get-Date)-$b).TotalSeconds*100,2))% of one core over 10 minutes, $([math]::Round($p.PrivateMemorySize64/1MB)) MB"
 [void][T]::PostMessage([T]::FindWindow('NebulaCore',[NullString]::Value),0x10,[IntPtr]::Zero,[IntPtr]::Zero); Start-Sleep 2 } finally { $s.UndoMinimizeALL() }
Get-Content "$f\log.txt"
