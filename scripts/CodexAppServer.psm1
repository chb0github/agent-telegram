# Agent summary: JSON-RPC stdio client for the installed authenticated Codex launcher.
# Inputs: launcher, working directory, optional thread ID. Outputs: protocol objects.
# Auth: inherited user vault/CLI environment. Starts a child process; no network listener.
# Never logs protocol payloads or credentials. Call Stop-CodexServer to terminate its tree.
function Start-CodexServer {
    param([string]$Launcher, [string]$WorkingDirectory)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = (Get-Command pwsh -ErrorAction Stop).Source
    foreach ($arg in @('-NoLogo','-NoProfile','-NonInteractive','-File',$Launcher,'app-server','--listen','stdio://')) {
        $info.ArgumentList.Add($arg)
    }
    $info.WorkingDirectory = $WorkingDirectory
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $p = [Diagnostics.Process]::Start($info)
    $p.StandardInput.AutoFlush = $true
    return @{
        Process = $p
        Read = $p.StandardOutput.ReadLineAsync()
        Errors = $p.StandardError.ReadToEndAsync()
        NextId = 0
        Pending = [Collections.Generic.Queue[object]]::new()
    }
}
function Send-CodexMessage {
    param($Server, $Message)
    $Server.Process.StandardInput.WriteLine(($Message | ConvertTo-Json -Depth 60 -Compress))
}
function Send-CodexRequest {
    param($Server, [string]$Method, $Parameters)
    $Server.NextId++
    $id = $Server.NextId
    Send-CodexMessage $Server @{id=$id; method=$Method; params=$Parameters}
    return $id
}
function Read-CodexMessage {
    param($Server, [int]$TimeoutMilliseconds = 1000, [switch]$WireOnly)
    if (-not $WireOnly -and $Server.Pending.Count) { return $Server.Pending.Dequeue() }
    if (-not $Server.Read.Wait($TimeoutMilliseconds)) { return $null }
    $line = $Server.Read.GetAwaiter().GetResult()
    if ($null -eq $line) { throw 'Codex app-server closed its output.' }
    $Server.Read = $Server.Process.StandardOutput.ReadLineAsync()
    return ConvertFrom-Json -InputObject $line -AsHashtable -Depth 60
}
function Invoke-CodexRequest {
    param($Server, [string]$Method, $Parameters, [int]$TimeoutSeconds = 90)
    $id = Send-CodexRequest $Server $Method $Parameters
    $until = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $until) {
        $message = Read-CodexMessage $Server -WireOnly
        if ($null -eq $message) { continue }
        if ($message.ContainsKey('id') -and -not $message.ContainsKey('method') -and $message.id -eq $id) {
            if ($message.error) { throw "Codex $Method failed: $($message.error.message)" }
            return $message.result
        }
        $Server.Pending.Enqueue($message)
    }
    throw "Codex $Method timed out; its outcome is unknown."
}
function Initialize-CodexServer {
    param($Server)
    $result = Invoke-CodexRequest $Server 'initialize' @{
        clientInfo = @{name='ensco_telegram_bridge'; title='IST Telegram assistant'; version='0.1.0'}
        capabilities = @{experimentalApi=$true}
    }
    Send-CodexMessage $Server @{method='initialized'; params=@{}}
    return $result
}
function Stop-CodexServer {
    param($Server)
    if ($Server -and -not $Server.Process.HasExited) {
        $Server.Process.Kill($true)
        $Server.Process.WaitForExit(10000) | Out-Null
    }
}
Export-ModuleMember -Function *-Codex*
