<#
.SYNOPSIS
    Records the FPGA NIC's live values to a CSV file, one line per interval (default 1 s).
.DESCRIPTION
    Reads the card's own web page (http://192.168.2.250/), which carries the status words as hex.  The list of
    word numbers is taken from the page itself, so the script follows later page versions (s70 .. s73).
    Rates are computed from the card's own 200 MHz clock, not the PC's.  A sample in which the counters run
    backwards (RESET STATS on the page, or the card restarted) is skipped.
.PARAMETER Interval
    Seconds between samples (default 1).
.PARAMETER Duration
    Stop after this many seconds (default 0 = until Ctrl+C).
.PARAMETER Out
    CSV file (default: FPGA\oss\logs\nic_log_YYYYMMDD_HHMMSS.csv).
.PARAMETER Mix
    Also record the packet size / protocol counters (26 more columns).
.PARAMETER Station
    Address of the card's service station (default 192.168.2.250).
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File FPGA\oss\nic_log.ps1 -Duration 600 -Mix
#>
param([double]$Interval = 1, [int]$Duration = 0, [string]$Out = "", [switch]$Mix, [string]$Station = "192.168.2.250")

if ($Out -eq "") {
    $dir = Join-Path $PSScriptRoot "logs"
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $Out = Join-Path $dir ("nic_log_{0}.csv" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
}
$wc = New-Object System.Net.WebClient
$url = "http://$Station/"
$M32 = [uint64]4294967296

function Read-Words {
    $s = $wc.DownloadString($url)
    $mm = [regex]::Match($s, 'var m=\[([0-9,]+)\]')
    $hm = [regex]::Match($s, 'h="([0-9a-f]+)"')
    if (-not $mm.Success -or -not $hm.Success) { throw "unexpected page" }
    $map = $mm.Groups[1].Value.Split(',') | ForEach-Object { [int]$_ }
    $hex = $hm.Groups[1].Value
    $w = @{}
    for ($i = 0; $i -lt $map.Count; $i++) { $w[$map[$i]] = [uint64][Convert]::ToUInt32($hex.Substring($i * 8, 8), 16) }
    return $w
}
function Gray([uint64]$v) { $v = $v % $M32; foreach ($sh in 1, 2, 4, 8, 16) { $v = $v -bxor ($v -shr $sh) }; return $v }
function Bits([uint64]$v, [int]$hi, [int]$lo) { return [int](($v -shr $lo) -band ((1 -shl ($hi - $lo + 1)) - 1)) }
function D32([uint64]$a, [uint64]$b) { return ($a + $M32 - $b) % $M32 }      # a - b with 32-bit wrap

$sizes = @("le64", "65_127", "128_255", "256_511", "512_1023", "ge1024")
$protos = @("tcp", "udp", "icmp", "ipv4_other", "ipv6", "arp", "other")
$cols = @("time", "uptime_s", "temp_c", "temp_max_c", "temp_min_c", "vccint_v", "vccaux_v", "vccbram_v", "rx_bps", "tx_bps", "rx_pps", "tx_pps",
          "rx_avg_bytes", "tx_avg_bytes", "rx_total_bytes", "tx_total_bytes", "crc_errors", "dropped", "phy_errors",
          "clock_ppm", "link_mbps", "emu_on", "emu_rx_delay_ms", "emu_rx_jitter_ms", "emu_rx_loss_pct", "emu_rx_limit_kbps", "emu_rx_queue_ms",
          "emu_tx_delay_ms", "emu_tx_jitter_ms", "emu_tx_loss_pct", "emu_tx_limit_kbps", "emu_tx_queue_ms",
          "emu_rx_buffer_bytes", "emu_tx_buffer_bytes", "emu_rx_lost", "emu_rx_overflow", "emu_tx_lost", "emu_tx_overflow")
if ($Mix) { foreach ($d in "rx", "tx") { foreach ($n in $sizes + $protos) { $cols += "${d}_$n" } } }
$od = Split-Path -Parent $Out; if ($od -and -not (Test-Path $od)) { New-Item -ItemType Directory -Path $od | Out-Null }
Set-Content -Path $Out -Value ($cols -join ",") -Encoding ASCII
Write-Host "recording to $Out  (Ctrl+C to stop)"

$prev = $null
$nrec = 0
$sw = [Diagnostics.Stopwatch]::StartNew()
$next = 0.0
$inv = [Globalization.CultureInfo]::InvariantCulture
try {
while ($Duration -eq 0 -or $sw.Elapsed.TotalSeconds -lt $Duration) {
    try { $w = Read-Words } catch { Write-Host ("{0}  no answer from the card" -f (Get-Date -Format "HH:mm:ss")); $prev = $null; Start-Sleep -Seconds $Interval; continue }
    $now = Get-Date
    $cur = @{ c = $w[1]; tx = Gray $w[53]; rx = Gray $w[54]; pt = Gray $w[56]; pr = Gray $w[57] }
    if ($prev) {
        [double]$dt = [double](D32 $cur.c $prev.c) / 2e8                       # 200 MHz counter in the card
        # s70: counters cleared from the web page (GET /r) run backwards: skip that one sample
        $reset = ((D32 $cur.rx $prev.rx) -ge 2147483648) -or ((D32 $cur.tx $prev.tx) -ge 2147483648) -or ((D32 $cur.pr $prev.pr) -ge 2147483648) -or ((D32 $cur.pt $prev.pt) -ge 2147483648)
        if ($dt -gt 0.05 -and -not $reset) {
            [double]$drx = D32 $cur.rx $prev.rx; [double]$dtx = D32 $cur.tx $prev.tx
            [double]$dpr = D32 $cur.pr $prev.pr; [double]$dpt = D32 $cur.pt $prev.pt
            $r17 = [uint64]($w[37] -shr 16)
            $hiRx = (Gray (($w[55] -band 0xFFFF) -shl 16)) -shr 16
            $hiTx = (Gray ($w[55] -band 0xFFFF0000)) -shr 16
            $v = @(
                $now.ToString("yyyy-MM-dd HH:mm:ss.fff"),
                ((Gray $w[61]) * 2),
                [math]::Round((Bits $w[49] 31 20) * 503.975 / 4096 - 273.15, 2),
                [math]::Round((Bits $w[51] 31 20) * 503.975 / 4096 - 273.15, 2),
                [math]::Round((Bits $w[51] 15 4) * 503.975 / 4096 - 273.15, 2),
                [math]::Round((Bits $w[49] 15 4) * 3 / 4096, 4),
                [math]::Round((Bits $w[50] 31 20) * 3 / 4096, 4),
                [math]::Round((Bits $w[50] 15 4) * 3 / 4096, 4),
                [math]::Round($drx * 8 / $dt), [math]::Round($dtx * 8 / $dt),
                [math]::Round($dpr / $dt, 1), [math]::Round($dpt / $dt, 1),
                $(if ($dpr) { [math]::Round($drx / $dpr - 8, 1) } else { "" }),
                $(if ($dpt) { [math]::Round($dtx / $dpt - 8, 1) } else { "" }),
                ($hiRx * $M32 + $cur.rx), ($hiTx * $M32 + $cur.tx),
                (Gray $w[58]), (Gray $w[59]), $w[60],
                $(if ($w[27]) { [math]::Round((2.0 * $w[28] - $w[27]) / $w[27] * 1e6, 2) } else { "" }),
                $(if (Bits $r17 10 10) { @(10, 100, 1000, 0)[(Bits $r17 15 14)] } else { 0 }),
                $(if ((Bits $w[90] 29 28) -and ($w[91] -or $w[92] -or $w[97] -or $w[98] -or $w[99] -or $w[100])) { 1 } else { 0 }),
                ($w[91] -shr 16), ($w[91] -band 0xFFFF), (($w[92] -shr 16) / 10.0), $w[97], ($w[92] -band 0xFFFF),
                ($w[98] -shr 16), ($w[98] -band 0xFFFF), (($w[99] -shr 16) / 10.0), $w[100], ($w[99] -band 0xFFFF),
                $(if ($w.ContainsKey(102)) { $w[102] } else { (Bits $w[90] 17 9) * 512 }),     # s74: exact bytes (DDR2 buffer)
                $(if ($w.ContainsKey(103)) { $w[103] } else { (Bits $w[90] 8 0) * 512 }),
                (Gray $w[93]), (Gray $w[94]), (Gray $w[95]), (Gray $w[96]))
            if ($Mix) { foreach ($base in 64, 77) { for ($k = 0; $k -lt 13; $k++) { $v += (Gray $w[$base + $k]) } } }
            Add-Content -Path $Out -Value (($v | ForEach-Object { [string]::Format($inv, "{0}", $_) }) -join ",") -Encoding ASCII
            Write-Host ("{0}  {1,6:N1} C  rx {2,9:N1} kbit/s  tx {3,9:N1} kbit/s  {4,7:N0}/{5,7:N0} pps" -f $now.ToString("HH:mm:ss"), $v[2], ($v[8] / 1e3), ($v[9] / 1e3), $v[10], $v[11])
            $nrec++
        }
    }
    $prev = $cur
    $next += $Interval
    $wait = $next - $sw.Elapsed.TotalSeconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) } else { $next = $sw.Elapsed.TotalSeconds }
}
} finally {
    Write-Host ("saved {0} samples to {1}" -f $nrec, $Out)
}
