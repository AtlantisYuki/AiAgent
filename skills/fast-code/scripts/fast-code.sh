#!/usr/bin/env sh
# 本脚本必须使用 LF 换行；CRLF 会使 Unix sh 将回车误读为命令参数。
# fast-code.sh 按 Linux/macOS 及 amd64/arm64 选择原生二进制，并固定运行数据目录。
set -eu

# script_dir 与 bin_dir 从脚本自身位置解析，允许 Skill 安装到任意绝对目录。
script_dir=$(CDPATH= cd -P "$(dirname -- "$0")" && pwd)
skill_root=$(dirname -- "$script_dir")
bin_dir="$skill_root/bin"

# 按操作系统选择原生格式；macOS 必须使用 Mach-O，不能执行 Linux ELF。
operating_system=$(uname -s)
case "$operating_system" in
    Linux) binary_os=linux ;;
    Darwin) binary_os=darwin ;;
    *) echo "fast-code.sh 仅支持 Linux/macOS；Windows 请使用 scripts/fast-code.ps1。" >&2; exit 1 ;;
esac

machine_architecture=$(uname -m)
case "$machine_architecture" in
    x86_64|amd64)
        binary_path="$bin_dir/fast-code-$binary_os-amd64"
        ;;
    aarch64|arm64)
        binary_path="$bin_dir/fast-code-$binary_os-arm64"
        ;;
    *)
        echo "fast-code.sh 不支持当前 $operating_system 架构：$machine_architecture" >&2
        exit 1
        ;;
esac

# 缓存目录由 Skill 统一管理，拒绝调用方覆盖，避免仓库和 AI 缓存散落到其他项目。
for fast_code_argument in "$@"; do
    case "$fast_code_argument" in
        --cache-dir|--cache-dir=*)
            echo "fast-code.sh 固定使用 skill/bin/.cache/repositories，请不要传入 --cache-dir。" >&2
            exit 2
            ;;
    esac
done

# Windows 打包 Skill 时可能丢失 Unix 执行位；只修复当前选中的可信二进制。
if [ ! -f "$binary_path" ]; then
    echo "缺少 Fast Code 原生二进制：$binary_path" >&2
    exit 1
fi
if [ ! -x "$binary_path" ]; then
    chmod u+x "$binary_path"
fi

# exec 保留 fast_code 的退出码与信号，工作目录固定到 bin 以加载同目录 .env 和 .cache。
cd "$bin_dir"
exec "$binary_path" "$@" --cache-dir ".cache/repositories"
