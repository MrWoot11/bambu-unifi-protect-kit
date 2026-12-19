# Run in an ELEVATED PowerShell (Run as administrator), after the containers are up.
# Registers the 'Bambu cameras watchdog' task: runs watchdog.ps1 every 5 minutes (and 5 min
# after boot) as your account, "whether the user is logged on or not", same as
# 'Docker Desktop at boot'. It brings back missing/stopped containers and repairs corrupted
# local images; see watchdog.ps1. Its log is watchdog.log in the kit folder.
# You are asked for your Windows password once; Task Scheduler stores it (encrypted).
# If you change your password, re-run this. Remove with:
#   Unregister-ScheduledTask -TaskName 'Bambu cameras watchdog' -Confirm:$false

$ErrorActionPreference = 'Stop'
$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'This PowerShell is not elevated. Right-click PowerShell, choose "Run as administrator", and run this script again.'
}
$taskName = 'Bambu cameras watchdog'
$script = Join-Path $PSScriptRoot 'watchdog.ps1'
if (-not (Test-Path $script)) { throw "watchdog.ps1 not found next to this script" }

$cred = Get-Credential -UserName "$env:USERDOMAIN\$env:USERNAME" -Message 'Windows password for the account the watchdog runs as (the one running Docker Desktop)'

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`"" `
    -WorkingDirectory $PSScriptRoot
$every5 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
$boot = New-ScheduledTaskTrigger -AtStartup
$boot.Delay = 'PT5M'   # give Docker Desktop (started 1 min after boot) time to come up
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $every5, $boot -Settings $settings `
    -User $cred.UserName -Password $cred.GetNetworkCredential().Password -RunLevel Limited -Force -ErrorAction Stop | Out-Null

Get-ScheduledTask -TaskName $taskName | Format-Table TaskName, State, @{n='RunAs';e={$_.Principal.UserId}}, @{n='Logon';e={$_.Principal.LogonType}}
if ((Get-ScheduledTask -TaskName $taskName).Principal.LogonType -ne 'Password') {
    throw "The task was not updated: it does not run whether you are logged on or not."
}
"Registered. watchdog.ps1 runs every 5 minutes, logged on or not; see watchdog.log in the kit folder."
