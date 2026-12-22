# Agent summary: Pure Pacific-time polling schedule. Inputs: UTC now/last attempt.
# Output: next permitted UTC poll time and randomized burst delays. No auth or I/O.
# Rules: no polling midnight–06:00; idle caps 3600s evening / 15s daytime.
# A message resets to 5s; empty polls double the interval up to the idle cap.
function Get-NextTelegramPoll {
    param(
        [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow,
        [Nullable[DateTimeOffset]]$LastAttempt = $null,
        [Nullable[int]]$IntervalSeconds = $null
    )
    $zone = [TimeZoneInfo]::FindSystemTimeZoneById('Pacific Standard Time')
    $local = [TimeZoneInfo]::ConvertTime($Now,$zone)
    if ($local.Hour -lt 6) {
        $six = [DateTime]::SpecifyKind($local.Date.AddHours(6),[DateTimeKind]::Unspecified)
        return [DateTimeOffset]::new([TimeZoneInfo]::ConvertTimeToUtc($six,$zone))
    }
    if ($null -eq $LastAttempt) { return $Now }
    $seconds = if ($local.Hour -ge 17) { 3600 } else { 15 }
    if($null -ne $IntervalSeconds) { $seconds=[Math]::Min($seconds,[Math]::Max(5,$IntervalSeconds)) }
    $due = $LastAttempt.AddSeconds($seconds)
    if ($due -lt $Now) { $due=$Now }
    $localDue = [TimeZoneInfo]::ConvertTime($due,$zone)
    if ($localDue.Hour -lt 6) {
        $six = [DateTime]::SpecifyKind($localDue.Date.AddHours(6),[DateTimeKind]::Unspecified)
        return [DateTimeOffset]::new([TimeZoneInfo]::ConvertTimeToUtc($six,$zone))
    }
    return $due
}
function Get-TelegramBackoff {
    param([int]$PreviousSeconds=3600,[bool]$ReceivedMessage=$false,[DateTimeOffset]$Now=[DateTimeOffset]::UtcNow)
    if($ReceivedMessage) { return 5 }
    $zone=[TimeZoneInfo]::FindSystemTimeZoneById('Pacific Standard Time')
    $hour=[TimeZoneInfo]::ConvertTime($Now,$zone).Hour
    $cap=if($hour -ge 17 -or $hour -lt 6) { 3600 } else { 15 }
    return [int][Math]::Min($cap, [Math]::Max(5,$PreviousSeconds)*2)
}
function Get-TelegramJitter {
    param(
        [ValidateRange(5,3600)][int]$BaseSeconds,
        [DateTimeOffset]$Now=[DateTimeOffset]::UtcNow,
        [ValidateRange(0,1)][double]$RandomFraction=(Get-Random -Minimum 0.0 -Maximum 1.0)
    )
    $zone=[TimeZoneInfo]::FindSystemTimeZoneById('Pacific Standard Time')
    $hour=[TimeZoneInfo]::ConvertTime($Now,$zone).Hour
    $cap=if($hour -ge 17 -or $hour -lt 6) { 3600 } else { 15 }
    $minimum=[Math]::Min($cap,[Math]::Max(5,[Math]::Ceiling($BaseSeconds*0.8)))
    $maximum=[Math]::Min($cap,[Math]::Floor($BaseSeconds*1.2))
    return [int][Math]::Round($minimum+($maximum-$minimum)*$RandomFraction)
}
Export-ModuleMember -Function Get-NextTelegramPoll,Get-TelegramBackoff,Get-TelegramJitter
