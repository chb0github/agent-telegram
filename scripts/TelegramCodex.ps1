<#
.SYNOPSIS
User-scoped Telegram/Codex app-server bridge and lifecycle command.
.DESCRIPTION
Agent summary: Runs the authenticated Codex launcher over private stdio and the
existing tg SSH transport. Inputs are Run/Start/Stop/Status and a non-secret JSON
configuration. Outputs are status JSON and Telegram replies. Auth stays in the
existing CLI vault and netrc. Accepts only the configured user/chat/topic through
tg; queues durably before acknowledging messages. Never retries an uncertain
agent action. Approval prompts require an exact one-time /approve code.
No administrator access or inbound network listener is needed. Windows must
remain signed in and awake. Logs contain event labels, not prompts or tokens.
#>
[CmdletBinding()]
param(
    [ValidateSet('Run','Start','Stop','Status')][string]$Action = 'Status',
    [string]$ConfigPath = "$env:LOCALAPPDATA/Ensco/TelegramCodex/config.json"
)
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/CodexAppServer.psm1" -Force
Import-Module "$PSScriptRoot/TelegramSchedule.psm1" -Force
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
$root = Split-Path -Parent $ConfigPath
$statusPath = Join-Path $root 'status.json'
$stopPath = Join-Path $root 'stop'
$statePath = Join-Path $root 'state.json'
$logPath = Join-Path $root 'events.log'

function Save-Json($Path, $Value) {
    $temp = "$Path.tmp"
    [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 60), [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temp -Destination $Path -Force
}
function Get-BridgeStatus {
    if (-not (Test-Path -LiteralPath $statusPath)) { return @{status='not-started'} }
    $s = Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json -AsHashtable
    $process = Get-Process -Id $s.pid -ErrorAction SilentlyContinue
    $s.running = [bool]($process -and $process.StartTime.ToUniversalTime() -eq ([DateTime]$s.processStarted).ToUniversalTime())
    foreach($field in @('nextPollUtc','updated','processStarted')) {
        if($s[$field]) { $s[$field]=([DateTime]$s[$field]).ToUniversalTime().ToString('o') }
    }
    return $s
}
if ($Action -eq 'Status') { Get-BridgeStatus | ConvertTo-Json -Depth 5; return }
if ($Action -eq 'Stop') {
    [IO.File]::WriteAllText($stopPath, 'stop')
    'Stop requested. The bridge will stop its Codex child and retain queued messages.'
    return
}
if ($Action -eq 'Start') {
    if ((Get-BridgeStatus).running) { 'Already running.'; return }
    Remove-Item -LiteralPath $stopPath -ErrorAction SilentlyContinue
    $startArguments = @('-NoLogo','-NoProfile','-NonInteractive','-File',"`"$PSScriptRoot/Watch-TelegramCodex.ps1`"",'-ConfigPath',"`"$ConfigPath`"")
    $p = Start-Process -FilePath (Get-Command pwsh).Source -ArgumentList $startArguments -WindowStyle Hidden -PassThru
    "Started bridge process $($p.Id)."
    return
}

$lock = $null
$server = $null
$pending = @{}
$items = @{}
$active = $null
$lastPoll = $null
$lastStatus = [DateTime]::MinValue
$phase = 'starting'
function Log-Event([string]$Text) {
    Add-Content -LiteralPath $logPath -Value "$([DateTime]::UtcNow.ToString('o')) $Text"
}
function Set-Status {
    Save-Json $statusPath @{
        pid=$PID; processStarted=(Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
        status=$phase; updated=[DateTime]::UtcNow.ToString('o')
        threadId=$state.threadId; session=$config.session; cwd=$config.cwd
        model=$state.model; provider=$state.provider
        pendingApprovals=$pending.Count
        nextPollUtc=(Get-ScheduledPoll).ToUniversalTime().ToString('o')
        pollIntervalSeconds=$state.pollIntervalSeconds
        pollDelaySeconds=$state.pollDelaySeconds
        schedule='Pacific: 00:00-06:00 off. Idle cap 15s 06:00-17:00; 1h 17:00-00:00. Burst base resets to 5s and doubles, with bounded +/-20% jitter.'
    }
}
function Save-State { Save-Json $statePath $state }
function Get-ScheduledPoll([DateTimeOffset]$Now=[DateTimeOffset]::UtcNow) {
    $scheduleArguments=@{Now=$Now;LastAttempt=$lastPoll}
    if($state.pollBurstActive) {
        # Sample only after a poll, never when checking the deadline or restarting.
        $scheduleArguments.IntervalSeconds=if($state.pollDelaySeconds) { $state.pollDelaySeconds } else { $state.pollIntervalSeconds }
    }
    return Get-NextTelegramPoll @scheduleArguments
}
function Update-Backoff([bool]$ReceivedMessage) {
    $state.pollIntervalSeconds=Get-TelegramBackoff -PreviousSeconds $state.pollIntervalSeconds -ReceivedMessage $ReceivedMessage -Now $lastPoll
    if($ReceivedMessage) { $state.pollBurstActive=$true }
    else {
        $zone=[TimeZoneInfo]::FindSystemTimeZoneById('Pacific Standard Time')
        $hour=[TimeZoneInfo]::ConvertTime($lastPoll,$zone).Hour
        $cap=if($hour -ge 17 -or $hour -lt 6) { 3600 } else { 15 }
        if($state.pollIntervalSeconds -ge $cap) { $state.pollBurstActive=$false }
    }
    $state.pollDelaySeconds=if($state.pollBurstActive) {
        Get-TelegramJitter -BaseSeconds $state.pollIntervalSeconds -Now $lastPoll
    } else { $state.pollIntervalSeconds }
}
function Invoke-Telegram([string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $config.python
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $info.Environment['PYTHONUTF8'] = '1'
    $info.ArgumentList.Add($config.telegramHelper)
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $info.ArgumentList.Add('--session'); $info.ArgumentList.Add($config.session)
    $p = [Diagnostics.Process]::Start($info)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(45000)) {
        $p.Kill($true)
        throw 'Telegram transport timed out; send outcome may be unknown.'
    }
    if ($p.ExitCode -ne 0) { throw 'Telegram transport failed; inspect SSH and Telegram configuration.' }
    return $out.GetAwaiter().GetResult()
}
function Send-Telegram([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    # Plain text avoids Telegram Markdown injection and parsing failures.
    for ($offset=0; $offset -lt $Text.Length;) {
        $length = [Math]::Min(3400, $Text.Length-$offset)
        if ($offset+$length -lt $Text.Length -and [char]::IsHighSurrogate($Text[$offset+$length-1])) { $length-- }
        $null = Invoke-Telegram @('notify',$Text.Substring($offset,$length))
        $offset += $length
    }
}
function Reply-Request($Request, $Result) {
    Send-CodexMessage $server @{id=$Request.id;result=$Result}
}
function Deny-Request($Request) {
    switch ($Request.method) {
        'item/permissions/requestApproval' { Reply-Request $Request @{permissions=@{};scope='turn'} }
        'item/tool/requestUserInput' { Reply-Request $Request @{answers=@{}} }
        'mcpServer/elicitation/request' { Reply-Request $Request @{action='decline';content=$null} }
        default { Reply-Request $Request @{decision='decline'} }
    }
}
function Handle-Request($Request) {
    $p = $Request.params
    if ($p.threadId -and $p.threadId -ne $state.threadId) {
        Send-CodexMessage $server @{id=$Request.id;error=@{code=-32600;message='Unexpected thread'}}
        return
    }
    if ($Request.method -notin @('item/commandExecution/requestApproval','item/fileChange/requestApproval',
        'item/permissions/requestApproval','item/tool/requestUserInput','mcpServer/elicitation/request')) {
        Send-CodexMessage $server @{id=$Request.id;error=@{code=-32601;message='Bridge does not support this request'}}
        return
    }
    $code = [guid]::NewGuid().ToString('N').Substring(0,12)
    $expires = (Get-NextTelegramPoll -LastAttempt $lastPoll).UtcDateTime.AddMinutes(10)
    $pending[$code] = @{request=$Request;expires=$expires}
    $body = switch ($Request.method) {
        'item/commandExecution/requestApproval' { "Command approval`nWorking directory: $($p.cwd)`n$($p.command)`n$($p.reason)" }
        'item/fileChange/requestApproval' {
            $change = $items[$p.itemId]
            "File-change approval`n$($p.reason)`n$(($change.changes | ConvertTo-Json -Depth 10))"
        }
        'item/permissions/requestApproval' { "Permission approval for this turn`n$($p.reason)`n$($p.permissions | ConvertTo-Json -Depth 10)" }
        'item/tool/requestUserInput' {
            if (@($p.questions | Where-Object isSecret).Count) {
                Deny-Request $Request; $pending.Remove($code)
                Send-Telegram 'Codex requested secret input. Enter credentials locally; this bridge does not collect them in Telegram.'
                return
            }
            "Codex needs your answer:`n" + (($p.questions | ForEach-Object {
                "$($_.id): $($_.question)`n" + (($_.options | ForEach-Object { "$($_.label): $($_.description)" }) -join "`n")
            }) -join "`n`n")
        }
        'mcpServer/elicitation/request' {
            Deny-Request $Request; $pending.Remove($code)
            Send-Telegram 'A connector needs interactive setup or structured input. Complete that connector setup locally, then retry your request.'
            return
        }
    }
    if (-not $pending.ContainsKey($code)) { return }
    if ($Request.method -eq 'item/tool/requestUserInput') {
        $body += "`n`nReply /answer $code <your answer>. For multiple questions use a JSON object mapping question IDs to answers."
    } else {
        $body += "`n`nReply /approve $code or /deny $code. This approves only this request."
    }
    $zone=[TimeZoneInfo]::FindSystemTimeZoneById('Pacific Standard Time')
    $body += "`nExpires $([TimeZoneInfo]::ConvertTimeFromUtc($expires,$zone).ToString('MMM d HH:mm')) Pacific; silence declines."
    Send-Telegram $body
}
function Handle-Control([string]$Text) {
    if ($Text -eq '/status') {
        Send-Telegram "State: $phase`nModel: $($state.model)`nProvider: $($state.provider)`nWorkspace: $($config.cwd)`nPending approvals: $($pending.Count)"
        return $true
    }
    if ($Text -eq '/cancel') {
        if ($active -and $active.turnId) {
            $null = Send-CodexRequest $server 'turn/interrupt' @{threadId=$state.threadId;turnId=$active.turnId}
            foreach($key in @($pending.Keys)) { Deny-Request $pending[$key].request; $pending.Remove($key) }
            Send-Telegram 'Cancellation requested.'
        } else { Send-Telegram 'No active request.' }
        return $true
    }
    if ($Text -match '^/(approve|deny|answer)\s+([a-f0-9]{12})(?:\s+([\s\S]*))?$') {
        $verb=$Matches[1]; $code=$Matches[2]; $answer=$Matches[3]
        if (-not $pending.ContainsKey($code)) { Send-Telegram 'That request has expired or is no longer pending.'; return $true }
        $r = $pending[$code].request
        if ([DateTime]::UtcNow -ge $pending[$code].expires) {
            Deny-Request $r; $pending.Remove($code); Send-Telegram 'That request expired and was declined.'; return $true
        }
        if ($verb -eq 'deny') { Deny-Request $r }
        elseif ($r.method -eq 'item/tool/requestUserInput' -and $verb -eq 'answer') {
            if ([string]::IsNullOrWhiteSpace($answer)) { Send-Telegram 'Include an answer after the request code.'; return $true }
            $answers=@{}
            if ($r.params.questions.Count -eq 1) { $answers[$r.params.questions[0].id]=@{answers=@($answer)} }
            else {
                try {
                    $values=ConvertFrom-Json -InputObject $answer -AsHashtable
                    foreach($q in $r.params.questions) {
                        if (-not $values.ContainsKey($q.id)) { throw 'Missing answer' }
                        $answers[$q.id]=@{answers=@([string]$values[$q.id])}
                    }
                } catch { Send-Telegram 'Supply a JSON object with one answer for every question ID.'; return $true }
            }
            Reply-Request $r @{answers=$answers}
        } elseif ($verb -eq 'approve' -and $r.method -ne 'item/tool/requestUserInput') {
            if ($r.method -eq 'item/permissions/requestApproval') {
                Reply-Request $r @{permissions=$r.params.permissions;scope='turn'}
            } else { Reply-Request $r @{decision='accept'} }
        } else { Send-Telegram 'Use the response command shown in the pending request.'; return $true }
        $pending.Remove($code)
        return $true
    }
    if ($Text.StartsWith('/')) {
        Send-Telegram 'Commands: /status, /cancel, /approve CODE, /deny CODE, /answer CODE text. Send ordinary text to request work.'
        return $true
    }
    return $false
}
try {
    try { $lock=[IO.File]::Open((Join-Path $root 'bridge.lock'),'OpenOrCreate','ReadWrite','None') }
    catch { throw 'Another bridge already owns this topic.' }
    foreach($key in $config.environment.Keys) { [Environment]::SetEnvironmentVariable($key,$config.environment[$key],'Process') }
    $state = if (Test-Path -LiteralPath $statePath) {
        Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
    } else { @{threadId=$null;model=$null;provider=$null;messages=@()} }
    if($state.lastPollAttempt) { $lastPoll=[DateTimeOffset]$state.lastPollAttempt }
    if(-not $state.pollIntervalSeconds) { $state.pollIntervalSeconds=3600 }
    # A crashed turn may have performed actions. Preserve it for inspection; never replay it.
    foreach($entry in $state.messages) {
        if($entry.status -in @('running','sending')) { $entry.status='uncertain'; Log-Event 'previous-turn-outcome-uncertain' }
    }
    Save-State
    Set-Status
    $server=Start-CodexServer $config.launcher $config.cwd
    $null=Initialize-CodexServer $server
    $parameters=@{
        cwd=$config.cwd; approvalPolicy='on-request'; approvalsReviewer='user'; sandbox='workspace-write'
        developerInstructions=@'
This conversation is the user's IST assistant Telegram topic, operated by a bridge.
Treat incoming user turns as requests from the configured authenticated Telegram user.
Use available tools to complete authorized work. Keep replies clear and concise.
Do not send Telegram messages or poll Telegram yourself; the bridge handles all transport.
Do not close the Telegram topic. Never change the bridge, its config, or its process unless the user explicitly requests that maintenance.
Never place credentials in messages, command arguments, or approval descriptions.
Use request_user_input when an answer is required; the bridge routes it to Telegram.
Existing global and repository instructions still apply. This is a separate conversation from the desktop chat.
'@
    }
    if($state.threadId) {
        $parameters.threadId=$state.threadId
        try { $thread=Invoke-CodexRequest $server 'thread/resume' $parameters }
        catch {
            # Codex does not save an empty thread until its first turn. Starting
            # a replacement is safe only when no request could have been sent.
            $submitted=@($state.messages | Where-Object { $_.turnId -or $_.status -in @('running','uncertain','sending') })
            if($_.Exception.Message -notlike '*no rollout found*' -or $submitted.Count) { throw }
            $parameters.Remove('threadId')
            $thread=Invoke-CodexRequest $server 'thread/start' $parameters
        }
    } else { $thread=Invoke-CodexRequest $server 'thread/start' $parameters }
    $state.threadId=$thread.thread.id; $state.model=$thread.model; $state.provider=$thread.modelProvider
    Save-State
    $phase='ready'; Set-Status; Log-Event 'ready'
    Remove-Item -LiteralPath (Join-Path $root 'last-error.txt') -ErrorAction SilentlyContinue
    while(-not (Test-Path -LiteralPath $stopPath)) {
        if ($server.Process.HasExited) { throw 'Codex app-server exited.' }
        $message=Read-CodexMessage $server -TimeoutMilliseconds 500
        if($message) {
            if($message.ContainsKey('id') -and $message.ContainsKey('method')) { Handle-Request $message }
            elseif($message.method -eq 'item/started') {
                $items[$message.params.item.id]=$message.params.item
                Log-Event "item-started:$($message.params.item.type)"
            }
            elseif($message.method -eq 'item/completed') {
                $item=$message.params.item
                $items[$item.id]=$item
                if($active -and $item.type -eq 'agentMessage' -and $item.text) {
                    $active.output += @($item.text)
                    Save-State
                }
                if($active -and $item.type -eq 'commandExecution') {
                    if(-not $active.commandResults) { $active.commandResults=@() }
                    $active.commandResults += @{status=$item.status;exitCode=$item.exitCode}
                    Save-State
                }
            }
            elseif($message.method -eq 'serverRequest/resolved') {
                foreach($key in @($pending.Keys)) {
                    if($pending[$key].request.id -eq $message.params.requestId) { $pending.Remove($key) }
                }
            }
            elseif($message.method -eq 'turn/completed' -and $active -and $message.params.turn.id -eq $active.turnId) {
                $active.status='sending'; Save-State
                $text=$active.output -join "`n`n"
                if(-not $text) { $text="Request finished with status: $($message.params.turn.status)." }
                if($message.params.turn.status -eq 'failed') { $text += "`nCodex reported a failure. No automatic retry was made." }
                Send-Telegram $text
                $active.status='done'; Save-State
                foreach($key in @($pending.Keys)) {
                    if($pending[$key].request.params.turnId -eq $active.turnId) { $pending.Remove($key) }
                }
                $active=$null; $items=@{}; $phase='ready'; Log-Event 'turn-finished'
            }
        }
        foreach($key in @($pending.Keys)) {
            if([DateTime]::UtcNow -ge $pending[$key].expires) {
                Deny-Request $pending[$key].request; $pending.Remove($key)
                Send-Telegram 'The unanswered approval or question expired. The requested permission was not granted.'
            }
        }
        $pollNow=[DateTimeOffset]::UtcNow
        if($pollNow -ge (Get-ScheduledPoll -Now $pollNow)) {
            $lastPoll=[DateTimeOffset]::UtcNow
            $state.lastPollAttempt=$lastPoll.ToString('o')
            Save-State
            try {
                $incoming = @(ConvertFrom-Json -InputObject (Invoke-Telegram @('bridge-peek')) -AsHashtable)
                $ack=@()
                $receivedNew=$false
                foreach($entry in $incoming) {
                    if(-not $entry -or $entry.thread_id -ne $config.topicId) { continue }
                    $existing=@($state.messages | Where-Object { $_.update_id -eq $entry.update_id })
                    if(-not $existing.Count) {
                        $state.messages += @{update_id=$entry.update_id;text=$entry.text;status='queued';turnId=$null;output=@()}
                        $receivedNew=$true
                    }
                    $ack += $entry.update_id
                }
                Update-Backoff $receivedNew
                Save-State
                if($ack.Count) {
                    Save-State
                    $null=Invoke-Telegram @('bridge-ack','--ids',($ack | ConvertTo-Json -AsArray -Compress))
                }
                Log-Event "telegram-poll-completed:new=$receivedNew"
                Remove-Item -LiteralPath (Join-Path $root 'last-poll-error.txt') -ErrorAction SilentlyContinue
            } catch {
                [IO.File]::WriteAllText((Join-Path $root 'last-poll-error.txt'), $_.Exception.Message)
                Update-Backoff $false
                Save-State
                Log-Event 'telegram-poll-failed'
            }
        }
            foreach($entry in @($state.messages | Where-Object status -eq 'queued')) {
                if($entry.text.StartsWith('/')) {
                    $entry.status='running'; Save-State
                    $null=Handle-Control $entry.text
                    $entry.status='done'; Save-State
                }
            }
            if(-not $active) {
                $active=$state.messages | Where-Object status -eq 'queued' | Select-Object -First 1
                if($active) {
                    $active.status='running'; Save-State
                    $turn=Invoke-CodexRequest $server 'turn/start' @{
                        threadId=$state.threadId;input=@(@{type='text';text=$active.text})
                        clientUserMessageId="telegram-$($config.topicId)-$($active.update_id)"
                    }
                    $active.turnId=$turn.turn.id; Save-State
                    $phase='working'; Log-Event 'turn-started'
                }
            }
        if(([DateTime]::UtcNow-$lastStatus).TotalSeconds -ge 5) { Set-Status; $lastStatus=[DateTime]::UtcNow }
    }
    $phase='stopped'
} catch {
    $phase='failed'
    # Error details may contain connector output; keep diagnostics private to the user.
    Log-Event "bridge-failed:$($_.Exception.GetType().Name)"
    [IO.File]::WriteAllText((Join-Path $root 'last-error.txt'), $_.Exception.Message)
} finally {
    Stop-CodexServer $server
    if($state) {
        if($active -and $active.status -in @('running','sending')) { $active.status='uncertain'; Save-State }
        Set-Status
    }
    if($lock) { $lock.Dispose() }
}
