<#
Run in an ELEVATED PowerShell (Run as administrator).
Adds one secondary IP per printer camera to a LAN NIC and opens TCP 80/554 on those IPs only.
If the NIC uses DHCP, it is switched to static with the SAME address, gateway and DNS it has now
(Windows cannot add a static secondary IP to a DHCP interface). Reserve that address in DHCP afterwards.

Example:
  .\setup-network.ps1 -Nic 'Ethernet' -CameraIps 192.168.1.241,192.168.1.242
#>
param(
    [Parameter(Mandatory)] [string]   $Nic,
    [Parameter(Mandatory)] [string[]] $CameraIps
)
$ErrorActionPreference = 'Stop'

$cur = Get-NetIPAddress -InterfaceAlias $Nic -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -notin $CameraIps -and $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
if (-not $cur) { throw "No IPv4 address found on '$Nic'." }
$prefix  = $cur.PrefixLength
$gateway = (Get-NetRoute -InterfaceAlias $Nic -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop
$dns     = (Get-DnsClientServerAddress -InterfaceAlias $Nic -AddressFamily IPv4).ServerAddresses
"Current: $($cur.IPAddress)/$prefix  gw=$gateway  dns=$($dns -join ',')"

# 1. DHCP -> static, keeping the same settings
if ((Get-NetIPInterface -InterfaceAlias $Nic -AddressFamily IPv4).Dhcp -eq 'Enabled') {
    Set-NetIPInterface -InterfaceAlias $Nic -AddressFamily IPv4 -Dhcp Disabled
    Get-NetIPAddress -InterfaceAlias $Nic -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceAlias $Nic -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    $p = @{ InterfaceAlias = $Nic; IPAddress = $cur.IPAddress; PrefixLength = $prefix }
    if ($gateway) { $p.DefaultGateway = $gateway }
    New-NetIPAddress @p | Out-Null
    if ($dns) { Set-DnsClientServerAddress -InterfaceAlias $Nic -ServerAddresses $dns }
}

# 2. Camera IPs (SkipAsSource: the host never uses them for its own outbound traffic)
foreach ($ip in $CameraIps) {
    if (-not (Get-NetIPAddress -IPAddress $ip -ErrorAction SilentlyContinue)) {
        New-NetIPAddress -InterfaceAlias $Nic -IPAddress $ip -PrefixLength $prefix -SkipAsSource $true | Out-Null
    }
}

# 3. Firewall: TCP 80 (ONVIF / web UI) and 554 (RTSP) on the camera IPs only
Get-NetFirewallRule -Name 'go2rtc-bambu-cameras' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name 'go2rtc-bambu-cameras' -DisplayName 'go2rtc Bambu cameras (ONVIF/RTSP)' `
    -Direction Inbound -Action Allow -Protocol TCP -LocalPort 80, 554 `
    -LocalAddress $CameraIps -Profile Any | Out-Null

Start-Sleep 3
Get-NetIPAddress -InterfaceAlias $Nic -AddressFamily IPv4 | Format-Table IPAddress, PrefixLength, PrefixOrigin, SkipAsSource
if ($gateway) { "Gateway reachable: $(Test-Connection $gateway -Count 2 -Quiet)" }
