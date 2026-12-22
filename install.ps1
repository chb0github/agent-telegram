$ErrorActionPreference = "Stop"

$RepoDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BinDir = Join-Path $env:USERPROFILE ".local\bin"
New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

# Create tg.cmd wrapper
$TgCmd = Join-Path $BinDir "tg.cmd"
$TgScript = Join-Path $RepoDir "bin\tg"
@"
@echo off
python "$TgScript" %*
"@ | Set-Content -Path $TgCmd -Encoding ASCII
Write-Host "Installed $TgCmd -> $TgScript"

# Add ~/.local/bin to User PATH if missing
$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not ($UserPath -split ";" | Where-Object { $_ -eq $BinDir })) {
    $NewPath = if ($UserPath) { "$UserPath;$BinDir" } else { $BinDir }
    [Environment]::SetEnvironmentVariable("Path", $NewPath, "User")
    $env:Path = "$env:Path;$BinDir"
    Write-Host "Added $BinDir to User PATH (restart terminal if needed)"
}

# Install skill into any existing agent skill directories
$SkillDirs = @(
    (Join-Path $env:USERPROFILE ".gemini\antigravity-cli\skills"),
    (Join-Path $env:USERPROFILE ".claude\skills"),
    (Join-Path $env:USERPROFILE ".codex\skills")
)
foreach ($Dir in $SkillDirs) {
    if (Test-Path $Dir) {
        $Target = Join-Path $Dir "telegram"
        if (Test-Path $Target) {
            Remove-Item -Recurse -Force $Target
        }
        Copy-Item -Recurse -Force $RepoDir $Target
        Write-Host "Installed skill -> $Target"
    }
}

Write-Host ""
Write-Host "Done! Next steps:"
Write-Host "  1. Ensure %USERPROFILE%\_netrc (or ~/.netrc) has 'machine api.telegram.org' credentials."
Write-Host "  2. Ensure %USERPROFILE%\.config\tg\config.json has group_chat_id and allowed_user_id."
Write-Host "  3. Test with: tg notify --session test-01 --title `"Test`" `"Hello from Windows!`""
