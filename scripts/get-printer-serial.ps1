# Prints a Bambu printer's serial number (needed for MQTT status) by reading the
# CN of the TLS certificate on its MQTT port 8883. No login needed.
#   .\get-printer-serial.ps1 192.168.1.50 [192.168.1.51 ...]
param([Parameter(Mandatory, ValueFromRemainingArguments)] [string[]] $PrinterIps)
foreach ($ip in $PrinterIps) {
    try {
        $tcp = [Net.Sockets.TcpClient]::new($ip, 8883)
        $ssl = [Net.Security.SslStream]::new($tcp.GetStream(), $false, { $true })
        $ssl.AuthenticateAsClient($ip)
        "$ip  serial=$(($ssl.RemoteCertificate.Subject -replace '^CN=',''))"
        $ssl.Dispose(); $tcp.Dispose()
    } catch { "$ip  ERROR: $($_.Exception.Message)" }
}
