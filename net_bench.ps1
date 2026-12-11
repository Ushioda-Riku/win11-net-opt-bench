param(
    [string]$Label = "iter",
    [int]$PingCount = 6,
    [string]$AdapterName = "",
    [string]$Gateway = ""
)

$ErrorActionPreference = 'Continue'
$outDir = $PSScriptRoot
$eth = if ($AdapterName) { Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue | Select-Object -First 1 } else { Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Sort-Object LinkSpeed -Descending | Select-Object -First 1 }
if (-not $Gateway) { $Gateway = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $eth.ifIndex -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop }
$ethIdx = $eth.ifIndex

function Get-Percentile($arr, $p) {
    if (-not $arr -or $arr.Count -eq 0) { return $null }
    $sorted = $arr | Sort-Object
    $idx = [math]::Ceiling(($p / 100.0) * $sorted.Count) - 1
    if ($idx -lt 0) { $idx = 0 }
    if ($idx -ge $sorted.Count) { $idx = $sorted.Count - 1 }
    return [math]::Round([double]$sorted[$idx], 3)
}

function Parse-PingOutput($out, $target, $count) {
    $times = @()
    foreach ($line in $out) {
        if ($line -match '[=<](\d+(?:\.\d+)?)ms') { $times += [double]$matches[1] }
    }
    if ($times.Count -eq 0) {
        return [ordered]@{ target=$target; sent=$count; received=0; loss_pct=100.0; avg_ms=$null; p50_ms=$null; p95_ms=$null; jitter_ms=$null }
    }
    $diffs = @()
    for ($i = 1; $i -lt $times.Count; $i++) { $diffs += [math]::Abs($times[$i] - $times[$i-1]) }
    $jitter = if ($diffs.Count -gt 0) { [math]::Round(($diffs | Measure-Object -Average).Average, 3) } else { 0.0 }
    return [ordered]@{
        target = $target; sent = $count; received = $times.Count
        loss_pct = [math]::Round((($count - $times.Count) / [double]$count) * 100.0, 2)
        min_ms = [math]::Round(($times | Measure-Object -Minimum).Minimum, 3)
        avg_ms = [math]::Round(($times | Measure-Object -Average).Average, 3)
        p50_ms = Get-Percentile $times 50
        p95_ms = Get-Percentile $times 95
        max_ms = [math]::Round(($times | Measure-Object -Maximum).Maximum, 3)
        jitter_ms = $jitter
    }
}

# 1. Parallel ICMP pings (~6 seconds total)
$targets = @(
    @{ key='gw'; host=$Gateway; v6=$false },
    @{ key='cf_v4'; host='1.1.1.1'; v6=$false },
    @{ key='cf_v6'; host='2606:4700:4700::1111'; v6=$true },
    @{ key='gg_v4'; host='8.8.8.8'; v6=$false },
    @{ key='gg_v6'; host='2001:4860:4860::8888'; v6=$true }
)
$pingJobs = @{}
foreach ($t in $targets) {
    $pingJobs[$t.key] = Start-Job -ScriptBlock {
        param($h, $c, $v6)
        if ($v6) { & ping.exe -6 -n $c -w 1000 $h 2>&1 } else { & ping.exe -4 -n $c -w 1000 $h 2>&1 }
    } -ArgumentList $t.host, $PingCount, $t.v6
}

# 2. While pings run, measure Cold/Warm DNS
$domains = @('www.google.com', 'github.com', 'www.cloudflare.com', 'www.yahoo.co.jp', 'www.amazon.co.jp', 'arxiv.org')
Clear-DnsClientCache -ErrorAction SilentlyContinue
$coldTimes = @()
foreach ($d in $domains) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $null = Resolve-DnsName -Name $d -Type A -NoHostsFile -DnsOnly -ErrorAction SilentlyContinue
    $sw.Stop()
    $coldTimes += $sw.Elapsed.TotalMilliseconds
}
$warmTimes = @()
foreach ($d in $domains) {
    $null = Resolve-DnsName -Name $d -Type A -NoHostsFile -ErrorAction SilentlyContinue
}
foreach ($d in $domains) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $null = Resolve-DnsName -Name $d -Type A -NoHostsFile -ErrorAction SilentlyContinue
    $sw.Stop()
    $warmTimes += $sw.Elapsed.TotalMilliseconds
}

# Collect pings
$pingResults = [ordered]@{}
foreach ($t in $targets) {
    $rawOut = Receive-Job -Job $pingJobs[$t.key] -Wait -AutoRemoveJob
    $pingResults[$t.key] = Parse-PingOutput $rawOut $t.host $PingCount
}

function Measure-CurlEndpoint($url, $extraArgs = @()) {
    $fmt = '{"dns":%{time_namelookup},"connect":%{time_connect},"tls":%{time_appconnect},"ttfb":%{time_starttransfer},"total":%{time_total},"speed_bps":%{speed_download},"http_code":%{http_code}}'
    $argsList = @('-s', '-o', 'NUL', '-w', $fmt, '--max-time', '12') + $extraArgs + @($url)
    $raw = & curl.exe @argsList 2>$null
    try { return ($raw | ConvertFrom-Json) } catch { return [ordered]@{ error = $raw } }
}

$tcpBefore = (netsh int ipv4 show tcpstats | Select-String 'Retransmitted Segments|Retransmits Of First SYN') -join '; '

# 3. HTTP TTFB (v4 + v6)
$httpRes = [ordered]@{
    google_v4 = Measure-CurlEndpoint 'https://www.google.com/' @('-4')
    google_v6 = Measure-CurlEndpoint 'https://www.google.com/' @('-6')
    github_v4 = Measure-CurlEndpoint 'https://github.com/' @('-4')
    yahoo_jp  = Measure-CurlEndpoint 'https://www.yahoo.co.jp/'
}

# 4. Download 25MB + Upload 5MB with Loaded Ping during Upload
$dl = Measure-CurlEndpoint 'https://speed.cloudflare.com/__down?bytes=25000000'

$tmpFile = "$env:TEMP\net_bench_up_5m.bin"
if (-not (Test-Path $tmpFile)) {
    $bytes = New-Object byte[] (5 * 1024 * 1024)
    (New-Object Random).NextBytes($bytes)
    [IO.File]::WriteAllBytes($tmpFile, $bytes)
}
$bloatPingJob = Start-Job -ScriptBlock { & ping.exe -4 -n 4 -w 1000 1.1.1.1 2>&1 }
Start-Sleep -Milliseconds 150
$fmtUp = '{"ttfb":%{time_starttransfer},"total":%{time_total},"speed_up_bps":%{speed_upload},"http_code":%{http_code}}'
$upRaw = & curl.exe -s -o NUL -w $fmtUp --max-time 12 -X POST --data-binary "@$tmpFile" 'https://speed.cloudflare.com/__up' 2>$null
$up = try { $upRaw | ConvertFrom-Json } catch { [ordered]@{ error = $upRaw } }
$bloatRaw = Receive-Job -Job $bloatPingJob -Wait -AutoRemoveJob
$bloatStats = Parse-PingOutput $bloatRaw '1.1.1.1' 4

$unloadedAvg = $pingResults['cf_v4'].avg_ms
$bloatDelta = if ($null -ne $bloatStats.avg_ms -and $null -ne $unloadedAvg) { [math]::Round($bloatStats.avg_ms - $unloadedAvg, 3) } else { $null }

$result = [ordered]@{
    label = $Label
    timestamp = (Get-Date).ToString('o')
    ipv4_mtu = (Get-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv4).NlMtu
    ipv6_mtu = (Get-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv6).NlMtu
    eth_metric_v4 = (Get-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv4).InterfaceMetric
    dns_v4 = @((Get-DnsClientServerAddress -InterfaceIndex $ethIdx -AddressFamily IPv4).ServerAddresses)
    dns_v6 = @((Get-DnsClientServerAddress -InterfaceIndex $ethIdx -AddressFamily IPv6).ServerAddresses)
    pings = $pingResults
    dns = [ordered]@{
        cold_avg_ms = [math]::Round(($coldTimes | Measure-Object -Average).Average, 2)
        cold_p95_ms = Get-Percentile $coldTimes 95
        warm_avg_ms = [math]::Round(($warmTimes | Measure-Object -Average).Average, 2)
    }
    http_ttfb_ms = [ordered]@{
        google_v4 = if ($httpRes.google_v4.ttfb) { [math]::Round($httpRes.google_v4.ttfb * 1000, 1) } else { $null }
        google_v6 = if ($httpRes.google_v6.ttfb) { [math]::Round($httpRes.google_v6.ttfb * 1000, 1) } else { $null }
        github_v4 = if ($httpRes.github_v4.ttfb) { [math]::Round($httpRes.github_v4.ttfb * 1000, 1) } else { $null }
        yahoo_jp  = if ($httpRes.yahoo_jp.ttfb)  { [math]::Round($httpRes.yahoo_jp.ttfb * 1000, 1) } else { $null }
    }
    throughput = [ordered]@{
        dl_mbps = if ($dl.speed_bps) { [math]::Round(([double]$dl.speed_bps * 8.0) / 1e6, 2) } else { $null }
        up_mbps = if ($up.speed_up_bps) { [math]::Round(([double]$up.speed_up_bps * 8.0) / 1e6, 2) } else { $null }
        unloaded_cf_v4_ms = $unloadedAvg
        loaded_up_ping_avg_ms = $bloatStats.avg_ms
        loaded_up_ping_p95_ms = $bloatStats.p95_ms
        up_bloat_delta_ms = $bloatDelta
    }
    tcp_retrans_before = $tcpBefore
    tcp_retrans_after = (netsh int ipv4 show tcpstats | Select-String 'Retransmitted Segments|Retransmits Of First SYN') -join '; '
}

$outFile = "$outDir\bench_$Label.json"
$result | ConvertTo-Json -Depth 5 | Set-Content -Path $outFile -Encoding UTF8
Write-Output ($result | ConvertTo-Json -Depth 4)
