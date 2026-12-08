[CmdletBinding()]
param(
    [Parameter(ValueFromPipeline = $true)]
    [AllowEmptyString()]
    [string]$InputJson = ""
)

$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Antigravity SessionStart passes conversationId, workspacePaths, modelName, and cwd on stdin.
# ANTIGRAVITY_CONVERSATION_ID is a fallback only. Do NOT write ai-register DB here.
$raw = $InputJson
if ([string]::IsNullOrWhiteSpace($raw)) {
    try {
        $raw = [Console]::In.ReadToEnd()
    }
    catch {
        $raw = ""
    }
}

$sessionId = ""
$cwd = (Get-Location).Path
$model = ""

if (-not [string]::IsNullOrWhiteSpace($raw)) {
    try {
        $payload = $raw | ConvertFrom-Json
        if ($payload.conversationId) { $sessionId = [string]$payload.conversationId }
        elseif ($payload.sessionId) { $sessionId = [string]$payload.sessionId }
        elseif ($payload.session_id) { $sessionId = [string]$payload.session_id }

        if ($payload.cwd) {
            $cwd = [string]$payload.cwd
        }
        elseif ($payload.workspacePaths -and @($payload.workspacePaths).Count -gt 0) {
            $firstWorkspace = [string]@($payload.workspacePaths)[0]
            if (-not [string]::IsNullOrWhiteSpace($firstWorkspace)) {
                $cwd = $firstWorkspace
            }
        }

        if ($payload.modelName) { $model = [string]$payload.modelName }
        elseif ($payload.model) { $model = [string]$payload.model }
    }
    catch {
        # Invalid hook input must not block session startup.
    }
}

if ([string]::IsNullOrWhiteSpace($sessionId)) {
    $sessionId = [string]$env:ANTIGRAVITY_CONVERSATION_ID
}

$contextLines = @(
    "SDLC Antigravity SessionStart hook is active.",
    "When using software-dev-process, maintain AI registration via scripts/ai_register_core.py (PostgreSQL/MySQL config first, project SQLite fallback). Never guess a missing session id from transcript timestamps.",
    "Current working directory: $cwd",
    "Tool: Antigravity"
)

if (-not [string]::IsNullOrWhiteSpace($sessionId)) {
    $contextLines += "Current Antigravity session id: $sessionId"
    $contextLines += "Resume shell: agy --resume $sessionId"
    $contextLines += "Resume CLI: /resume"
}
else {
    $contextLines += "Current Antigravity session id is unavailable; skip AI registration rather than guessing."
}

if (-not [string]::IsNullOrWhiteSpace($model)) {
    $contextLines += "Current model: $model"
}

$response = @{
    injectSteps = @(
        @{
            systemMessage = @{
                systemMessage = ($contextLines -join "`n")
            }
        }
    )
}

[Console]::WriteLine(($response | ConvertTo-Json -Depth 6 -Compress))
exit 0
