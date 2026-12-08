param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,
    [ValidateSet("all", "agy", "codex", "claude", "grok")]
    [string[]]$Agent = @("all"),
    [switch]$NoRootAgentsSymlink,
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Backup-IfExists {
    param([string]$Path, [switch]$DryRun)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $ts = Get-Date -Format "yyyyMMddHHmmss"
    $bak = "$Path.bak.$ts"
    if ($DryRun) { Write-Host "[dry-run] BACKUP $Path -> $bak" }
    else {
        Copy-Item -LiteralPath $Path -Destination $bak -Force
        Write-Host "Backup written: $bak"
    }
}

function Ensure-RelativeFileLink {
    param(
        [string]$LinkPath,
        [string]$RelativeTarget,
        [string]$AbsoluteTarget,
        [switch]$DryRun,
        [switch]$Force
    )

    $resolvedTarget = [System.IO.Path]::GetFullPath($AbsoluteTarget)
    $parent = Split-Path -Parent $LinkPath
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] MKDIR $parent" }
        else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }

    if (Test-Path -LiteralPath $LinkPath) {
        $item = Get-Item -LiteralPath $LinkPath -Force
        if ($item.LinkType -in @("SymbolicLink", "HardLink")) {
            foreach ($t in @($item.Target)) {
                if ([string]::IsNullOrWhiteSpace([string]$t)) { continue }
                $cand = if ([System.IO.Path]::IsPathRooted([string]$t)) { [string]$t } else { Join-Path $parent ([string]$t) }
                if ([System.IO.Path]::GetFullPath($cand) -ieq $resolvedTarget) {
                    Write-Host "Link up-to-date: $LinkPath -> $RelativeTarget ($($item.LinkType))"
                    return
                }
            }
            if (-not $Force) {
                Write-Warning "Existing link points elsewhere ($LinkPath -> $($item.Target -join ', ')); pass -Force to replace."
                return
            }
            if ($DryRun) {
                Write-Host "[dry-run] REPLACE link $LinkPath -> $RelativeTarget"
                return
            }
            Remove-Item -LiteralPath $LinkPath -Force
        }
        else {
            if (-not $Force) {
                Write-Warning "Existing regular file preserved (pass -Force to backup and replace with link): $LinkPath"
                return
            }
            Backup-IfExists -Path $LinkPath -DryRun:$DryRun
            if ($DryRun) {
                Write-Host "[dry-run] REPLACE file $LinkPath -> symlink($RelativeTarget)"
                return
            }
            Remove-Item -LiteralPath $LinkPath -Force
        }
    }

    if ($DryRun) {
        Write-Host "[dry-run] SYMLINK $LinkPath -> $RelativeTarget"
        return
    }

    try {
        # PowerShell 5.1 validates relative -Target against current working directory; switch to link parent first.
        Push-Location -LiteralPath $parent
        try {
            New-Item -ItemType SymbolicLink -Path (Split-Path -Leaf $LinkPath) -Target $RelativeTarget -Force | Out-Null
        }
        finally {
            Pop-Location
        }
        Write-Host "Symlink created: $LinkPath -> $RelativeTarget"
    }
    catch {
        Write-Warning "SymbolicLink unavailable ($($_.Exception.Message)); falling back to HardLink."
        New-Item -ItemType HardLink -Path $LinkPath -Target $resolvedTarget -Force | Out-Null
        Write-Host "HardLink created: $LinkPath -> $resolvedTarget"
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$templatePath = Join-Path $repoRoot "repository\AGENTS.md"
if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "Project template not found: $templatePath"
}

$projectPath = [System.IO.Path]::GetFullPath($ProjectRoot)
if (-not (Test-Path -LiteralPath $projectPath)) {
    throw "ProjectRoot does not exist: $projectPath"
}

$selectedAgents = if ($Agent -contains "all") { @("agy", "codex", "claude", "grok") } else { $Agent | Select-Object -Unique }
$useB1RootSymlink = -not $NoRootAgentsSymlink

Write-Host "=== SDLC Project Init ==="
Write-Host "ProjectRoot: $projectPath"
Write-Host "Agents:      $($selectedAgents -join ', ')"
Write-Host "Mode:        $(if ($useB1RootSymlink) { 'B1 (root AGENTS.md -> .agents/AGENTS.md)' } else { 'B2 (no root AGENTS.md symlink)' })"
if ($DryRun) { Write-Host "DryRun:      ON" }

# 1. Shared canonical project rules: <ProjectRoot>/.agents/AGENTS.md
$dotAgentsDir = Join-Path $projectPath ".agents"
$sharedProjectAgents = Join-Path $dotAgentsDir "AGENTS.md"
if (-not (Test-Path -LiteralPath $dotAgentsDir)) {
    if ($DryRun) { Write-Host "[dry-run] MKDIR $dotAgentsDir" }
    else { New-Item -ItemType Directory -Path $dotAgentsDir -Force | Out-Null }
}

if (Test-Path -LiteralPath $sharedProjectAgents) {
    if ($Force) {
        Backup-IfExists -Path $sharedProjectAgents -DryRun:$DryRun
        if ($DryRun) { Write-Host "[dry-run] OVERWRITE $sharedProjectAgents from template" }
        else {
            Copy-Item -LiteralPath $templatePath -Destination $sharedProjectAgents -Force
            Write-Host "Overwrote .agents/AGENTS.md from template: $sharedProjectAgents"
        }
    }
    else {
        Write-Host "Existing .agents/AGENTS.md preserved: $sharedProjectAgents"
    }
}
else {
    if ($DryRun) { Write-Host "[dry-run] COPY $templatePath -> $sharedProjectAgents" }
    else {
        Copy-Item -LiteralPath $templatePath -Destination $sharedProjectAgents -Force
        Write-Host "Created .agents/AGENTS.md from template: $sharedProjectAgents"
    }
}

# 2. B1 root pure pointer symlink: <ProjectRoot>/AGENTS.md -> .agents\AGENTS.md
if ($useB1RootSymlink -and (($selectedAgents -contains "codex") -or ($selectedAgents -contains "grok") -or ($selectedAgents -contains "claude"))) {
    Ensure-RelativeFileLink `
        -LinkPath (Join-Path $projectPath "AGENTS.md") `
        -RelativeTarget ".agents\AGENTS.md" `
        -AbsoluteTarget $sharedProjectAgents `
        -DryRun:$DryRun -Force:$Force
}

# 3. Per-agent isolated project wiring
foreach ($ag in $selectedAgents) {
    switch ($ag) {
        "agy" {
            Write-Host "[agy] Native discovery reads .agents/AGENTS.md directly (deduplicates root symlink). Put AGY-only project rules in .agents/GEMINI.md."
        }
        "codex" {
            if ($useB1RootSymlink) {
                Write-Host "[codex] Reads .agents/AGENTS.md via root AGENTS.md link. Put Codex-only project rules in .codex/config.toml (developer_instructions)."
            }
            else {
                Write-Host "[codex] B2 mode (no root link): Codex will not auto-load .agents/AGENTS.md on turn 0; relies on user-level rule to read .agents/AGENTS.md."
            }
        }
        "claude" {
            $claudeDir = Join-Path $projectPath ".claude"
            $claudeMd = Join-Path $claudeDir "CLAUDE.md"
            $pointerContent = "@../.agents/AGENTS.md`n"
            if (Test-Path -LiteralPath $claudeMd) {
                $existing = [System.IO.File]::ReadAllText($claudeMd, [System.Text.Encoding]::UTF8)
                if ($existing.Contains(".agents/AGENTS.md")) {
                    Write-Host "[claude] Existing .claude/CLAUDE.md already references .agents/AGENTS.md: $claudeMd"
                }
                elseif ($Force) {
                    Backup-IfExists -Path $claudeMd -DryRun:$DryRun
                    if ($DryRun) { Write-Host "[dry-run] WRITE $claudeMd" }
                    else {
                        [System.IO.File]::WriteAllText($claudeMd, $pointerContent, [System.Text.UTF8Encoding]::new($false))
                        Write-Host "[claude] Replaced .claude/CLAUDE.md with pointer: $claudeMd"
                    }
                }
                else {
                    Write-Warning "[claude] Existing $claudeMd does not reference .agents/AGENTS.md; preserved (add '@../.agents/AGENTS.md' at top or pass -Force)."
                }
            }
            else {
                if (-not (Test-Path -LiteralPath $claudeDir)) {
                    if ($DryRun) { Write-Host "[dry-run] MKDIR $claudeDir" }
                    else { New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null }
                }
                if ($DryRun) { Write-Host "[dry-run] CREATE $claudeMd with '@../.agents/AGENTS.md'" }
                else {
                    [System.IO.File]::WriteAllText($claudeMd, $pointerContent, [System.Text.UTF8Encoding]::new($false))
                    Write-Host "[claude] Created pointer: $claudeMd (put Claude-only project rules in .claude/rules/*.md)"
                }
            }

            # Link project-scoped .agents/skills/* into .claude/skills/* via per-skill Junction so Claude Code discovers them too.
            $projSharedSkills = Join-Path $projectPath ".agents\skills"
            if (Test-Path -LiteralPath $projSharedSkills) {
                $projClaudeSkills = Join-Path $claudeDir "skills"
                if (-not (Test-Path -LiteralPath $projClaudeSkills)) {
                    if ($DryRun) { Write-Host "[dry-run] MKDIR $projClaudeSkills" }
                    else { New-Item -ItemType Directory -Path $projClaudeSkills -Force | Out-Null }
                }
                $linkedSkills = 0
                $unchangedSkills = 0
                foreach ($skillDir in (Get-ChildItem -LiteralPath $projSharedSkills -Directory | Sort-Object Name)) {
                    $targetDir = [System.IO.Path]::GetFullPath($skillDir.FullName)
                    $linkDir = Join-Path $projClaudeSkills $skillDir.Name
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
                            if ($same) { $unchangedSkills++; continue }
                            if (-not $DryRun) { [System.IO.Directory]::Delete($linkDir, $false) }
                        }
                        else {
                            Write-Warning "[claude] Existing non-link project skill preserved: $linkDir"
                            continue
                        }
                    }
                    if ($DryRun) {
                        Write-Host "[dry-run] JUNCTION $linkDir -> $targetDir"
                    }
                    else {
                        New-Item -ItemType Junction -Path $linkDir -Target $targetDir | Out-Null
                    }
                    $linkedSkills++
                }
                Write-Host "[claude] Project skill junctions ready in $projClaudeSkills (linked=$linkedSkills, unchanged=$unchangedSkills)."
            }
        }
        "grok" {
            if ($useB1RootSymlink) {
                Write-Host "[grok] Reads .agents/AGENTS.md via root AGENTS.md link. Put Grok-only project rules in .grok/rules/*.md."
            }
            else {
                Ensure-RelativeFileLink `
                    -LinkPath (Join-Path $projectPath ".grok\rules\00-shared-agents.md") `
                    -RelativeTarget "..\..\.agents\AGENTS.md" `
                    -AbsoluteTarget $sharedProjectAgents `
                    -DryRun:$DryRun -Force:$Force
                Write-Host "[grok] B2 mode: linked .grok/rules/00-shared-agents.md -> .agents/AGENTS.md. Put Grok-only rules in .grok/rules/*.md."
            }
        }
    }
}

Write-Host "=== SDLC Project Init Completed ==="
