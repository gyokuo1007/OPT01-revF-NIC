# udp_status.ps1 -- read the FPGA NIC's status over plain UDP (s50 and later, read only).
# Sends one datagram to 192.168.2.250:7001 from the card's own address; the card answers with a
# 64-word snapshot of its settings and counters, all taken at the same instant.
#   -Raw   : also print all 64 words in hex
#   -Watch : repeat every N seconds (Ctrl+C to stop)
param([switch]$Raw, [int]$Watch = 0, [string]$Station = "192.168.2.250", [int]$Port = 7001, [string]$Local = "")

if ($Local -eq "") {
    $a = Get-NetAdapter | Where-Object { $_.InterfaceDescription -like "Intel(R) Gigabit CT*" -and $_.Status -eq "Up" } | Select-Object -First 1
    if (-not $a) { Write-Error "the FPGA NIC is not up"; exit 1 }
    $Local = (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 | Select-Object -First 1).IPAddress
}

function Get-Status {
    $u = New-Object System.Net.Sockets.UdpClient(New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Local), 0))
    $u.Client.ReceiveTimeout = 1000
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Station), $Port)
    try {
        [void]$u.Send([byte[]](0x3F), 1, $ep)
        $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $r = $u.Receive([ref]$from)
    } catch { $u.Close(); return $null }
    $u.Close()
    if ($r.Length -lt 258 -or $r[0] -ne 0x53 -or $r[1] -ne 0x54) { return $null }
    $w = New-Object 'UInt32[]' 64
    for ($i = 0; $i -lt 64; $i++) { $o = 2 + 4*$i; $w[$i] = ([UInt32]$r[$o] -shl 24) -bor ([UInt32]$r[$o+1] -shl 16) -bor ([UInt32]$r[$o+2] -shl 8) -bor [UInt32]$r[$o+3] }
    return ,$w
}
function B($v, $hi, $lo) { return [int](($v -shr $lo) -band ((1 -shl ($hi - $lo + 1)) - 1)) }
function OnOff($b) { if ($b) { "on" } else { "off" } }

function Show($w) {
    $mac = $w[2]; $sfp = $w[3]; $st = $w[4]; $cnt = $w[5]; $xip = $w[26]
    "=== FPGA NIC status  $(Get-Date -Format 'HH:mm:ss')   (id {0:x8}) ===" -f $w[0]
    $width = B $xip 21 16; $speed = B $xip 15 12
    "PCIe      : link x{0}, {1} GT/s, LTSSM 0x{2:x2}, user link {3}, PCIe resets by watchdog {4}" -f $width, @{1='2.5';2='5.0'}[$speed], (B $xip 7 2), (OnOff (B $xip 8 8)), (B $xip 31 24)
    $cage = if (B $st 7 7) { "upper (A)" } else { "lower (B)" }
    "SFP       : in use: $cage, PCS link {0}, sync {1} | upper: module {2}, link {3} | lower: module {4}, link {5}" -f (OnOff (B $st 16 16)), (OnOff (B $st 17 17)), (@('present','absent')[(B $st 12 12)]), (OnOff (B $st 5 5)), (@('present','absent')[(B $st 13 13)]), (OnOff (B $st 4 4))
    "            LOS upper/lower {0}/{1}, PCS rx frames {2}, rx_er {3}" -f (B $st 8 8), (B $st 9 9), (B $cnt 15 0), (B $cnt 23 16)
    $sel = @{0='auto';1='lower only';2='upper only';3='?'}[(B $mac 13 12)]
    "MAC ctl   : 0x{0:x8}  bridge {1}, accept-all {2}, multicast {3}, keepalive {4}, cage {5}, service {6}" -f $mac, (OnOff (B $mac 0 0)), (OnOff (B $mac 1 1)), (OnOff (B $mac 4 4)), (OnOff (-not (B $mac 9 9))), $sel, (OnOff (-not (B $mac 14 14)))
    "PCS ctl   : 0x{0:x8}  autoneg {1}, mode {2}, tx_disable {3}" -f $sfp, (OnOff (B $sfp 4 4)), @('1000BASE-X','SGMII')[(B $sfp 5 5)], (B $sfp 9 8)
    "MAC count : tx_wire {0} rx_pub {1} rx_seen {2} delivered {3} | crc_bad {4} code_drop {5} short {6} long {7} | filtered {8} no_slot {9} tx_lost {10}   (8-bit, wrap/saturate)" -f (B $w[6] 31 24), (B $w[6] 23 16), (B $w[6] 15 8), (B $w[6] 7 0), (B $w[7] 31 24), (B $w[7] 23 16), (B $w[7] 15 8), (B $w[7] 7 0), (B $w[8] 31 24), (B $w[8] 23 16), (B $w[8] 15 8)
    "TX ring 0 : state {0}, error {1}, TDH {2}, descriptors {3} | ring 1: state {4}, TDH {5}" -f (B $w[18] 31 28), (B $w[18] 27 27), (B $w[18] 15 0), (B $w[18] 23 16), (B $w[19] 31 28), (B $w[19] 15 0)
    $reasons = @('-','disabled','ring empty','zero length','null buffer','?','?','?')
    "RX ring   : state {0}, error {1}, RDH {2}, drops {3} (last reason: {4})" -f (B $w[20] 31 28), (B $w[20] 27 27), (B $w[20] 15 0), (B $w[20] 23 16), $reasons[(B $w[20] 26 24)]
    "DMA       : reads {0}, completion errors {1}, timeouts {2}   (8-bit)" -f (B $w[21] 7 0), (B $w[21] 15 8), (B $w[21] 23 16)
    "Interrupt : MSI {0}, sent {1}" -f (OnOff (B $w[17] 31 31)), (B $w[17] 15 0)
    "Service   : ARP {0}, echo/status {1}, full drops {2}, bad IP headers seen {3}   (8-bit)" -f (B $w[25] 7 0), (B $w[25] 15 8), (B $w[25] 23 16), (B $w[25] 31 24)
    # the transmit clock is 125 MHz, the recovered receive clock that is counted runs at 62.5 MHz: double it
    if ($w[27] -ne 0) { "Clock     : link partner vs our transmit clock {0:N1} ppm" -f (((2.0 * [double]$w[28] - [double]$w[27]) / [double]$w[27]) * 1e6) }
    if ((B $w[33] 31 24) -eq 0x50) {        # s51: SFP module / PHY (words 33..48)
        $nm = ""; foreach ($i in 41..48) { foreach ($sh in 24, 16, 8, 0) { $c = B $w[$i] ($sh + 7) $sh; $nm += if ($c -ge 32 -and $c -lt 127) { [char]$c } else { " " } } }
        $r17 = B $w[37] 31 16; $f = B $w[33] 7 0
        "Module    : {0} / {1}, PHY {2:x4}:{3:x4}, copper {4} {5}, cable {6}, cable tests run {7}, I2C polls {8}{9}" -f $nm.Substring(0,16).Trim(), $nm.Substring(16).Trim(), (B $w[34] 31 16), (B $w[34] 15 0), @('10M','100M','1000M','?')[(B $r17 15 14)], @('down','up')[(B $r17 10 10)], @('<50 m','50-80 m','80-110 m','110-140 m','>140 m','?','?','?')[(B $r17 9 7)], (B $w[33] 23 16), (B $w[33] 15 8), $(if (B $f 1 1) { ", PHY not answering" } else { "" })
    }
    if ((B $w[52] 31 24) -eq 0x58) {        # s53: XADC (words 49..52), 12-bit codes in [15:4]
        $tC = { param($c) ((($c -shr 4) * 503.975) / 4096.0) - 273.15 }
        $vV = { param($c) (($c -shr 4) * 3.0) / 4096.0 }
        "Chip      : {0:N1} C (since power-on min {1:N1} / max {2:N1}), VCCINT {3:N3} V, VCCAUX {4:N3} V, VCCBRAM {5:N3} V" -f (& $tC (B $w[49] 31 16)), (& $tC (B $w[51] 15 0)), (& $tC (B $w[51] 31 16)), (& $vV (B $w[49] 15 0)), (& $vV (B $w[50] 31 16)), (& $vV (B $w[50] 15 0))
    }
    if ($Raw) { for ($i = 0; $i -lt 53; $i += 4) { "  [{0,2}] {1:x8} {2:x8} {3:x8} {4:x8}" -f $i, $w[$i], $w[$i+1], $w[$i+2], $w[$i+3] } }
}

do {
    $w = Get-Status
    if ($w) { Show $w } else { "no answer from ${Station}:$Port (is the card running s50 or later?)" }
    if ($Watch -gt 0) { Start-Sleep -Seconds $Watch; "" }
} while ($Watch -gt 0)
