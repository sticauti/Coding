# The real Mac window over the encrypted link, against the pretend Mac on this PC. Off screen, and only touches the processes it starts.
$t="$env:TEMP\claude\s\358408157706\scratchpad"; $x="$t\t\release"; $f="$t\secure"; [void](New-Item -ItemType Directory -Force $f); Remove-Item "$f\*.txt","$f\*.png" -ea 0
if(Get-Process | ? {$_.ProcessName -match 'Fortnite|EasyAntiCheat'}){ 'A game is running, so nothing was opened.'; return }
Add-Type -ReferencedAssemblies System.Drawing @'
using System;using System.Drawing;using System.Text;using System.Runtime.InteropServices;
public static class V{delegate bool E(IntPtr h,IntPtr l);[DllImport("user32.dll")]static extern bool EnumWindows(E e,IntPtr l);[DllImport("user32.dll")]static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);[DllImport("user32.dll",CharSet=CharSet.Unicode)]static extern int GetClassName(IntPtr h,StringBuilder b,int n);
[DllImport("user32.dll")]public static extern bool SetProcessDPIAware();[DllImport("user32.dll")]static extern bool PrintWindow(IntPtr h,IntPtr d,uint f);[DllImport("user32.dll")]static extern bool GetWindowRect(IntPtr h,int[] r);[DllImport("user32.dll")]public static extern bool PostMessage(IntPtr h,uint m,IntPtr w,IntPtr l);[DllImport("user32.dll")]public static extern IntPtr GetForegroundWindow();
public static IntPtr Of(int pid){IntPtr f=IntPtr.Zero;EnumWindows((h,l)=>{uint p;GetWindowThreadProcessId(h,out p);var b=new StringBuilder(64);GetClassName(h,b,64);if(p==pid&&b.ToString()=="MacSideTrial"){f=h;return false;}return true;},IntPtr.Zero);return f;}
public static string Shot(IntPtr h,string p){var r=new int[4];GetWindowRect(h,r);int w=r[2]-r[0],t=r[3]-r[1];using(var b=new Bitmap(w,t)){using(var g=Graphics.FromImage(b)){var d=g.GetHdc();PrintWindow(h,d,2);g.ReleaseHdc(d);}b.Save(p);Func<int,int,string> c=(x,y)=>{var k=b.GetPixel(x,y);return k.R+","+k.G+","+k.B;};return "TL "+c(w/8,t/3)+" | TR "+c(w*7/8,t/3)+" | BL "+c(w/8,t*3/4)+" | BR "+c(w*7/8,t*3/4);}}
public static void Send(IntPtr h){Action<uint,long,long> p=(m,w,l)=>PostMessage(h,m,(IntPtr)w,(IntPtr)l);long at=100|(50<<16);p(0x200,0,at);p(0x201,1,at);p(0x202,0,at);p(0x100,0x43,0x2E0001);p(0x101,0x43,unchecked((int)0xC02E0001));}}
'@
[void][V]::SetProcessDPIAware(); $front=[V]::GetForegroundWindow()
$m=Start-Process "$x\examples\pretend_mac.exe" "34 secure" -WorkingDirectory $f -WindowStyle Hidden -RedirectStandardOutput "$f\mac.log.txt" -RedirectStandardError "$f\err.txt" -PassThru; Start-Sleep 2
$v=Start-Process "$x\macsides.exe" "--side right --at -9000,100,1016,599 --reverse --trial --folder `"$f`"" -PassThru
Start-Sleep -m 3000; $h=[V]::Of($v.Id); if($h -eq [IntPtr]::Zero){'no window'}else{
"took the keyboard: $([V]::GetForegroundWindow() -eq $h)"; "first picture: $([V]::Shot($h,"$f\1.png"))"; [V]::Send($h)
Start-Sleep 5; "after the break: $([V]::Shot($h,"$f\2.png"))"; $v.Refresh(); $c=$v.TotalProcessorTime.TotalSeconds; Start-Sleep 4; $v.Refresh(); "processor at 60 fps: $([math]::Round(($v.TotalProcessorTime.TotalSeconds-$c)/4*100,1))% of one core"
Start-Sleep -m 4500; "at the wrong Mac: $([V]::Shot($h,"$f\3.png"))"; Start-Sleep 7; "and back: $([V]::Shot($h,"$f\4.png"))"
[void][V]::PostMessage($h,0x10,[IntPtr]::Zero,[IntPtr]::Zero); "closed cleanly: $($v.WaitForExit(3000))" }
if(!$v.HasExited){Stop-Process -Id $v.Id}; if(!$m.WaitForExit(12000)){Stop-Process -Id $m.Id; 'the pretend Mac was stopped, its test key may remain'}
Get-Content "$f\mac.log.txt","$f\err.txt"; '--- log'; Get-Content "$f\log.txt" -ea 0
