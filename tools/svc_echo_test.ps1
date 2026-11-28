# svc_echo_test.ps1 -- talk to the in-card service station (s40) with plain UDP: send datagrams to
# 192.168.2.250:7 from the card's own address and check that the same bytes come back.
#   -Local  : the card's IPv4 address (default: whatever "Intel(R) Gigabit CT" adapter has)
#   -Count  : number of datagrams per size
#   -Sizes  : payload sizes to try (bytes); sizes above 1472 are sent as IP fragments
param(
    [string]$Local = "",
    [string]$Station = "192.168.2.250",
    [int]$Port = 7,
    [int]$Count = 20,
    [int[]]$Sizes = @(16, 512, 1472, 4000, 16000)
)
if ($Local -eq "") {
    $a = Get-NetAdapter | Where-Object { $_.InterfaceDescription -like "Intel(R) Gigabit CT*" -and $_.Status -eq "Up" } | Select-Object -First 1
    $Local = (Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 | Select-Object -First 1).IPAddress
}
"local $Local -> station ${Station}:$Port"
$u = New-Object System.Net.Sockets.UdpClient(New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Local), 0))
$u.Client.ReceiveTimeout = 1000
$u.Client.ReceiveBufferSize = 4MB
$ep  = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Station), $Port)
$rnd = New-Object Random
foreach ($sz in $Sizes) {
    $ok = 0; $bad = 0; $lost = 0; $t = New-Object System.Collections.ArrayList
    foreach ($i in 1..$Count) {
        $buf = New-Object byte[] $sz; $rnd.NextBytes($buf)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void]$u.Send($buf, $buf.Length, $ep)
        try {
            $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $r = $u.Receive([ref]$from)
            $us = $sw.Elapsed.TotalMilliseconds * 1000
            if ([System.Linq.Enumerable]::SequenceEqual([byte[]]$r, $buf)) { $ok++; [void]$t.Add($us) } else { $bad++ }
        } catch { $lost++ }
    }
    $s = $t | Sort-Object
    $med = if ($s.Count) { "{0:N0}" -f $s[[int]($s.Count/2)] } else { "-" }
    "size {0,6}: ok {1}/{2}  corrupt {3}  lost {4}  median RTT {5} us" -f $sz, $ok, $Count, $bad, $lost, $med
}
# rough throughput: as many 1472-byte datagrams as possible in 3 s, one outstanding at a time
$buf = New-Object byte[] 1472; $rnd.NextBytes($buf)
$n = 0; $sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 3) {
    [void]$u.Send($buf, $buf.Length, $ep)
    try { $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0); [void]$u.Receive([ref]$from); $n++ } catch { break }
}
"ping-pong 1472 B: {0} round trips in {1:N1} s = {2:N1} Mbit/s each way" -f $n, $sw.Elapsed.TotalSeconds, ($n * 1472 * 8 / $sw.Elapsed.TotalSeconds / 1e6)
$u.Close()
