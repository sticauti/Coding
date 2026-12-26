# Draws the icon: the wide, curved screen at dusk.
Add-Type -AssemblyName System.Drawing
$pngs = foreach ($n in 16,20,24,32,48,64,256) {
  $b = New-Object Drawing.Bitmap $n,$n; $g = [Drawing.Graphics]::FromImage($b); $g.SmoothingMode='AntiAlias'
  $k=$n/64.0; $p=New-Object Drawing.Drawing2D.GraphicsPath
  $p.AddBezier(2*$k,12*$k,20*$k,18*$k,44*$k,18*$k,62*$k,12*$k); $p.AddLine(62*$k,12*$k,62*$k,50*$k); $p.AddBezier(62*$k,50*$k,44*$k,44*$k,20*$k,44*$k,2*$k,50*$k); $p.CloseFigure()
  $r=New-Object Drawing.RectangleF 0,(10*$k),$n,(42*$k)
  $sky=New-Object Drawing.Drawing2D.LinearGradientBrush $r,([Drawing.Color]::Black),([Drawing.Color]::White),90
  $c=New-Object Drawing.Drawing2D.ColorBlend 4; $c.Colors=[Drawing.Color]::FromArgb(16,20,44),[Drawing.Color]::FromArgb(22,26,56),[Drawing.Color]::FromArgb(30,34,70),[Drawing.Color]::FromArgb(38,42,84); $c.Positions=0,0.4,0.72,1; $sky.InterpolationColors=$c
  $g.FillPath($sky,$p); $g.SetClip($p)
  $blue=New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255,70,130,255)); $g.FillRectangle($blue,[single]0,[single]0,[single](16*$k),[single]$n); $g.FillRectangle($blue,[single](48*$k),[single]0,[single](16*$k),[single]$n)
  $m=New-Object IO.MemoryStream; $b.Save($m,[Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $b.Dispose(); [pscustomobject]@{N=$n;Data=$m.ToArray()}
}
$w=New-Object IO.BinaryWriter ([IO.File]::Create((Join-Path $PSScriptRoot '../mac/app.ico'))); $w.Write([uint16]0);$w.Write([uint16]1);$w.Write([uint16]$pngs.Count);$at=6+16*$pngs.Count
foreach($p in $pngs){$d=[byte]($p.N%256);$w.Write($d);$w.Write($d);$w.Write([uint16]0);$w.Write([uint16]1);$w.Write([uint16]32);$w.Write([uint32]$p.Data.Length);$w.Write([uint32]$at);$at+=$p.Data.Length}
foreach($p in $pngs){$w.Write([byte[]]$p.Data)}; $w.Close()
