# fast-code.ps1 负责在 Windows amd64 上调用 Skill 自带二进制，并固定所有运行数据目录。
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# fastCodeArguments 把 PowerShell 自动解析出的 Int32 等标量统一转为字符串，保持外部 CLI 参数语义稳定。
$fastCodeArguments = @(
    foreach ($providedArgument in $args) {
        [string]$providedArgument
    }
)
foreach ($fastCodeArgument in $fastCodeArguments) {
    # 缓存目录由 Skill 统一管理，拒绝外部覆盖，避免仓库和 AI 缓存散落到其他项目。
    if ([string]::Equals($fastCodeArgument, "--cache-dir", [System.StringComparison]::OrdinalIgnoreCase) -or
        $fastCodeArgument.StartsWith("--cache-dir=", [System.StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("fast-code.ps1 固定使用 skill/bin/.cache/repositories，请不要传入 --cache-dir。")
        exit 2
    }
}

# skillRoot 与 binRoot 从脚本自身位置解析，允许 Skill 安装到任意绝对目录。
$skillRoot = Split-Path -Parent $PSScriptRoot
$binRoot = Join-Path $skillRoot "bin"

# Windows 包当前只提供 amd64，其他平台或架构必须由对应 Shell 脚本处理或明确报错。
if (-not [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
    [Console]::Error.WriteLine("fast-code.ps1 仅支持 Windows；Linux 请使用 scripts/fast-code.sh。")
    exit 1
}
if ([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne [System.Runtime.InteropServices.Architecture]::X64) {
    [Console]::Error.WriteLine("fast-code.ps1 当前仅支持 Windows amd64。")
    exit 1
}

# binaryPath 必须是 Skill 内预编译程序，禁止回退执行 PATH 中来源不明的同名文件。
$binaryPath = Join-Path $binRoot "fast-code-windows-amd64.exe"
if (-not (Test-Path -LiteralPath $binaryPath -PathType Leaf)) {
    [Console]::Error.WriteLine("缺少 Fast Code Windows amd64 二进制：$binaryPath")
    exit 1
}

# 切换到 bin 后，项目 .env 与三类缓存始终落在 Skill 自身目录；finally 保证恢复调用方位置。
Push-Location -LiteralPath $binRoot
try {
    & $binaryPath @fastCodeArguments "--cache-dir" ".cache\repositories"
    $binaryExitCode = $LASTEXITCODE
} finally {
    Pop-Location
}
exit $binaryExitCode
