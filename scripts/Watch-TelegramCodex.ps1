<#
.SYNOPSIS
User-session supervisor for the Telegram Codex bridge.
.DESCRIPTION
Agent summary: Runs TelegramCodex.ps1, restarting failed runs with bounded
backoff. Inputs: non-secret config path. Outputs: bridge status and private logs.
Uses the current user's existing CLI/SSH credentials. No elevation or inbound
listener. A stop file requests orderly shutdown and prevents restart.
#>
param([string]$ConfigPath = "$env:LOCALAPPDATA/Ensco/TelegramCodex/config.json")
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $ConfigPath
try { $watchLock=[IO.File]::Open((Join-Path $root 'supervisor.lock'),'OpenOrCreate','ReadWrite','None') }
catch { exit 0 }
$delay=15
try {
    while(-not (Test-Path -LiteralPath (Join-Path $root 'stop'))) {
        $began=[DateTime]::UtcNow
        & "$PSScriptRoot/TelegramCodex.ps1" -Action Run -ConfigPath $ConfigPath
        if(Test-Path -LiteralPath (Join-Path $root 'stop')) { break }
        if(([DateTime]::UtcNow-$began).TotalMinutes -ge 5) { $delay=15 }
        for($i=0;$i -lt $delay;$i++) {
            if(Test-Path -LiteralPath (Join-Path $root 'stop')) { break }
            Start-Sleep -Seconds 1
        }
        $delay=[Math]::Min(300,$delay*2)
    }
} finally { $watchLock.Dispose() }
