param([string]$AdapterName = "")
# Rollback to Baseline Network Settings
# Run as Administrator
$eth = if ($AdapterName) { Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue | Select-Object -First 1 } else { Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Sort-Object LinkSpeed -Descending | Select-Object -First 1 }
$wifi = Get-NetAdapter | Where-Object { $_.Name -like '*Wi-Fi*' -or $_.InterfaceDescription -like '*Wireless*' } | Select-Object -First 1
$vdir = Get-NetAdapter | Where-Object { $_.InterfaceDescription -like '*Wi-Fi Direct*' -and $_.Status -eq 'Up' } | Select-Object -First 1
$ethIdx = $eth.ifIndex
$ethName = $eth.Name

Write-Host "Restoring baseline network settings for interface index $ethIdx..." -ForegroundColor Yellow

# 1. Restore Ethernet DNS to DHCP & Dnscache registry defaults
Set-DnsClientServerAddress -InterfaceIndex $ethIdx -ResetServerAddresses
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' -Name 'MaxNegativeCacheTtl' -ErrorAction SilentlyContinue
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' -Name 'EnableAutoDoh' -ErrorAction SilentlyContinue

# 2. Restore IPv4/IPv6 MTU to 1500
Set-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv4 -NlMtuBytes 1500
Set-NetIPInterface -InterfaceIndex $ethIdx -AddressFamily IPv6 -NlMtuBytes 1500

# 3. Restore Automatic Metrics
Set-NetIPInterface -InterfaceIndex $ethIdx -AutomaticMetric Enabled
if ($wifi) { Set-NetIPInterface -InterfaceIndex $wifi.ifIndex -AutomaticMetric Enabled -ErrorAction SilentlyContinue }
if ($vdir) {
    Set-NetIPInterface -InterfaceIndex $vdir.ifIndex -AutomaticMetric Enabled -ErrorAction SilentlyContinue
    Set-DnsClient -InterfaceIndex $vdir.ifIndex -RegisterThisConnectionsAddress $true -ErrorAction SilentlyContinue
}

# 4. Restore TCP Global (Pacing Profile = off)
netsh int tcp set global pacingprofile=off
netsh int tcp set global autotuninglevel=normal
netsh int tcp set global ecncapability=disabled
netsh int tcp set supplemental template=internet congestionprovider=cubic

# 5. Restore Teredo / 6to4 / ISATAP
netsh interface teredo set state natawareclient
netsh interface 6to4 set state default
netsh interface isatap set state default

# 6. Restore AC Power Plan defaults (ASPM=2, USB Selective Suspend=1, USB 3 LPM=2)
powercfg /setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 2
powercfg /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 1
powercfg /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 d4e98f31-5ffe-4ce1-be31-1b38b384c009 2
powercfg /setactive SCHEME_CURRENT

# 7. Restore AFD FastSendDatagramThreshold
Remove-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\AFD\Parameters' -Name 'FastSendDatagramThreshold' -ErrorAction SilentlyContinue

# 8. Restore NIC Advanced Properties (if supported by driver) (-NoRestart; applies on next reboot)
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*EEE' -RegistryValue 1 -NoRestart -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*SelectiveSuspend' -RegistryValue 1 -NoRestart -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword 'IMR' -RegistryValue 2 -NoRestart -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*FlowControl' -RegistryValue 3 -NoRestart -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword '*LsoV1IPv4' -RegistryValue 1 -NoRestart -ErrorAction SilentlyContinue
Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword 'WolLinkSpeed' -RegistryValue 1 -NoRestart -ErrorAction SilentlyContinue

Clear-DnsClientCache
Write-Host "Full baseline rollback complete. Reboot to apply NIC/AFD driver settings." -ForegroundColor Green
