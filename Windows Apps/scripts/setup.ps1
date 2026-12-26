# Installs and removes each app inside a scratch folder. Nothing installed or running is touched.
$t="$env:TEMP\claude\s\358408157706\scratchpad\setup test"; [void](New-Item -ItemType Directory -Force $t); $u='HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
$before=(Get-Process 'Game Center','Mac Side Screens','Nebula' -ea 0 | Sort Id).Id -join ','
$sh=New-Object -ComObject WScript.Shell
foreach($n in 'Game Center','Mac Side Screens','Nebula'){
 $s="$PSScriptRoot\..\out\installers\$n Setup.exe"; $d="$t\$n"; $x="$d\$n.exe"; $k="$u\$n (test)"
 $w=[Diagnostics.Stopwatch]::StartNew(); $p=Start-Process $s "--quiet --test `"$t`"" -PassThru -Wait; $ms=$w.ElapsedMilliseconds
 $same=(Test-Path $x) -and (Get-FileHash $x).Hash -eq (Get-FileHash $s).Hash; $r=Get-ItemProperty $k -ea 0
 "$n`: exit $($p.ExitCode), $ms ms, copied $same, shortcut ok $($sh.CreateShortcut("$t\$n.lnk").TargetPath -eq $x), listed as $($r.DisplayName) $($r.DisplayVersion)"
 Set-Content "$d\settings.txt" 'x'; Set-Content "$d\my own file.txt" 'keep'
 $p=Start-Process $s "--quiet --test `"$t`"" -PassThru -Wait; $kept=(Get-Content "$d\settings.txt") -eq 'x'
 $q=$r.QuietUninstallString; $p2=Start-Process $x "--uninstall --quiet --test `"$t`"" -PassThru -Wait
 "   update exit $($p.ExitCode), settings kept $kept | remove exit $($p2.ExitCode), app gone $(!(Test-Path $x)), shortcut gone $(!(Test-Path "$t\$n.lnk")), entry gone $(!(Test-Path $k)), settings gone $(!(Test-Path "$d\settings.txt")), your own file kept $(Test-Path "$d\my own file.txt")"
 "   uninstall command: $($q.Replace($t,'<folder>'))" }
Start-Sleep 5; "left in temp: $(@(Get-ChildItem $env:TEMP -Filter 'removed-*.tmp').Count)"
"running apps untouched: $($before -eq ((Get-Process 'Game Center','Mac Side Screens','Nebula' -ea 0 | Sort Id).Id -join ','))"
