param(
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Get-ClaudeHome {
    if (-not [string]::IsNullOrWhiteSpace($env:CLAUDE_HOME)) {
        return $env:CLAUDE_HOME
    }

    return (Join-Path $HOME ".claude")
}

function ConvertTo-Hashtable {
    param(
        [Parameter(Mandatory = $true)]
        $Value
    )

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string] -and $Value -isnot [System.Collections.IDictionary]) {
        $items = @()
        foreach ($item in $Value) {
            $items += ConvertTo-Hashtable $item
        }
        return ,$items
    }

    if ($Value -is [pscustomobject]) {
        $table = [ordered]@{}
        foreach ($property in $Value.PSObject.Properties) {
            $table[$property.Name] = ConvertTo-Hashtable $property.Value
        }
        return $table
    }

    return $Value
}

function New-ClaudeHookEntry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$HookScript
    )

    $escapedHookScript = $HookScript.Replace("'", "''")
    $command = 'powershell -NoProfile -ExecutionPolicy Bypass -Command "[Console]::In.ReadToEnd() | & ''{0}''"' -f $escapedHookScript

    [ordered]@{
        hooks = @(
            [ordered]@{
                type          = "command"
                command       = $command
                timeout       = 10
                statusMessage = "Loading SDLC SessionStart context"
            }
        )
    }
}

function Test-EntryMatchesHook {
    param(
        $Entry,
        [Parameter(Mandatory = $true)]
        [string]$HookScript
    )

    if ($null -eq $Entry -or $null -eq $Entry["hooks"]) {
        return $false
    }

    foreach ($hook in @($Entry["hooks"])) {
        if ($null -ne $hook -and $null -ne $hook["command"]) {
            $cmd = [string]$hook["command"]
            if ($cmd.Contains($HookScript) -and $cmd.Contains("[Console]::In.ReadToEnd()")) {
                return $true
            }
        }
    }

    return $false
}

function Test-EntryIsSdlcHook {
    param($Entry)

    if ($null -eq $Entry -or $null -eq $Entry["hooks"]) {
        return $false
    }

    foreach ($hook in @($Entry["hooks"])) {
        if ($null -eq $hook) { continue }
        if ($hook["statusMessage"] -eq "Loading SDLC SessionStart context") {
            return $true
        }
        if ($null -ne $hook["command"]) {
            $cmd = [string]$hook["command"]
            if ($cmd.Contains("sdlc_cc_session_start.ps1") -or $cmd.Contains("cc_session_start.ps1")) {
                return $true
            }
        }
    }

    return $false
}

$claudeHome = Get-ClaudeHome
$skillRoot = Split-Path -Parent $PSScriptRoot
$sourceHookScript = Join-Path $skillRoot "scripts\hooks\cc_session_start.ps1"
$installedHooksDir = Join-Path $claudeHome "hooks"
$installedHookScript = Join-Path $installedHooksDir "sdlc_cc_session_start.ps1"
$settingsJsonPath = Join-Path $claudeHome "settings.json"

if (-not (Test-Path -LiteralPath $sourceHookScript)) {
    throw "Hook script not found: $sourceHookScript"
}

if (-not (Test-Path -LiteralPath $claudeHome)) {
    if ($DryRun) {
        Write-Host "[dry-run] Would create Claude home: $claudeHome"
    }
    else {
        New-Item -ItemType Directory -Path $claudeHome -Force | Out-Null
    }
}

if (-not (Test-Path -LiteralPath $installedHooksDir)) {
    if ($DryRun) {
        Write-Host "[dry-run] Would create hooks directory: $installedHooksDir"
    }
    else {
        New-Item -ItemType Directory -Path $installedHooksDir -Force | Out-Null
    }
}

if (Test-Path -LiteralPath $settingsJsonPath) {
    $raw = Get-Content -LiteralPath $settingsJsonPath -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $config = [ordered]@{}
    }
    else {
        $config = ConvertTo-Hashtable ($raw | ConvertFrom-Json)
    }
}
else {
    $config = [ordered]@{}
}

if ($null -eq $config["hooks"]) {
    $config["hooks"] = [ordered]@{}
}
if ($null -eq $config["hooks"]["SessionStart"]) {
    $config["hooks"]["SessionStart"] = @()
}

$existingEntries = @($config["hooks"]["SessionStart"])
$hasExpected = $false
$hasLegacySdlc = $false
foreach ($entry in $existingEntries) {
    if (Test-EntryMatchesHook -Entry $entry -HookScript $installedHookScript) {
        $hasExpected = $true
    }
    elseif (Test-EntryIsSdlcHook -Entry $entry) {
        $hasLegacySdlc = $true
    }
}

$configChanged = $true
if ($hasExpected -and -not $Force -and -not $hasLegacySdlc) {
    $configChanged = $false
}
else {
    $keptEntries = @()
    foreach ($entry in $existingEntries) {
        if (-not (Test-EntryIsSdlcHook -Entry $entry)) {
            $keptEntries += $entry
        }
    }
    $config["hooks"]["SessionStart"] = @($keptEntries) + @(New-ClaudeHookEntry -HookScript $installedHookScript)
}

$json = $config | ConvertTo-Json -Depth 20

if ($DryRun) {
    Write-Host "[dry-run] Would refresh hook script: $sourceHookScript -> $installedHookScript"
    if ($configChanged) {
        Write-Host "[dry-run] Would update hooks.SessionStart in: $settingsJsonPath (other keys such as env are preserved and redacted from dry-run output)"
        Write-Host ($config["hooks"] | ConvertTo-Json -Depth 20)
    }
    else {
        Write-Host "[dry-run] settings.json already contains the expected Claude SessionStart entry."
    }
    exit 0
}

Copy-Item -LiteralPath $sourceHookScript -Destination $installedHookScript -Force

if ($configChanged) {
    if (Test-Path -LiteralPath $settingsJsonPath) {
        $timestamp = Get-Date -Format "yyyyMMddHHmmss"
        $backupPath = "$settingsJsonPath.bak.$timestamp"
        Copy-Item -LiteralPath $settingsJsonPath -Destination $backupPath
        Write-Host "Backup written: $backupPath"
    }

    [System.IO.File]::WriteAllText($settingsJsonPath, $json, [System.Text.UTF8Encoding]::new($false))
}

Write-Host "SDLC Claude Code SessionStart hook installed."
Write-Host "settings.json: $settingsJsonPath"
Write-Host "source hook script: $sourceHookScript"
Write-Host "installed hook script: $installedHookScript"
if (-not $configChanged) {
    Write-Host "Existing settings.json entry preserved; installed hook script was refreshed."
}
Write-Host "Restart Claude Code or start a new session to load the hook."
