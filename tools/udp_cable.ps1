# udp_cable.ps1 -- LAN ケーブル診断 (s51 以降)
#   SFP モジュール (88E1111) のケーブルテスター (VCT) を FPGA に実行させ、4 対の線の状態と故障点までの距離を表示する。
#   テスト中はカードの LAN が数秒切れる (Wi-Fi は影響なし)。
#   -Info : テストはせず、モジュールとリンクの情報だけ表示する (LAN は切れない)
param([switch]$Info, [string]$Station = "192.168.2.250", [string]$Local = "")

if ($Local -eq "") {
    $a = Get-NetAdapter | Where-Object { $_.InterfaceDescription -like "Intel(R) Gigabit CT*" } | Select-Object -First 1
    if (-not $a) { Write-Error "FPGA の LAN カードが見つからない"; exit 1 }
    $Local = (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 | Select-Object -First 1).IPAddress
}

function Get-Words([int]$Port) {
    try {
        $u = New-Object System.Net.Sockets.UdpClient(New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Local), 0))
        $u.Client.ReceiveTimeout = 700
        $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Station), $Port)
        [void]$u.Send([byte[]](0x3F), 1, $ep)
        $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $r = $u.Receive([ref]$from)
        $u.Close()
    } catch { if ($u) { $u.Close() }; return $null }
    if ($r.Length -lt 258 -or $r[0] -ne 0x53 -or $r[1] -ne 0x54) { return $null }
    $w = New-Object 'UInt32[]' 64
    for ($i = 0; $i -lt 64; $i++) { $o = 2 + 4*$i; $w[$i] = ([UInt32]$r[$o] -shl 24) -bor ([UInt32]$r[$o+1] -shl 16) -bor ([UInt32]$r[$o+2] -shl 8) -bor [UInt32]$r[$o+3] }
    return ,$w
}
function B($v, $hi, $lo) { return [int](($v -shr $lo) -band ((1 -shl ($hi - $lo + 1)) - 1)) }
function Hi($v) { return B $v 31 16 }
function Lo($v) { return B $v 15 0 }
function Text($w, $from) {
    $s = ""
    for ($i = $from; $i -lt $from + 4; $i++) { foreach ($sh in 24, 16, 8, 0) { $c = B $w[$i] ($sh + 7) $sh; if ($c -ge 32 -and $c -lt 127) { $s += [char]$c } } }
    return $s.Trim()
}

function Show-Info($w) {
    $f = B $w[33] 7 0
    "モジュール : {0} {1}  (挿さっているケージ: {2})" -f (Text $w 41), (Text $w 45), @('上段 (A)', '下段 (B)')[(B $f 3 3)]
    if (B $f 1 1) { "PHY        : 応答なし (銅線 SFP ではない可能性)"; $script:okphy = $false; return }
    $r1 = Lo $w[35]; $r10 = Lo $w[36]; $r5 = Hi $w[36]; $r17 = Hi $w[37]; $r21 = Lo $w[37]
    "PHY        : ID {0:X4}:{1:X4}" -f (Hi $w[34]), (Lo $w[34])
    if (B $r17 10 10) {
        $spd = @('10 Mbit/s', '100 Mbit/s', '1000 Mbit/s', '?')[(B $r17 15 14)]
        $dup = @('半二重', '全二重')[(B $r17 13 13)]
        $len = @('50 m 未満', '50〜80 m', '80〜110 m', '110〜140 m', '140 m 以上', '?', '?', '?')[(B $r17 9 7)]
        "リンク     : {0} {1}、配線 {2}、ケーブル長の目安 {3}" -f $spd, $dup, @('ストレート (MDI)', 'クロス (MDI-X)')[(B $r17 6 6)], $len
        $p = @(); if (B $r10 11 11) { $p += '1000 全二重' }; if (B $r5 8 8) { $p += '100 全二重' }; if (B $r5 6 6) { $p += '10 全二重' }
        "相手機器   : 対応速度 {0}、こちらは {1}、受信エラー {2}" -f ($p -join ' / '), @('スレーブ', 'マスター')[(B $r10 14 14)], $r21
    } else { "リンク     : なし" }
    $script:okphy = $true
}

$w = Get-Words 7001
if (-not $w) { "応答なし: カードが s51 以降で動いていて、LAN がつながっている必要があります"; exit 1 }
if ((B $w[33] 31 24) -ne 0x50) { "このカードの回路 (s50 以前) はケーブル診断に対応していません"; exit 1 }
Show-Info $w
if ($Info -or -not $okphy) { exit 0 }

$n0 = B $w[33] 23 16
""
"ケーブル診断を開始します (LAN が数秒切れます)..."
$w2 = Get-Words 7002
if (-not $w2) { "開始要求に応答がありません"; exit 1 }
$t0 = Get-Date
$res = $null
while (((Get-Date) - $t0).TotalSeconds -lt 40) {
    Start-Sleep -Milliseconds 500
    $w = Get-Words 7001
    if ($w -and (B $w[33] 23 16) -ne $n0 -and -not (B $w[33] 0 0)) { $res = $w; break }
}
if (-not $res) { "40 秒待っても結果が読めませんでした (LAN が戻っていない可能性)"; exit 1 }
$f = B $res[33] 7 0
"完了 ({0:N1} 秒、テスト本体 約 {1:N1} 秒)" -f ((Get-Date) - $t0).TotalSeconds, ((B $res[38] 15 0) * 0.01)
if (B $f 5 5) { "注意: テスト中に PHY が応答しなかった箇所があります" }
if (B $f 4 4) { "注意: テストが時間内に終わりませんでした" }
""
$pairs = @(
    @{ n = 'A'; pins = '1-2'; v = Hi $res[39] }, @{ n = 'B'; pins = '3-6'; v = Lo $res[39] },
    @{ n = 'C'; pins = '4-5'; v = Hi $res[40] }, @{ n = 'D'; pins = '7-8'; v = Lo $res[40] })
$allok = $true
foreach ($p in $pairs) {
    $st = B $p.v 14 13; $x = B $p.v 7 0
    $m = if ($x -lt 36) { 0 } else { 0.8018 * $x - 28.751 }
    $where = if ($m -lt 1) { "すぐ近く (1 m 以内)" } else { "約 {0:N0} m 先" -f $m }
    switch ($st) {
        0 { if ($x -eq 0xFF) { $msg = "正常" } else { $msg = "インピーダンス不整合 ($where)"; $allok = $false } }
        1 { $msg = "ショート ($where)"; $allok = $false }
        2 { $msg = "断線または未接続 ($where)"; $allok = $false }
        default { $msg = "測定失敗"; $allok = $false }
    }
    "ペア {0} (ピン {1}) : {2}   [生値 {3:X4}]" -f $p.n, $p.pins, $msg, $p.v
}
""
if ($allok) { "結果: 4 対とも正常です。" } else { "結果: 異常のあるペアがあります。" }
Start-Sleep -Seconds 3
$w = Get-Words 7001
if ($w) { ""; Show-Info $w }
