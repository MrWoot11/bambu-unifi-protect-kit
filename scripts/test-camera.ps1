<#
Checks one go2rtc camera the way UniFi Protect sees it:
web UI login, ONVIF GetDeviceInformation + GetProfiles (WS-Security digest, like Protect),
a snapshot, and how many H.264 slices each frame has (must be 1 for Protect).
  .\test-camera.ps1 -Ip 192.168.1.241 -Stream x1c -Container bambu-x1c -User admin -Pass secret
#>
param(
    [Parameter(Mandatory)] [string] $Ip,
    [Parameter(Mandatory)] [string] $Stream,
    [Parameter(Mandatory)] [string] $Container,
    [Parameter(Mandatory)] [string] $User,
    [Parameter(Mandatory)] [string] $Pass
)

function New-WsseSoap([string]$body) {
    $nonce = [byte[]]::new(16); [Security.Cryptography.RandomNumberGenerator]::Fill($nonce)
    $created = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $digest = [Convert]::ToBase64String([Security.Cryptography.SHA1]::HashData([byte[]]($nonce + [Text.Encoding]::UTF8.GetBytes($created + $Pass))))
    "<?xml version=`"1.0`"?><s:Envelope xmlns:s=`"http://www.w3.org/2003/05/soap-envelope`"><s:Header><Security xmlns=`"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd`"><UsernameToken><Username>$User</Username><Password Type=`"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest`">$digest</Password><Nonce EncodingType=`"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary`">$([Convert]::ToBase64String($nonce))</Nonce><Created xmlns=`"http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd`">$created</Created></UsernameToken></Security></s:Header><s:Body>$body</s:Body></s:Envelope>"
}

"web UI (with login):  HTTP " + (curl.exe -s -o NUL -w "%{http_code}" -u "${User}:${Pass}" "http://$Ip/")
$r = curl.exe -s -w "`nHTTP %{http_code}" -H "Content-Type: application/soap+xml" -d (New-WsseSoap '<GetDeviceInformation xmlns="http://www.onvif.org/ver10/device/wsdl"/>') "http://$Ip/onvif/device_service"
"ONVIF device info:    " + (($r | Select-String 'Model>[^<]+|HTTP \d+' -AllMatches | ForEach-Object { $_.Matches.Value }) -join ' | ')
$r = curl.exe -s -H "Content-Type: application/soap+xml" -d (New-WsseSoap '<GetProfiles xmlns="http://www.onvif.org/ver10/media/wsdl"/>') "http://$Ip/onvif/media_service"
"ONVIF profiles:       " + (($r | Select-String 'token="[^"]*"' -AllMatches | ForEach-Object { $_.Matches.Value } | Select-Object -Unique) -join ' ')
$snap = Join-Path $env:TEMP "$Stream-snapshot.jpg"
"snapshot:             " + (curl.exe -s -m 30 -o $snap -w "HTTP %{http_code}, %{size_download} bytes" -u "${User}:${Pass}" "http://$Ip/api/frame.jpeg?src=$Stream") + "  -> $snap"
$slices = docker exec $Container sh -c "timeout 20 ffmpeg -hide_banner -loglevel trace -rtsp_transport tcp -i rtsp://127.0.0.1:554/$Stream -an -c copy -bsf:v trace_headers -frames:v 30 -f null - 2>&1 | grep -c first_mb_in_slice"
"slices in 30 frames:  $slices  (30 = good; more = Protect will smear)"
$a = curl.exe -s -m 5 -u "${User}:${Pass}" "http://$Ip/api/streams?src=$Stream" | ConvertFrom-Json
Start-Sleep 20
$b = curl.exe -s -m 5 -u "${User}:${Pass}" "http://$Ip/api/streams?src=$Stream" | ConvertFrom-Json
"encoder restarts:     producer id $($a.producers[0].id) -> $($b.producers[0].id) over 20 s (same id = stable)"
