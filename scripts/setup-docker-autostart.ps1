# Run in an ELEVATED PowerShell (Run as administrator).
# Starts Docker Desktop at boot, before anyone logs in, via a scheduled task that runs
# as your account "whether the user is logged on or not". Containers with
# restart: unless-stopped (the cameras, spoolman, influxdb...) then come back by themselves.
#
# Docker Desktop has no official Windows-service mode; this is the standard workaround.
# You are asked for your Windows password once: Task Scheduler stores it (encrypted)
# so it can start the task without a logon. If you change your password, re-run this.

$ErrorActionPreference = 'Stop'
$taskName = 'Docker Desktop at boot'
$exe = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'

$cred = Get-Credential -UserName "$env:USERDOMAIN\$env:USERNAME" -Message 'Windows password for the account Docker Desktop runs as'

$action = New-ScheduledTaskAction -Execute $exe
$trigger = New-ScheduledTaskTrigger -AtStartup
$trigger.Delay = 'PT1M'   # give networking and the Hyper-V switches a minute first
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 2)

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings `
    -User $cred.UserName -Password $cred.GetNetworkCredential().Password -RunLevel Highest -Force | Out-Null

Get-ScheduledTask -TaskName $taskName | Format-Table TaskName, State, @{n='RunAs';e={$_.Principal.UserId}}, @{n='Logon';e={$_.Principal.LogonType}}
"Registered. Docker Desktop will start 1 minute after boot, with or without a logon."
