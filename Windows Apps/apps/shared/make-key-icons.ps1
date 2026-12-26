# A keycap with the key that sits beside the space bar: Command (blue) or Windows' four panes (orange).
Add-Type -AssemblyName System.Drawing
foreach($one in @('app',(70,130,255)),@('two',(255,122,72))){
 $pngs=foreach($n in 16,20,24,32,48,64,256){ $b=New-Object Drawing.Bitmap $n,$n; $g=[Drawing.Graphics]::FromImage($b); $g.SmoothingMode='AntiAlias'; $k=$n/64.0
  $c=[Drawing.Color]::FromArgb($one[1][0],$one[1][1],$one[1][2]); $p=New-Object Drawing.Drawing2D.GraphicsPath; $d=24*$k; $m=2*$k; $e=62*$k-$d
  $p.AddArc($m,$m,$d,$d,180,90);$p.AddArc($e,$m,$d,$d,270,90);$p.AddArc($e,$e,$d,$d,0,90);$p.AddArc($m,$e,$d,$d,90,90);$p.CloseFigure(); $g.FillPath((New-Object Drawing.SolidBrush $c),$p)
  $w=[Drawing.Brushes]::White
  if($one[0] -eq 'two'){ foreach($x in 17,34){foreach($y in 17,34){ $g.FillRectangle($w,[single]($x*$k),[single]($y*$k),[single](13*$k),[single](13*$k)) }} }
  else { $q=New-Object Drawing.Pen ([Drawing.Color]::White),([single](4.5*$k)); $g.DrawRectangle($q,[single](25*$k),[single](25*$k),[single](14*$k),[single](14*$k)); $r=[single](11*$k)
   foreach($a in @(14,14,90),@(39,14,180),@(14,39,0),@(39,39,270)){ $g.DrawArc($q,[single]($a[0]*$k),[single]($a[1]*$k),$r,$r,[single]$a[2],270) } }
  $s=New-Object IO.MemoryStream; $b.Save($s,[Drawing.Imaging.ImageFormat]::Png); [pscustomobject]@{N=$n;Data=$s.ToArray()} }
 $w=New-Object IO.BinaryWriter ([IO.File]::Create("$PSScriptRoot\..\keys\$($one[0]).ico")); $w.Write([uint16]0);$w.Write([uint16]1);$w.Write([uint16]$pngs.Count);$at=6+16*$pngs.Count
 foreach($p in $pngs){$d=[byte]($p.N%256);$w.Write($d);$w.Write($d);$w.Write([uint16]0);$w.Write([uint16]1);$w.Write([uint16]32);$w.Write([uint32]$p.Data.Length);$w.Write([uint32]$at);$at+=$p.Data.Length}
 foreach($p in $pngs){$w.Write([byte[]]$p.Data)}; $w.Close()
 [IO.File]::WriteAllBytes("$PSScriptRoot\..\..\test\shots\$($one[0]).png",$pngs[-1].Data) }
