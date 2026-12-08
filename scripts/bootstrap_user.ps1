param(
    [ValidateSet("all", "agy", "codex", "claude", "grok")]
    [string[]]$Agent = @("all"),
    [string]$UserHome = $HOME,
    [switch]$DryRun,
    [switch]$Force,
    [switch]$SkipHooks,
    [switch]$SkipSkills
)

$ErrorActionPreference = "Stop"
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Get-Sha256Hex {
    param([Parameter(Mandatory = $true)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace("-", "").ToLowerInvariant())
    }
    finally {
        $sha.Dispose()
    }
}

function ConvertTo-Hashtable {
    param([Parameter(Mandatory = $true)]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string] -and $Value -isnot [System.Collections.IDictionary]) {
        $items = @()
        foreach ($item in $Value) { $items += ConvertTo-Hashtable $item }
        return ,$items
    }
    if ($Value -is [pscustomobject]) {
        $table = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) { $table[$p.Name] = ConvertTo-Hashtable $p.Value }
        return $table
    }
    return $Value
}

function Backup-IfExists {
    param([string]$Path, [switch]$DryRun)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $ts = Get-Date -Format "yyyyMMddHHmmss"
    $bak = "$Path.bak.$ts"
    if ($DryRun) {
        Write-Host "[dry-run] BACKUP $Path -> $bak"
    }
    else {
        Copy-Item -LiteralPath $Path -Destination $bak -Force
        Write-Host "Backup written: $bak"
    }
}

function Test-IsIgnoredSkillFile {
    param([string]$SkillName, [string]$RelPosix)
    if ($RelPosix -match '(^|/)(\.git|__pycache__|\.cache|node_modules|\.venv|venv)(/|$)') { return $true }
    $fileName = ($RelPosix -split '/')[-1].ToLowerInvariant()
    if ($fileName -eq ".env" -or $fileName.EndsWith(".pyc")) { return $true }
    if ($SkillName -eq "grok-search" -and $RelPosix -eq "config.json") { return $true }
    if ($SkillName -eq "fast-code" -and $RelPosix.StartsWith("bin/fast-code-")) { return $true }
    return $false
}

function Sync-SkillTreeAdditive {
    param(
        [string]$SourceSkillsRoot,
        [string]$TargetSkillsRoot,
        [switch]$DryRun
    )

    if (-not (Test-Path -LiteralPath $TargetSkillsRoot)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $TargetSkillsRoot" }
        else { New-Item -ItemType Directory -Path $TargetSkillsRoot -Force | Out-Null }
    }

    $copied = 0
    $unchanged = 0
    $skillCount = 0

    foreach ($skillDir in (Get-ChildItem -LiteralPath $SourceSkillsRoot -Directory | Sort-Object Name)) {
        $skillCount++
        $skillSrc = [System.IO.Path]::GetFullPath($skillDir.FullName).TrimEnd('\', '/')
        $skillDst = Join-Path $TargetSkillsRoot $skillDir.Name
        foreach ($file in (Get-ChildItem -LiteralPath $skillSrc -Recurse -File)) {
            $rel = $file.FullName.Substring($skillSrc.Length).TrimStart('\', '/')
            $relPosix = $rel.Replace('\', '/')
            if (Test-IsIgnoredSkillFile -SkillName $skillDir.Name -RelPosix $relPosix) {
                continue
            }
            $destPath = Join-Path $skillDst $rel
            if ((Test-Path -LiteralPath $destPath) -and ((Get-Sha256Hex -Path $file.FullName) -eq (Get-Sha256Hex -Path $destPath))) {
                $unchanged++
                continue
            }
            if ($DryRun) {
                Write-Host "[dry-run] COPY skill $($skillDir.Name)/$relPosix -> $destPath"
            }
            else {
                $parent = Split-Path -Parent $destPath
                if (-not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                Copy-Item -LiteralPath $file.FullName -Destination $destPath -Force
            }
            $copied++
        }
    }

    Write-Host "Skills synced to $TargetSkillsRoot (skills=$skillCount, copied=$copied, unchanged=$unchanged; local secrets/caches/binaries preserved)."
}

function Ensure-FileLink {
    param(
        [string]$LinkPath,
        [string]$TargetPath,
        [switch]$DryRun
    )

    $resolvedTarget = [System.IO.Path]::GetFullPath($TargetPath)
    $parent = Split-Path -Parent $LinkPath
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $parent" }
        else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }

    if (Test-Path -LiteralPath $LinkPath) {
        $item = Get-Item -LiteralPath $LinkPath -Force
        if ($item.LinkType -in @("SymbolicLink", "HardLink")) {
            $currentTargets = @($item.Target)
            $matches = $false
            foreach ($t in $currentTargets) {
                if ([string]::IsNullOrWhiteSpace([string]$t)) { continue }
                $cand = if ([System.IO.Path]::IsPathRooted([string]$t)) { [string]$t } else { Join-Path $parent ([string]$t) }
                if ([System.IO.Path]::GetFullPath($cand) -ieq $resolvedTarget) {
                    $matches = $true
                    break
                }
            }
            if ($matches -or ($item.LinkType -eq "HardLink" -and (Get-Sha256Hex -Path $LinkPath) -eq (Get-Sha256Hex -Path $resolvedTarget))) {
                Write-Host "Link up-to-date: $LinkPath -> $resolvedTarget ($($item.LinkType))"
                return
            }
        }
        else {
            Backup-IfExists -Path $LinkPath -DryRun:$DryRun
        }

        if ($DryRun) {
            Write-Host "[dry-run] REPLACE $LinkPath -> symlink($resolvedTarget)"
            return
        }
        Remove-Item -LiteralPath $LinkPath -Force
    }

    if ($DryRun) {
        Write-Host "[dry-run] SYMLINK $LinkPath -> $resolvedTarget"
        return
    }

    try {
        New-Item -ItemType SymbolicLink -Path $LinkPath -Target $resolvedTarget -Force | Out-Null
        Write-Host "Symlink created: $LinkPath -> $resolvedTarget"
    }
    catch {
        Write-Warning "SymbolicLink unavailable ($($_.Exception.Message)); falling back to HardLink."
        New-Item -ItemType HardLink -Path $LinkPath -Target $resolvedTarget -Force | Out-Null
        Write-Host "HardLink created: $LinkPath -> $resolvedTarget"
    }
}

function Ensure-ThinWrapper {
    param(
        [string]$SourceTemplate,
        [string]$TargetPath,
        [string]$RequiredMarker,
        [switch]$DryRun,
        [switch]$Force
    )

    $parent = Split-Path -Parent $TargetPath
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $parent" }
        else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }

    if (Test-Path -LiteralPath $TargetPath) {
        if ((Get-Sha256Hex -Path $SourceTemplate) -eq (Get-Sha256Hex -Path $TargetPath)) {
            Write-Host "Wrapper up-to-date: $TargetPath"
            return
        }
        $existingText = [System.IO.File]::ReadAllText($TargetPath, [System.Text.Encoding]::UTF8)
        if (-not $Force -and $existingText.Contains($RequiredMarker)) {
            Write-Host "Wrapper preserved (already includes '$RequiredMarker'; pass -Force to overwrite): $TargetPath"
            return
        }
        Backup-IfExists -Path $TargetPath -DryRun:$DryRun
    }

    if ($DryRun) {
        Write-Host "[dry-run] WRITE wrapper $SourceTemplate -> $TargetPath"
    }
    else {
        Copy-Item -LiteralPath $SourceTemplate -Destination $TargetPath -Force
        Write-Host "Wrapper written: $TargetPath"
    }
}

function Ensure-AgySkillsJson {
    param(
        [string]$SkillsJsonPath,
        [string]$DesiredEntry = "~/.agents/skills",
        [switch]$DryRun
    )

    $parent = Split-Path -Parent $SkillsJsonPath
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $parent" }
        else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }

    $config = [ordered]@{ entries = @() }
    if (Test-Path -LiteralPath $SkillsJsonPath) {
        $raw = Get-Content -LiteralPath $SkillsJsonPath -Raw
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $config = ConvertTo-Hashtable ($raw | ConvertFrom-Json)
        }
    }
    if ($null -eq $config["entries"]) {
        $config["entries"] = @()
    }

    $exists = $false
    foreach ($entry in @($config["entries"])) {
        if ($null -ne $entry -and [string]$entry["path"] -eq $DesiredEntry) {
            $exists = $true
            break
        }
    }

    if ($exists) {
        Write-Host "Antigravity skills.json already includes '$DesiredEntry': $SkillsJsonPath"
        return
    }

    $config["entries"] = @($config["entries"]) + @([ordered]@{ path = $DesiredEntry })
    $json = $config | ConvertTo-Json -Depth 10

    if (Test-Path -LiteralPath $SkillsJsonPath) {
        Backup-IfExists -Path $SkillsJsonPath -DryRun:$DryRun
    }
    if ($DryRun) {
        Write-Host "[dry-run] UPDATE $SkillsJsonPath with '$DesiredEntry'"
    }
    else {
        [System.IO.File]::WriteAllText($SkillsJsonPath, $json, [System.Text.UTF8Encoding]::new($false))
        Write-Host "Updated Antigravity skills.json: $SkillsJsonPath"
    }
}

function Ensure-ClaudeSkillJunctions {
    param(
        [string]$SharedSkillsRoot,
        [string]$ClaudeSkillsRoot,
        [switch]$DryRun
    )

    if (-not (Test-Path -LiteralPath $SharedSkillsRoot)) {
        if ($DryRun) {
            Write-Host "[dry-run] Would link skills from $SharedSkillsRoot into $ClaudeSkillsRoot"
        }
        return
    }

    if (-not (Test-Path -LiteralPath $ClaudeSkillsRoot)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $ClaudeSkillsRoot" }
        else { New-Item -ItemType Directory -Path $ClaudeSkillsRoot -Force | Out-Null }
    }

    $ts = Get-Date -Format "yyyyMMddHHmmss"
    $backupRoot = Join-Path (Split-Path -Parent $ClaudeSkillsRoot) "skills.bak.$ts"
    $linked = 0
    $unchanged = 0

    foreach ($skillDir in (Get-ChildItem -LiteralPath $SharedSkillsRoot -Directory | Sort-Object Name)) {
        $targetDir = [System.IO.Path]::GetFullPath($skillDir.FullName)
        $linkDir = Join-Path $ClaudeSkillsRoot $skillDir.Name

        if (Test-Path -LiteralPath $linkDir) {
            $item = Get-Item -LiteralPath $linkDir -Force
            if ($item.LinkType -in @("Junction", "SymbolicLink")) {
                $same = $false
                foreach ($t in @($item.Target)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$t) -and ([System.IO.Path]::GetFullPath([string]$t) -ieq $targetDir)) {
                        $same = $true
                        break
                    }
                }
                if ($same) {
                    $unchanged++
                    continue
                }
                if ($DryRun) {
                    Write-Host "[dry-run] RELINK junction $linkDir -> $targetDir"
                    $linked++
                    continue
                }
                [System.IO.Directory]::Delete($linkDir, $false)
            }
            else {
                if ($DryRun) {
                    Write-Host "[dry-run] BACKUP legacy copy $linkDir -> $backupRoot\$($skillDir.Name) and create Junction -> $targetDir"
                    $linked++
                    continue
                }
                if (-not (Test-Path -LiteralPath $backupRoot)) {
                    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
                }
                Move-Item -LiteralPath $linkDir -Destination (Join-Path $backupRoot $skillDir.Name)
            }
        }

        if ($DryRun) {
            Write-Host "[dry-run] JUNCTION $linkDir -> $targetDir"
        }
        else {
            New-Item -ItemType Junction -Path $linkDir -Target $targetDir | Out-Null
        }
        $linked++
    }

    Write-Host "Claude skill junctions ready in $ClaudeSkillsRoot (linked=$linked, unchanged=$unchanged; Claude-only skills untouched)."
}

function Update-GrokConfigToml {
    param(
        [string]$ConfigPath,
        [string]$ExtraRuleDir = "~/.agents",
        [switch]$DryRun
    )

    $parent = Split-Path -Parent $ConfigPath
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $parent" }
        else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }

    $pyCode = @'
import re, sys, pathlib

cfg_path = pathlib.Path(sys.argv[1])
rule_dir = sys.argv[2]
dry_run = sys.argv[3] == "1"

text = cfg_path.read_text(encoding="utf-8") if cfg_path.exists() else ""
original = text

def upsert_key_in_section(src: str, section: str, key: str, value_expr: str, merge_list_item: str = None) -> str:
    lines = src.splitlines(keepends=True)
    header_re = re.compile(r"^\s*\[([^\]]+)\]\s*(?:#.*)?$")
    key_re = re.compile(rf"^\s*{re.escape(key)}\s*=\s*(.*)$")

    sec_start = None
    sec_end = len(lines)
    for i, line in enumerate(lines):
        m = header_re.match(line)
        if m:
            name = m.group(1).strip()
            if name == section:
                sec_start = i
                continue
            elif sec_start is not None:
                sec_end = i
                break

    if sec_start is None:
        prefix = ""
        if src and not src.endswith("\n"):
            prefix = "\n"
        if src.strip():
            prefix += "\n"
        return src + f"{prefix}[{section}]\n{key} = {value_expr}\n"

    for i in range(sec_start + 1, sec_end):
        m = key_re.match(lines[i])
        if m:
            if merge_list_item is not None:
                val = m.group(1)
                if f'"{merge_list_item}"' in val or f"'{merge_list_item}'" in val:
                    return src
                bracket_idx = val.rfind("]")
                if bracket_idx != -1:
                    before = val[:bracket_idx].rstrip()
                    after = val[bracket_idx:]
                    sep = ", " if not before.endswith("[") else ""
                    new_val = f'{before}{sep}"{merge_list_item}"{after}'
                    lines[i] = f"{key} = {new_val}\n"
                    return "".join(lines)
            lines[i] = f"{key} = {value_expr}\n"
            return "".join(lines)

    insert_at = sec_end
    while insert_at > sec_start + 1 and not lines[insert_at - 1].strip():
        insert_at -= 1
    lines.insert(insert_at, f"{key} = {value_expr}\n")
    return "".join(lines)

text = upsert_key_in_section(text, "paths", "extra_rule_dirs", f'["{rule_dir}"]', merge_list_item=rule_dir)
text = upsert_key_in_section(text, "compat.claude", "agents", "false")
text = upsert_key_in_section(text, "compat.claude", "rules", "false")

if text == original:
    print("UNCHANGED")
    sys.exit(0)

if dry_run:
    print("WOULD_UPDATE")
    sys.exit(0)

cfg_path.write_text(text, encoding="utf-8")
print("UPDATED")
'@

    $tmpPy = Join-Path ([System.IO.Path]::GetTempPath()) ("grok-cfg-merge-" + [guid]::NewGuid().ToString("N") + ".py")
    try {
        [System.IO.File]::WriteAllText($tmpPy, $pyCode, [System.Text.UTF8Encoding]::new($false))
        $dryFlag = if ($DryRun) { "1" } else { "0" }
        if (-not $DryRun -and (Test-Path -LiteralPath $ConfigPath)) {
            # Check first with dry_run=1 so we only write a backup when a change is actually needed.
            $probe = (& python $tmpPy $ConfigPath $ExtraRuleDir "1") | Out-String
            if ($probe.Trim() -eq "UNCHANGED") {
                Write-Host "Grok config.toml already up-to-date: $ConfigPath"
                return
            }
            Backup-IfExists -Path $ConfigPath
        }
        $result = (& python $tmpPy $ConfigPath $ExtraRuleDir $dryFlag) | Out-String
        if ($LASTEXITCODE -ne 0) {
            throw "Failed updating Grok config.toml: $result"
        }
        switch ($result.Trim()) {
            "UNCHANGED"    { Write-Host "Grok config.toml already up-to-date: $ConfigPath" }
            "WOULD_UPDATE" { Write-Host "[dry-run] UPDATE $ConfigPath (extra_rule_dirs += '$ExtraRuleDir', compat.claude.agents=false, compat.claude.rules=false)" }
            "UPDATED"      { Write-Host "Updated Grok config.toml: $ConfigPath" }
        }
    }
    finally {
        if (Test-Path -LiteralPath $tmpPy) { Remove-Item -LiteralPath $tmpPy -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-HookInstaller {
    param(
        [string]$InstallerPath,
        [string]$EnvName,
        [string]$EnvValue,
        [switch]$DryRun,
        [switch]$Force
    )

    $prev = [System.Environment]::GetEnvironmentVariable($EnvName, "Process")
    try {
        [System.Environment]::SetEnvironmentVariable($EnvName, $EnvValue, "Process")
        $params = @{}
        if ($DryRun) { $params["DryRun"] = $true }
        if ($Force) { $params["Force"] = $true }
        & $InstallerPath @params
    }
    finally {
        [System.Environment]::SetEnvironmentVariable($EnvName, $prev, "Process")
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$userHomeResolved = [System.IO.Path]::GetFullPath($UserHome)
$selectedAgents = if ($Agent -contains "all") { @("agy", "codex", "claude", "grok") } else { $Agent | Select-Object -Unique }

Write-Host "=== SDLC User Bootstrap ==="
Write-Host "RepoRoot: $repoRoot"
Write-Host "UserHome: $userHomeResolved"
Write-Host "Agents:   $($selectedAgents -join ', ')"
if ($DryRun) { Write-Host "Mode:     DRY-RUN" }

# 1. Shared user layer: ~/.agents/AGENTS.md and ~/.agents/skills/
$agentsDir = Join-Path $userHomeResolved ".agents"
$sharedAgentsMd = Join-Path $agentsDir "AGENTS.md"
$sourceUserAgents = Join-Path $repoRoot "user\AGENTS.md"
if (-not (Test-Path -LiteralPath $sourceUserAgents)) {
    throw "Missing source user/AGENTS.md: $sourceUserAgents"
}

if (-not (Test-Path -LiteralPath $agentsDir)) {
    if ($DryRun) { Write-Host "[dry-run] MKDIR $agentsDir" }
    else { New-Item -ItemType Directory -Path $agentsDir -Force | Out-Null }
}

if ((Test-Path -LiteralPath $sharedAgentsMd) -and ((Get-Sha256Hex -Path $sourceUserAgents) -eq (Get-Sha256Hex -Path $sharedAgentsMd))) {
    Write-Host "Shared user AGENTS.md up-to-date: $sharedAgentsMd"
}
else {
    Backup-IfExists -Path $sharedAgentsMd -DryRun:$DryRun
    if ($DryRun) {
        Write-Host "[dry-run] COPY $sourceUserAgents -> $sharedAgentsMd"
    }
    else {
        Copy-Item -LiteralPath $sourceUserAgents -Destination $sharedAgentsMd -Force
        Write-Host "Updated shared user AGENTS.md: $sharedAgentsMd"
    }
}

$sharedSkillsRoot = Join-Path $agentsDir "skills"
if (-not $SkipSkills) {
    Sync-SkillTreeAdditive -SourceSkillsRoot (Join-Path $repoRoot "skills") -TargetSkillsRoot $sharedSkillsRoot -DryRun:$DryRun
}

$sdpScripts = Join-Path $repoRoot "skills\software-dev-process\scripts"

# 2. Per-agent thin entrypoints + hooks
foreach ($ag in $selectedAgents) {
    Write-Host "--- Configuring agent: $ag ---"
    switch ($ag) {
        "agy" {
            $geminiDir = Join-Path $userHomeResolved ".gemini"
            $geminiConfigDir = Join-Path $geminiDir "config"
            Ensure-ThinWrapper `
                -SourceTemplate (Join-Path $repoRoot "user\GEMINI.md") `
                -TargetPath (Join-Path $geminiDir "GEMINI.md") `
                -RequiredMarker "@[User Rules](~/.agents/AGENTS.md)" `
                -DryRun:$DryRun -Force:$Force
            Ensure-AgySkillsJson -SkillsJsonPath (Join-Path $geminiConfigDir "skills.json") -DryRun:$DryRun
            if (-not $SkipHooks) {
                Invoke-HookInstaller `
                    -InstallerPath (Join-Path $sdpScripts "install_agy_hook.ps1") `
                    -EnvName "ANTIGRAVITY_CONFIG_HOME" -EnvValue $geminiConfigDir `
                    -DryRun:$DryRun -Force:$Force
            }
        }
        "codex" {
            $codexHome = Join-Path $userHomeResolved ".codex"
            Ensure-FileLink -LinkPath (Join-Path $codexHome "AGENTS.md") -TargetPath $sharedAgentsMd -DryRun:$DryRun
            if (-not $SkipHooks) {
                Invoke-HookInstaller `
                    -InstallerPath (Join-Path $sdpScripts "install_codex_hook.ps1") `
                    -EnvName "CODEX_HOME" -EnvValue $codexHome `
                    -DryRun:$DryRun -Force:$Force
            }
        }
        "claude" {
            $claudeHome = Join-Path $userHomeResolved ".claude"
            Ensure-ThinWrapper `
                -SourceTemplate (Join-Path $repoRoot "user\CLAUDE.md") `
                -TargetPath (Join-Path $claudeHome "CLAUDE.md") `
                -RequiredMarker "@~/.agents/AGENTS.md" `
                -DryRun:$DryRun -Force:$Force
            if (-not $SkipSkills) {
                Ensure-ClaudeSkillJunctions -SharedSkillsRoot $sharedSkillsRoot -ClaudeSkillsRoot (Join-Path $claudeHome "skills") -DryRun:$DryRun
            }
            if (-not $SkipHooks) {
                Invoke-HookInstaller `
                    -InstallerPath (Join-Path $sdpScripts "install_claude_hook.ps1") `
                    -EnvName "CLAUDE_HOME" -EnvValue $claudeHome `
                    -DryRun:$DryRun -Force:$Force
            }
        }
        "grok" {
            $grokHome = Join-Path $userHomeResolved ".grok"
            Update-GrokConfigToml -ConfigPath (Join-Path $grokHome "config.toml") -ExtraRuleDir "~/.agents" -DryRun:$DryRun
            if (-not $SkipHooks) {
                Invoke-HookInstaller `
                    -InstallerPath (Join-Path $sdpScripts "install_grok_hook.ps1") `
                    -EnvName "GROK_HOME" -EnvValue $grokHome `
                    -DryRun:$DryRun -Force:$Force
            }
        }
    }
}

Write-Host "=== SDLC User Bootstrap Completed ==="
