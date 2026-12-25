# Records the Windows settings that could affect booting or the network, so a
# before and after can be compared. It only reads.
#   .\check-windows.ps1 -Save before.json
#   .\check-windows.ps1 -Compare before.json
param([string]$Save, [string]$Compare)
$ErrorActionPreference = 'SilentlyContinue'

$run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$tcpip = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters'
$now = [ordered]@{
    adapters  = @(Get-CimInstance Win32_NetworkAdapter | ForEach-Object { "$($_.Name) [$($_.ServiceName)]" } | Sort-Object)
    addresses = @(Get-NetIPAddress | ForEach-Object { "$($_.InterfaceAlias) $($_.IPAddress)" } | Sort-Object)
    routes    = @(Get-NetRoute | ForEach-Object { "$($_.DestinationPrefix) $($_.NextHop) $($_.InterfaceAlias)" } | Sort-Object -Unique)
    dns       = @(Get-DnsClientServerAddress | ForEach-Object { "$($_.InterfaceAlias) $($_.AddressFamily) $($_.ServerAddresses -join ',')" } | Sort-Object)
    dnsRules  = @(Get-DnsClientNrptRule | ForEach-Object { "$($_.Namespace) $($_.NameServers)" })
    hosts     = @((Get-FileHash "$env:SystemRoot\System32\drivers\etc\hosts").Hash)
    services  = @(Get-CimInstance Win32_Service | ForEach-Object { "$($_.Name) $($_.StartMode)" } | Where-Object { $_ -notmatch '_[0-9a-f]{4,}\s' } | Sort-Object)
    drivers   = @(Get-CimInstance Win32_SystemDriver | ForEach-Object { "$($_.Name) $($_.StartMode)" } | Sort-Object)
    firewall  = @(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules' |
        ForEach-Object { $_.PSObject.Properties } | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { "$($_.Name)=$($_.Value)" } | Sort-Object)
    startup   = @($run | ForEach-Object { (Get-Item $_).Property }) + @(Get-ChildItem ([Environment]::GetFolderPath('Startup')) | ForEach-Object Name)
    proxy     = @(Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings' | ForEach-Object { "$($_.ProxyEnable) $($_.ProxyServer) $($_.AutoConfigURL)" })
    hostname  = @((Get-ItemProperty $tcpip).Hostname, (Get-ItemProperty $tcpip).SearchList)
    boot      = @(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' | ForEach-Object { $_.BootExecute })
}

if ($Save) { $now | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $Save -Encoding utf8; "saved: $(($now.Keys | ForEach-Object { "$_ $(@($now[$_]).Count)" }) -join ', ')" }
if ($Compare) {
    $old = Get-Content -LiteralPath $Compare -Raw -Encoding utf8 | ConvertFrom-Json
    $changes = 0
    foreach ($key in $now.Keys) {
        $a = @($old.$key | Where-Object { $null -ne $_ } | ForEach-Object { "$_" }); $b = @($now[$key] | Where-Object { $null -ne $_ } | ForEach-Object { "$_" })
        foreach ($gone in ($a | Where-Object { $b -notcontains $_ })) { $changes++; "  $key removed: $gone" }
        foreach ($new in ($b | Where-Object { $a -notcontains $_ })) { $changes++; "  $key added:   $new" }
    }
    "compared $($now.Count) groups, differences: $changes"
}
