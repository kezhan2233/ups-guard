# 生成 UpsGuard.ico（多尺寸 PNG 压缩 ICO），无外部依赖
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-GdiPath {
    param([System.Drawing.RectangleF]$Rect, [single]$Radius)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $Radius * 2
    $p.AddArc($Rect.X, $Rect.Y, $d, $d, 180, 90)
    $p.AddArc($Rect.Right - $d, $Rect.Y, $d, $d, 270, 90)
    $p.AddArc($Rect.Right - $d, $Rect.Bottom - $d, $d, $d, 0, 90)
    $p.AddArc($Rect.X, $Rect.Bottom - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

function New-IconBitmap {
    param([int]$Size)
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $s = $Size / 256.0

    # 背景：深色圆角方块 + 渐变
    $pad = 8 * $s
    $rect = New-Object System.Drawing.RectangleF $pad, $pad, ($Size - 2 * $pad), ($Size - 2 * $pad)
    $bgPath = New-GdiPath -Rect $rect -Radius (44 * $s)
    $brushBg = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.PointF 0, 0),
        (New-Object System.Drawing.PointF $Size, $Size),
        [System.Drawing.Color]::FromArgb(255, 38, 44, 54),
        [System.Drawing.Color]::FromArgb(255, 20, 24, 30))
    $g.FillPath($brushBg, $bgPath)

    # 电池外框
    $bw = 132 * $s; $bh = 78 * $s
    $bx = ($Size - $bw) / 2.0 - (10 * $s); $by = ($Size - $bh) / 2.0
    $bodyRect = New-Object System.Drawing.RectangleF $bx, $by, $bw, $bh
    $bodyPath = New-GdiPath -Rect $bodyRect -Radius (16 * $s)
    $penW = [Math]::Max(2.0, 14 * $s)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 236, 240, 245)), $penW
    $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $g.DrawPath($pen, $bodyPath)

    # 电池正极小凸起
    $capW = 12 * $s; $capH = 30 * $s
    $capRect = New-Object System.Drawing.RectangleF ($bodyRect.Right - 1 * $s), ($by + ($bh - $capH) / 2.0), $capW, $capH
    $capPath = New-GdiPath -Rect $capRect -Radius (5 * $s)
    $brushCap = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 236, 240, 245))
    $g.FillPath($brushCap, $capPath)

    # 电池内部绿色电量填充（约 72%）
    $inset = 14 * $s
    $fillW = ($bw - 2 * $inset) * 0.72
    $fillRect = New-Object System.Drawing.RectangleF ($bx + $inset), ($by + $inset), $fillW, ($bh - 2 * $inset)
    $fillPath = New-GdiPath -Rect $fillRect -Radius (8 * $s)
    $brushFill = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.PointF $fillRect.X, $fillRect.Y),
        (New-Object System.Drawing.PointF $fillRect.Right, $fillRect.Bottom),
        [System.Drawing.Color]::FromArgb(255, 92, 214, 120),
        [System.Drawing.Color]::FromArgb(255, 34, 150, 72))
    $g.FillPath($brushFill, $fillPath)

    # 右侧闪电（市电/断电守护语义）
    if ($Size -ge 32) {
        $bolt = New-Object System.Drawing.Drawing2D.GraphicsPath
        $cx = 196 * $s; $cy = 150 * $s
        $bolt.AddPolygon(@(
            (New-Object System.Drawing.PointF ($cx - 16 * $s), ($cy - 46 * $s)),
            (New-Object System.Drawing.PointF ($cx + 22 * $s), ($cy - 46 * $s)),
            (New-Object System.Drawing.PointF ($cx + 2 * $s),  ($cy - 6 * $s)),
            (New-Object System.Drawing.PointF ($cx + 24 * $s), ($cy - 6 * $s)),
            (New-Object System.Drawing.PointF ($cx - 18 * $s), ($cy + 50 * $s)),
            (New-Object System.Drawing.PointF ($cx - 4 * $s),  ($cy + 6 * $s)),
            (New-Object System.Drawing.PointF ($cx - 24 * $s), ($cy + 6 * $s))
        ))
        $brushBolt = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 255, 206, 84))
        $g.FillPath($brushBolt, $bolt)
        $penBolt = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 12, 14, 18)), ([Math]::Max(1.0, 5 * $s))
        $penBolt.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
        $g.DrawPath($penBolt, $bolt)
        $brushBolt.Dispose(); $penBolt.Dispose(); $bolt.Dispose()
    }

    $g.Dispose()
    foreach ($o in @($pen, $brushBg, $brushCap, $brushFill, $bgPath, $bodyPath, $capPath, $fillPath)) { if ($o) { $o.Dispose() } }
    return $bmp
}

$sizes = @(16, 24, 32, 48, 64, 128, 256)
$pngs = @()
foreach ($sz in $sizes) {
    $bmp = New-IconBitmap -Size $sz
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $pngs += ,@($sz, $ms.ToArray())
    $ms.Dispose(); $bmp.Dispose()
}

$out = Join-Path $PSScriptRoot 'UpsGuard.ico'
$fs = [System.IO.File]::Create($out)
$bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([uint16]0)                  # reserved
$bw.Write([uint16]1)                  # type = icon
$bw.Write([uint16]$pngs.Count)
$offset = 6 + 16 * $pngs.Count
foreach ($entry in $pngs) {
    $sz = $entry[0]; $data = $entry[1]
    $bw.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz })))
    $bw.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz })))
    $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$data.Length)
    $bw.Write([uint32]$offset)
    $offset += $data.Length
}
foreach ($entry in $pngs) { $bw.Write($entry[1]) }
$bw.Flush(); $bw.Close(); $fs.Close()
Write-Host ("icon written: {0} ({1} bytes, {2} sizes)" -f $out, (Get-Item $out).Length, $pngs.Count)