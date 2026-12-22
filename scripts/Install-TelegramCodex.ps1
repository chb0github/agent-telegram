<#
.SYNOPSIS
Install a user-scoped Telegram Codex background service.
.DESCRIPTION
Agent summary: Requires PowerShell 7, Python, an authenticated codex.ps1 launcher,
and a working tg SSH helper with an existing forum topic. Inputs: topic/session,
workspace and optional launcher paths. Writes non-secret config and a CLI shim;
optionally registers current-user logon startup. Never copies credentials.
No administrator permissions. The existing service must be stopped before reinstall.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Session,
    [Parameter(Mandatory)][int]$TopicId,
    [string]$WorkingDirectory = (Get-Location).Path,
    [string]$CodexLauncher = (Get-Command codex -ErrorAction Stop).Source,
    [switch]$EnableAutoStart
)
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -lt 7) { throw 'Run this installer with PowerShell 7.' }
if([IO.Path]::GetExtension($CodexLauncher) -ne '.ps1') { throw 'Supply the authenticated PowerShell Codex launcher with -CodexLauncher.' }
$root=Join-Path $env:LOCALAPPDATA 'Ensco/TelegramCodex'
$null=New-Item -ItemType Directory -Path $root -Force
$configPath=Join-Path $root 'config.json'
if(Test-Path -LiteralPath (Join-Path $root 'status.json')) {
    $old=Get-Content -LiteralPath (Join-Path $root 'status.json') -Raw | ConvertFrom-Json
    $process=Get-Process -Id $old.pid -ErrorAction SilentlyContinue
    if($process -and $process.StartTime.ToUniversalTime() -eq ([DateTime]$old.processStarted).ToUniversalTime()) {
        throw 'Stop the existing bridge before reinstalling.'
    }
}
$selectedEnvironment=@{}
foreach($key in @('GO_BEDROCK_STATE_ROOT','AWS_PROFILE','AWS_REGION','AWS_DEFAULT_REGION')) {
    $value=[Environment]::GetEnvironmentVariable($key,'Process')
    if($value) { $selectedEnvironment[$key]=$value }
}
$config=@{
    session=$Session;topicId=$TopicId
    cwd=(Resolve-Path -LiteralPath $WorkingDirectory).Path
    launcher=(Resolve-Path -LiteralPath $CodexLauncher).Path
    python=(Get-Command python -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    telegramHelper=(Join-Path $PSScriptRoot 'tg_ssh.py')
    environment=$selectedEnvironment
}
$config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configPath -Encoding utf8NoBOM
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$acl=[Security.AccessControl.DirectorySecurity]::new()
$acl.SetAccessRuleProtection($true,$false)
foreach($sid in @($identity.User,[Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
    $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
    $acl.AddAccessRule($rule)
}
[IO.FileSystemAclExtensions]::SetAccessControl([IO.DirectoryInfo]::new($root),$acl)
$shimDirectory=Join-Path $env:USERPROFILE '.local/bin'
$null=New-Item -ItemType Directory -Path $shimDirectory -Force
$escapedScript=(Join-Path $PSScriptRoot 'TelegramCodex.ps1').Replace("'","''")
$shim="# Agent summary: forwards lifecycle arguments to the user-scoped Telegram Codex service; uses its existing credentials and configuration.`n& '$escapedScript' @args`n"
$shim | Set-Content -LiteralPath (Join-Path $shimDirectory 'telegram-codex.ps1') -Encoding utf8NoBOM
$userPath=[Environment]::GetEnvironmentVariable('PATH','User')
if($shimDirectory -notin ($userPath -split ';')) {
    [Environment]::SetEnvironmentVariable('PATH',"$shimDirectory;$userPath",'User')
}
if($shimDirectory -notin ($env:PATH -split ';')) { $env:PATH="$shimDirectory;$env:PATH" }
$startup='disabled'
if($EnableAutoStart) {
    $pwsh=(Get-Command pwsh -ErrorAction Stop).Source
    $watcher=Join-Path $PSScriptRoot 'Watch-TelegramCodex.ps1'
    $arguments="-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -File `"$watcher`" -ConfigPath `"$configPath`""
    try {
        $taskAction=New-ScheduledTaskAction -Execute $pwsh -Argument $arguments
        $trigger=New-ScheduledTaskTrigger -AtLogOn -User $identity.Name
        $principal=New-ScheduledTaskPrincipal -UserId $identity.Name -LogonType Interactive -RunLevel Limited
        $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
        $null=Register-ScheduledTask -TaskName 'TelegramCodex' -Action $taskAction -Trigger $trigger -Principal $principal -Settings $settings -Force
        $startup='current-user scheduled task: TelegramCodex'
    } catch {
        $shortcutPath=Join-Path ([Environment]::GetFolderPath('Startup')) 'Telegram Codex.lnk'
        $wsh=New-Object -ComObject WScript.Shell
        $shortcut=$wsh.CreateShortcut($shortcutPath)
        $shortcut.TargetPath=$pwsh; $shortcut.Arguments=$arguments
        $shortcut.WorkingDirectory=$config.cwd; $shortcut.WindowStyle=7
        $shortcut.Save()
        $startup='current-user Startup folder shortcut'
    }
}
@{config=$configPath;command=(Get-Command telegram-codex).Source;autostart=$startup} | ConvertTo-Json
