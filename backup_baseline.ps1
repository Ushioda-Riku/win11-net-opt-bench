$ErrorActionPreference = 'Continue'
param([string]$AdapterName = "")
$outDir = $PSScriptRoot
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$eth = if ($AdapterName) { Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue | Select-Object -First 1 } else { Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Sort-Object LinkSpeed -Descending | Select-Object -First 1 }
$ethIdx = $eth.ifIndex
$ethName = $eth.Name

$snapshot = [ordered]@{
    timestamp = (Get-Date).ToString('o')
    hostname = $env:COMPUTERNAME
    eth_index = $ethIdx
    eth_name = $ethName
    os = (Get-CimInstance Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber)
    adapters = (Get-NetAdapter | Select-Object Name, ifIndex, InterfaceDescription, Status, LinkSpeed, DriverVersion, MacAddress)
    ip_interfaces = (Get-NetIPInterface | Where-Object {$_.ConnectionState -eq 'Connected'} | Select-Object InterfaceAlias, InterfaceIndex, AddressFamily, NlMtu, InterfaceMetric, Dhcp, AutomaticMetric)
    dns_servers = (Get-DnsClientServerAddress -InterfaceIndex $ethIdx | Select-Object InterfaceIndex, AddressFamily, ServerAddresses)
    dns_doh = (Get-DnsClientDohServerAddress | Select-Object ServerAddress, AllowFallbackToUdp, AutoUpgrade, DohTemplate)
    tcp_global = (netsh int tcp show global)
    tcp_settings = (Get-NetTCPSetting | Select-Object SettingName, CongestionProvider, AutoTuningLevelLocal, EcnCapability, Timestamps, InitialRto, ScalingHeuristics, NonSackRttResiliency, InitialCongestionWindow, MaxSynRetransmissions)
    offload_global = (Get-NetOffloadGlobalSetting | Select-Object ReceiveSideScaling, ReceiveSegmentCoalescing, Chimney, TaskOffload, NetworkDirect, PacketCoalescingFilter)
    nic_advanced = (Get-NetAdapterAdvancedProperty -Name $ethName | Select-Object DisplayName, DisplayValue, RegistryKeyword, RegistryValue)
    teredo = (netsh interface teredo show state)
    prefix_policies = (netsh interface ipv6 show prefixpolicies)
    power_scheme = (powercfg /getactivescheme)
    reg_tcpip = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -ErrorAction SilentlyContinue)
    reg_mmcss = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' -ErrorAction SilentlyContinue)
    reg_dnscache = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' -ErrorAction SilentlyContinue)
}

$snapshot | ConvertTo-Json -Depth 6 | Set-Content -Path "$outDir\baseline_snapshot.json" -Encoding UTF8

$rollback = @'
# Rollback to Baseline Network Settings (Generic)
# Run as Administrator
$eth = if ($AdapterName) { Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue | Select-Object -First 1 } else { Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Sort-Object LinkSpeed -Descending | Select-Object -First 1 }
$ethIdx = $eth.ifIndex
$ethName = $eth.Name
Write-Host "Restoring baseline network settings for interface index $ethIdx..." -ForegroundColor Yellow

Set-DnsClientServerAddress -InterfaceIndex $ethIdx -ResetServerAddresses
Set-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv4 -NlMtuBytes 1500
Set-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv6 -NlMtuBytes 1500

netsh int tcp set global autotuninglevel=normal
netsh int tcp set global ecncapability=disabled
netsh int tcp set global timestamps=default
netsh int tcp set global rss=enabled
netsh int tcp set global rsc=enabled
netsh int tcp set global nonsackrttresiliency=disabled
netsh int tcp set global initialRto=1000
netsh int tcp set global maxsynretransmissions=4
netsh int tcp set supplemental template=internet congestionprovider=cubic
netsh int tcp set supplemental template=internetcustom congestionprovider=cubic
Set-NetTCPSetting -SettingName Internet -CongestionProvider CUBIC -ErrorAction SilentlyContinue
Set-NetTCPSetting -SettingName InternetCustom -CongestionProvider CUBIC -ErrorAction SilentlyContinue

netsh interface teredo set state natawareclient

Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' -Name 'NetworkThrottlingIndex' -Value 15 -Type DWord -ErrorAction SilentlyContinue
Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' -Name 'SystemResponsiveness' -Value 20 -Type DWord -ErrorAction SilentlyContinue

Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*EEE' -RegistryValue 1 -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*SelectiveSuspend' -RegistryValue 1 -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword 'IMR' -RegistryValue 2 -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*FlowControl' -RegistryValue 3 -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword 'WolLinkSpeed' -RegistryValue 1 -ErrorAction SilentlyContinue

Clear-DnsClientCache
Write-Host "Baseline rollback complete." -ForegroundColor Green
'@
Set-Content -Path "$outDir\rollback_to_baseline.ps1" -Value $rollback -Encoding UTF8
Write-Output "Backup saved cleanly for ethIdx=$ethIdx."
