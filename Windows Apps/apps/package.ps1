# Builds the three apps and puts their installers in ..\out\installers. Low priority, so a game isn't disturbed.
# The compiler normally writes folder paths into programs; these flags swap them for neutral ones.
param([string]$Target="$PSScriptRoot\target",[switch]$Test)
$ErrorActionPreference='Stop'; (Get-Process -Id $PID).PriorityClass='Idle'
$cargo=if($env:CARGO_HOME){$env:CARGO_HOME}else{"$env:USERPROFILE\.cargo"}; $env:PATH="$cargo\bin;$env:PATH"; $env:CARGO_TARGET_DIR=$Target
$rust=if($env:RUSTUP_HOME){$env:RUSTUP_HOME}else{"$env:USERPROFILE\.rustup"}
$env:CARGO_ENCODED_RUSTFLAGS=@("--remap-path-prefix=$env:USERPROFILE=~","--remap-path-prefix=$rust=rust","--remap-path-prefix=$cargo=cargo","--remap-path-prefix=$Target=build","--remap-path-prefix=$PSScriptRoot=apps",'-Clink-arg=/PDBALTPATH:%_PDB%') -join [char]0x1f
Push-Location $PSScriptRoot
try { $ErrorActionPreference='Continue'
 if($Test){ cmd /c "cargo test --release --offline -j 4 2>&1"; if($LASTEXITCODE){ throw 'A test failed.' } }
 cmd /c "cargo build --release --offline -j 4 2>&1"; if($LASTEXITCODE){ throw 'The build failed.' }
} finally { Pop-Location }
$out="$PSScriptRoot\..\out\installers"; [void](New-Item -ItemType Directory -Force $out); $bad=$false
foreach($a in @(@('gamecenter','Game Center'),@('macsides','Mac Side Screens'),@('nebula','Nebula'))){
 $f="$out\$($a[1]) Setup.exe"; Copy-Item "$Target\release\$($a[0]).exe" $f -Force
 $b=[IO.File]::ReadAllBytes($f); $t=[Text.Encoding]::ASCII.GetString($b)+[Text.Encoding]::Unicode.GetString($b)+[Text.Encoding]::Unicode.GetString($b,1,$b.Length-1)
 $found=@($env:USERNAME,$env:COMPUTERNAME,'\Users\' | ? { $t.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count; if($found){ $bad=$true }
 "$($a[1]) Setup.exe  $([math]::Round($b.Length/1KB)) KB  personal details: $found  sha256 $((Get-FileHash $f).Hash)" }
if($bad){ throw 'An installer holds personal details. Do not share it.' }
