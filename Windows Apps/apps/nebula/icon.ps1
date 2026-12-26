# Draws app.ico: a small glowing core on a dark rounded tile.
Add-Type -AssemblyName System.Drawing
$pngs = @(); $sizes = 16,20,24,32,48,64,256
foreach ($n in $sizes) {
  $bmp = New-Object Drawing.Bitmap $n,$n; $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'
  $dia = $n * 0.44; $end = $n - $dia - 0.5; $tile = New-Object Drawing.Drawing2D.GraphicsPath
  $tile.AddArc(0,0,$dia,$dia,180,90); $tile.AddArc($end,0,$dia,$dia,270,90); $tile.AddArc($end,$end,$dia,$dia,0,90); $tile.AddArc(0,$end,$dia,$dia,90,90); $tile.CloseFigure()
  $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255,13,11,26))), $tile); $g.SetClip($tile)
  foreach ($glow in '0.50 0.52 0.52 170 120 80 255','0.62 0.40 0.34 200 230 110 200','0.40 0.60 0.30 180 80 150 255') {
    $v = $glow.Split(' ') | % { [double]$_ }; $wide = $v[2] * 2 * $n
    $round = New-Object Drawing.Drawing2D.GraphicsPath; $round.AddEllipse([single]($v[0]*$n-$wide/2),[single]($v[1]*$n-$wide/2),[single]$wide,[single]$wide)
    $brush = New-Object Drawing.Drawing2D.PathGradientBrush $round; $brush.CenterColor = [Drawing.Color]::FromArgb($v[3],$v[4],$v[5],$v[6]); $brush.SurroundColors = [Drawing.Color[]]@([Drawing.Color]::FromArgb(0,$v[4],$v[5],$v[6])); $g.FillPath($brush,$round)
  }
  $core = [math]::Max(1.6,$n*0.13); $g.FillEllipse([Drawing.Brushes]::White,[single](($n-$core)/2),[single](($n-$core)/2),[single]$core,[single]$core)
  if ($n -ge 24) { foreach ($star in '0.24 0.28','0.76 0.70','0.72 0.22','0.26 0.76') { $c = $star.Split(' ') | % { [double]$_ }; $k = [math]::Max(1,$n*0.045); $g.FillEllipse([Drawing.Brushes]::White,[single]($n*$c[0]),[single]($n*$c[1]),[single]$k,[single]$k) } }
  $mem = New-Object IO.MemoryStream; $bmp.Save($mem,[Drawing.Imaging.ImageFormat]::Png); $pngs += ,$mem.ToArray()
}
$out = New-Object IO.MemoryStream; $wr = New-Object IO.BinaryWriter $out; $wr.Write([uint16]0); $wr.Write([uint16]1); $wr.Write([uint16]$sizes.Count); $at = 6 + 16*$sizes.Count
for ($i=0; $i -lt $sizes.Count; $i++) { $q = [byte]($sizes[$i] % 256); $wr.Write($q); $wr.Write($q); $wr.Write([uint16]0); $wr.Write([uint16]1); $wr.Write([uint16]32); $wr.Write([uint32]$pngs[$i].Length); $wr.Write([uint32]$at); $at += $pngs[$i].Length }
foreach ($one in $pngs) { $wr.Write([byte[]]$one) }
[IO.File]::WriteAllBytes("$PSScriptRoot\app.ico", $out.ToArray()); "icon $($out.Length) bytes"
