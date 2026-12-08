param(
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Get-AntigravityConfigHome {
    if (-not [string]::IsNullOrWhiteSpace($env:ANTIGRAVITY_CONFIG_HOME)) {
        return $env:ANTIGRAVITY_CONFIG_HOME
    }

    return (Join-Path $HOME ".gemini\config")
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

function New-AgyHookSpec {
    param(
        [Parameter(Mandatory = $true)]
        [string]$HookScript
    )

    $escapedHookScript = $HookScript.Replace("'", "''")
    $command = 'powershell -NoProfile -ExecutionPolicy Bypass -Command "[Console]::In.ReadToEnd() | & ''{0}''"' -f $escapedHookScript

    [ordered]@{
        SessionStart = @(
            [ordered]@{
                type    = "command"
                command = $command
                timeout = 10
            }
        )
    }
}

function Test-AgyHookMatches {
    param(
        $HookSpec,
        [Parameter(Mandatory = $true)]
        [string]$HookScript
    )

    if ($null -eq $HookSpec -or $null -eq $HookSpec["SessionStart"]) {
        return $false
    }

    foreach ($handler in @($HookSpec["SessionStart"])) {
        if ($null -ne $handler -and $null -ne $handler["command"]) {
            $cmd = [string]$handler["command"]
            if ($cmd.Contains($HookScript) -and $cmd.Contains("[Console]::In.ReadToEnd()")) {
                return $true
            }
        }
    }

    return $false
}

$configHome = Get-AntigravityConfigHome
$skillRoot = Split-Path -Parent $PSScriptRoot
$sourceHookScript = Join-Path $skillRoot "scripts\hooks\agy_session_start.ps1"
$installedHooksDir = Join-Path $configHome "hooks"
$installedHookScript = Join-Path $installedHooksDir "sdlc_agy_session_start.ps1"
$hooksJsonPath = Join-Path $configHome "hooks.json"
$hookKey = "sdlc-session-start"

if (-not (Test-Path -LiteralPath $sourceHookScript)) {
    throw "Hook script not found: $sourceHookScript"
}

if (-not (Test-Path -LiteralPath $configHome)) {
    if ($DryRun) {
        Write-Host "[dry-run] Would create Antigravity config home: $configHome"
    }
    else {
        New-Item -ItemType Directory -Path $configHome -Force | Out-Null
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

if (Test-Path -LiteralPath $hooksJsonPath) {
    $raw = Get-Content -LiteralPath $hooksJsonPath -Raw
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

$existingSpec = if ($config.Contains($hookKey)) { $config[$hookKey] } else { $null }
$hasExpected = Test-AgyHookMatches -HookSpec $existingSpec -HookScript $installedHookScript
$configChanged = $true

if ($hasExpected -and -not $Force) {
    # Keep valid hooks.json entry, while still refreshing the installed script.
    $configChanged = $false
}
else {
    $config[$hookKey] = New-AgyHookSpec -HookScript $installedHookScript
}

$json = $config | ConvertTo-Json -Depth 20

if ($DryRun) {
    Write-Host "[dry-run] Would refresh hook script: $sourceHookScript -> $installedHookScript"
    if ($configChanged) {
        Write-Host "[dry-run] Would update: $hooksJsonPath"
        Write-Host $json
    }
    else {
        Write-Host "[dry-run] hooks.json already contains the expected Antigravity SessionStart entry."
    }
    exit 0
}

Copy-Item -LiteralPath $sourceHookScript -Destination $installedHookScript -Force

if ($configChanged) {
    if (Test-Path -LiteralPath $hooksJsonPath) {
        $timestamp = Get-Date -Format "yyyyMMddHHmmss"
        $backupPath = "$hooksJsonPath.bak.$timestamp"
        Copy-Item -LiteralPath $hooksJsonPath -Destination $backupPath
        Write-Host "Backup written: $backupPath"
    }

    [System.IO.File]::WriteAllText($hooksJsonPath, $json, [System.Text.UTF8Encoding]::new($false))
}

Write-Host "SDLC Antigravity SessionStart hook installed."
Write-Host "hooks.json: $hooksJsonPath"
Write-Host "source hook script: $sourceHookScript"
Write-Host "installed hook script: $installedHookScript"
if (-not $configChanged) {
    Write-Host "Existing hooks.json entry preserved; installed hook script was refreshed."
}
Write-Host "Start a new Antigravity session to load the hook. Verify with /hooks."
