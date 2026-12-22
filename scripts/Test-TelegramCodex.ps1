<#
.SYNOPSIS
Offline regression checks for the Telegram service schedule and routing.
.DESCRIPTION
Agent summary: No authentication or live requests. Checks Pacific schedule
boundaries and DST, PowerShell syntax, and cross-chat Telegram update filtering.
Outputs pass/fail; does not modify production service state.
#>
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/TelegramSchedule.psm1" -Force
function Assert-Due($Now,$Last,$Expected) {
    $args=@{Now=[DateTimeOffset]::Parse($Now)}
    if($Last) { $args.LastAttempt=[DateTimeOffset]::Parse($Last) }
    $actual=Get-NextTelegramPoll @args
    if($actual -ne [DateTimeOffset]::Parse($Expected)) { throw "$Now expected $Expected; got $actual" }
}
Assert-Due '2026-12-22T00:00:00-08:00' $null '2026-12-22T06:00:00-08:00'
Assert-Due '2026-12-22T05:59:59-08:00' $null '2026-12-22T06:00:00-08:00'
Assert-Due '2026-12-22T06:00:00-08:00' $null '2026-12-22T06:00:00-08:00'
Assert-Due '2026-12-22T16:59:50-08:00' '2026-12-22T16:59:45-08:00' '2026-12-22T17:00:00-08:00'
Assert-Due '2026-12-22T17:00:00-08:00' '2026-12-22T16:59:45-08:00' '2026-12-22T17:59:45-08:00'
Assert-Due '2026-12-22T20:30:00-08:00' '2026-12-22T20:00:00-08:00' '2026-12-22T21:00:00-08:00'
Assert-Due '2026-12-22T23:59:59-08:00' '2026-12-22T23:30:00-08:00' '2026-12-23T06:00:00-08:00'
Assert-Due '2026-12-23T06:00:00-08:00' '2026-12-22T23:30:00-08:00' '2026-12-23T06:00:00-08:00'
Assert-Due '2027-03-14T01:30:00-08:00' $null '2027-03-14T06:00:00-07:00'
Assert-Due '2027-11-07T01:30:00-07:00' $null '2027-11-07T06:00:00-08:00'
Assert-Due '2027-06-01T17:30:00-07:00' '2027-06-01T17:00:00-07:00' '2027-06-01T18:00:00-07:00'
$evening=[DateTimeOffset]::Parse('2026-12-22T20:00:00-08:00')
$delay=Get-TelegramBackoff -ReceivedMessage $true -Now $evening
foreach($expected in @(5,10,20,40,80,160,320,640,1280,2560,3600,3600)) {
    if($delay -ne $expected) { throw "Binary backoff expected $expected; got $delay" }
    $delay=Get-TelegramBackoff -PreviousSeconds $delay -Now $evening
}
if((Get-TelegramBackoff -PreviousSeconds 3600 -ReceivedMessage $true -Now $evening) -ne 5) { throw 'New message did not reset the backoff.' }
$activeNight=Get-NextTelegramPoll -Now ([DateTimeOffset]::Parse('2026-12-23T00:00:00-08:00')) -LastAttempt ([DateTimeOffset]::Parse('2026-12-22T23:59:59-08:00')) -IntervalSeconds 5
if($activeNight -ne [DateTimeOffset]::Parse('2026-12-23T06:00:00-08:00')) { throw 'Activity bypassed quiet hours.' }
$day=Get-TelegramBackoff -PreviousSeconds 10 -Now ([DateTimeOffset]::Parse('2026-12-22T12:00:00-08:00'))
if($day -ne 15) { throw 'Daytime backoff exceeded the 15-second cap.' }
foreach($case in @(
    @{base=5;now=$evening;low=5;high=6},
    @{base=10;now=$evening;low=8;high=12},
    @{base=40;now=$evening;low=32;high=48},
    @{base=3200;now=$evening;low=2560;high=3600},
    @{base=14;now=[DateTimeOffset]::Parse('2026-12-22T12:00:00-08:00');low=12;high=15}
)) {
    $low=Get-TelegramJitter -BaseSeconds $case.base -Now $case.now -RandomFraction 0
    $high=Get-TelegramJitter -BaseSeconds $case.base -Now $case.now -RandomFraction 1
    if($low -ne $case.low -or $high -ne $case.high) { throw 'Jitter bounds are incorrect.' }
    foreach($sample in 1..20) {
        $actual=Get-TelegramJitter -BaseSeconds $case.base -Now $case.now
        if($actual -lt $case.low -or $actual -gt $case.high) { throw 'Random delay escaped its bounds.' }
    }
}
$bridgeTokens=$null; $bridgeErrors=$null
$bridgeAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'TelegramCodex.ps1'),[ref]$bridgeTokens,[ref]$bridgeErrors)
foreach($definition in $bridgeAst.FindAll({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -in @('Handle-Control','Deny-Request','Get-ScheduledPoll','Update-Backoff')
},$false)) { Invoke-Expression $definition.Extent.Text }
$replies=[Collections.Generic.List[object]]::new()
function Send-Telegram([string]$Text) {}
function Reply-Request($Request,$Result) { $replies.Add(@{id=$Request.id;result=$Result}) }
$pending=@{
    '012345abcdef'=@{request=@{id=7;method='item/commandExecution/requestApproval'};expires=[DateTime]::UtcNow.AddHours(2)}
}
$null=Handle-Control '/approve ffffffffffff'
if($replies.Count) { throw 'Unknown approval code granted an action.' }
$null=Handle-Control '/approve 012345abcdef'
if($replies.Count -ne 1 -or $replies[0].result.decision -ne 'accept') { throw 'Exact approval did not grant exactly once.' }
$null=Handle-Control '/approve 012345abcdef'
if($replies.Count -ne 1) { throw 'Approval code was replayed.' }
$pending['111111abcdef']=@{request=@{id=8;method='item/permissions/requestApproval'};expires=[DateTime]::UtcNow.AddMinutes(-1)}
$null=Handle-Control '/approve 111111abcdef'
if($replies.Count -ne 2 -or $replies[1].result.permissions.Count) { throw 'Expired permission request was granted.' }
$state=@{pollIntervalSeconds=15;pollBurstActive=$false}
$lastPoll=[DateTimeOffset]::Parse('2026-12-22T16:59:45-08:00')
$idleEvening=Get-ScheduledPoll -Now ([DateTimeOffset]::Parse('2026-12-22T17:00:00-08:00'))
if($idleEvening -ne [DateTimeOffset]::Parse('2026-12-22T17:59:45-08:00')) { throw 'Daytime idle polling leaked across the evening boundary.' }
$state.pollBurstActive=$true; $state.pollIntervalSeconds=5
$activeEvening=Get-ScheduledPoll -Now ([DateTimeOffset]::Parse('2026-12-22T17:00:00-08:00'))
if($activeEvening -ne [DateTimeOffset]::Parse('2026-12-22T17:00:00-08:00')) { throw 'Active conversation did not retain its fast poll.' }
$lastPoll=$evening
$state=@{pollIntervalSeconds=10;pollDelaySeconds=12;pollBurstActive=$true}
Update-Backoff $false
if($state.pollIntervalSeconds -ne 20 -or $state.pollDelaySeconds -lt 16 -or $state.pollDelaySeconds -gt 24) {
    throw 'Backoff doubled the jittered delay instead of the base.'
}
$due=Get-ScheduledPoll -Now $evening
$state=$state | ConvertTo-Json | ConvertFrom-Json -AsHashtable
foreach($check in 1..20) {
    if((Get-ScheduledPoll -Now $evening) -ne $due) { throw 'Persisted jitter was resampled when checking the deadline.' }
}
Update-Backoff $true
if($state.pollIntervalSeconds -ne 5 -or $state.pollDelaySeconds -lt 5 -or $state.pollDelaySeconds -gt 6) {
    throw 'New message did not reset jittered backoff.'
}
$state.pollIntervalSeconds=2560
Update-Backoff $false
if($state.pollBurstActive -or $state.pollDelaySeconds -ne 3600 -or
   (Get-ScheduledPoll -Now $evening) -ne $evening.AddHours(1)) { throw 'Jitter changed the hourly idle schedule.' }
$state=@{pollIntervalSeconds=10;pollDelaySeconds=12;pollBurstActive=$true}
$lastPoll=[DateTimeOffset]::Parse('2026-12-22T23:59:55-08:00')
if((Get-ScheduledPoll -Now $lastPoll) -ne [DateTimeOffset]::Parse('2026-12-23T06:00:00-08:00')) {
    throw 'Jittered delay bypassed the midnight cutoff.'
}
foreach($file in Get-ChildItem -LiteralPath $PSScriptRoot -File | Where-Object Extension -in '.ps1','.psm1') {
    $parseErrors=$null; $tokens=$null
    $null=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$parseErrors)
    if($parseErrors) { throw "$($file.Name): $($parseErrors.Message -join '; ')" }
}
$env:TG_TEST_HELPER=Join-Path $PSScriptRoot 'tg_ssh.py'
@'
import ast, pathlib, os, tempfile, subprocess, sys, importlib.util
source=ast.parse(pathlib.Path(os.environ["TG_TEST_HELPER"]).read_text())
runner=next(ast.literal_eval(n.value) for n in source.body
            if isinstance(n, ast.Assign) and any(isinstance(t,ast.Name) and t.id=="REMOTE_RUNNER" for t in n.targets))
tree=ast.parse(runner)
fn=next(n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name=="scoped_updates")
received=[]; offsets=[]
def original(cfg, updates, offset):
    received.extend(updates)
    return offset
scope={"original_process_updates":original,"namespace":{"write_offset":offsets.append}}
exec(compile(ast.Module(body=[fn],type_ignores=[]),"<routing-test>","exec"),scope)
updates=[
 {"update_id":10,"message":{"chat":{"id":-1001},"text":"valid"}},
 {"update_id":11,"message":{"chat":{"id":-9999},"text":"wrong group"}},
 {"update_id":12,"callback_query":{"message":{"chat":{"id":-1001}}}},
 {"update_id":13,"callback_query":{"message":{"chat":{"id":-9999}}}},
 {"update_id":14,"callback_query":{}}
]
result=scope["scoped_updates"]({"target_chat_id":-1001},updates,10)
assert [u["update_id"] for u in received]==[10,12]
assert result==15 and offsets==[15]
print("Telegram cross-chat filtering: passed")
if os.name=="nt":
    module_path=pathlib.Path(os.environ["TG_TEST_HELPER"]).parent.parent/"bin"/"tg_windows_lock.py"
    spec=importlib.util.spec_from_file_location("tg_lock",module_path)
    lock=importlib.util.module_from_spec(spec); spec.loader.exec_module(lock)
    child="""
import importlib.util,sys
s=importlib.util.spec_from_file_location('lock',sys.argv[1])
m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
with open(sys.argv[2],'a+') as f:
 try: m.flock(f,m.LOCK_EX|m.LOCK_NB)
 except BlockingIOError: sys.exit(3)
 m.flock(f,m.LOCK_UN)
"""
    with tempfile.TemporaryDirectory() as d:
        target=pathlib.Path(d)/"lock.txt"
        target.write_text("existing-data")
        with target.open("a+") as f:
            f.seek(5); position=f.tell()
            lock.flock(f,lock.LOCK_EX)
            assert f.tell()==position
            assert subprocess.run([sys.executable,"-c",child,str(module_path),str(target)]).returncode==3
            lock.flock(f,lock.LOCK_UN)
            assert f.tell()==position
        assert subprocess.run([sys.executable,"-c",child,str(module_path),str(target)]).returncode==0
        assert target.read_text()=="existing-data"
    print("Windows cross-process locking and file-position preservation: passed")
'@ | python -
if($LASTEXITCODE -ne 0) { throw 'Telegram routing regression failed.' }
'Pacific schedule, jittered binary backoff and persistence, quiet-hour precedence, approval expiry/replay protection, and PowerShell syntax: passed'
