#!/usr/bin/env python3
"""Generate a weekly report from locally stored AI-agent sessions."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import datetime as dt
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
from typing import Iterable, Mapping


AGENT_LABELS = {
    "codex": "Codex",
    "claude": "Claude Code",
    "grok": "Grok",
    "gemini": "Gemini",
}


def configure_console_encoding(stdout=None, stderr=None) -> None:
    for stream in (stdout or sys.stdout, stderr or sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            try:
                reconfigure(encoding="utf-8", errors="replace")
            except (OSError, ValueError):
                pass


def default_agent_paths() -> dict[str, Path]:
    home = Path.home()
    return {
        "codex": home / ".codex" / "sessions",
        "claude": home / ".claude" / "session-env",
        "grok": home / ".grok" / "sessions",
        "gemini": home / ".gemini" / "history",
    }


@dataclass(frozen=True)
class SessionFile:
    agent: str
    path: Path
    modified_at: dt.datetime


@dataclass(frozen=True)
class ApiConfig:
    api_format: str
    api_url: str
    api_key: str
    model: str
    max_tokens: int = 4096
    timeout_seconds: int = 120
    concurrency: int = 4
    retries: int = 2


def settlement_period(now: dt.datetime | None = None) -> tuple[dt.datetime, dt.datetime]:
    now = now or dt.datetime.now().astimezone()
    if now.tzinfo is None:
        now = now.astimezone()
    days_since_saturday = (now.weekday() - 5) % 7
    start_date = now.date() - dt.timedelta(days=days_since_saturday)
    start = dt.datetime.combine(start_date, dt.time.min, tzinfo=now.tzinfo)
    cycle_end = dt.datetime.combine(
        start_date + dt.timedelta(days=6), dt.time.max, tzinfo=now.tzinfo
    )
    return start, min(now, cycle_end)


def is_probably_binary(path: Path) -> bool:
    blocked_suffixes = {
        ".db", ".sqlite", ".sqlite3", ".png", ".jpg", ".jpeg", ".gif",
        ".webp", ".pdf", ".zip", ".gz", ".7z", ".exe", ".dll", ".pyc",
    }
    if path.suffix.lower() in blocked_suffixes:
        return True
    try:
        with path.open("rb") as stream:
            sample = stream.read(4096)
    except OSError:
        return True
    return b"\x00" in sample


def is_sensitive_file(path: Path) -> bool:
    name = path.name.lower()
    return name == ".env" or name.startswith(".env.") or name in {
        "credentials", "credentials.json", "secrets.json", "id_rsa", "id_ed25519"
    }


def scan_sessions(
    agent_paths: Mapping[str, Path], start: dt.datetime, end: dt.datetime
) -> list[SessionFile]:
    found: list[SessionFile] = []
    for agent, root in agent_paths.items():
        if not root.is_dir():
            continue
        for path in root.rglob("*"):
            try:
                if not path.is_file() or path.is_symlink() or is_sensitive_file(path):
                    continue
                modified_at = dt.datetime.fromtimestamp(path.stat().st_mtime, tz=start.tzinfo)
                if not (start <= modified_at <= end):
                    continue
                if path.stat().st_size == 0 or is_probably_binary(path):
                    continue
            except OSError:
                continue
            found.append(SessionFile(agent=agent, path=path, modified_at=modified_at))
    return sorted(found, key=lambda item: (item.modified_at, item.agent, str(item.path)))


SECRET_PATTERNS = (
    re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"),
    re.compile(
        r"(?im)\b(api[_-]?key|token|secret|password|authorization)\b"
        r"\s*[:=]\s*([^\s,;\"']+|\"[^\"]*\"|'[^']*')"
    ),
    re.compile(r"\b(sk-[A-Za-z0-9_-]{12,})\b"),
)


def redact_secrets(text: str) -> str:
    text = re.sub(
        r"(?i)\b([a-z][a-z0-9+.-]*://[^:/\s@]+:)([^@\s/]+)(@)",
        r"\1[REDACTED]\3",
        text,
    )
    text = SECRET_PATTERNS[0].sub("Bearer [REDACTED]", text)
    text = SECRET_PATTERNS[1].sub(lambda match: f"{match.group(1)}=[REDACTED]", text)
    return SECRET_PATTERNS[2].sub("[REDACTED_API_KEY]", text)


def read_session(path: Path, max_bytes: int = 20 * 1024 * 1024) -> str:
    size = path.stat().st_size
    if size > max_bytes:
        raise ValueError(f"文件超过 {max_bytes} 字节安全上限")
    return redact_secrets(path.read_text(encoding="utf-8", errors="replace"))


def content_to_text(content: object) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if isinstance(item, str):
                parts.append(item)
            elif isinstance(item, dict):
                value = item.get("text") or item.get("content")
                if isinstance(value, str):
                    parts.append(value)
        return "\n".join(parts)
    if isinstance(content, dict):
        value = content.get("text") or content.get("content")
        return value if isinstance(value, str) else ""
    return ""


def format_message(timestamp: object, role: str, content: object) -> str:
    text = content_to_text(content).strip()
    if not text:
        return ""
    prefix = f"[{timestamp}] " if timestamp else ""
    return f"{prefix}{role}: {text}"


def extract_codex_jsonl(path: Path) -> str:
    messages: list[str] = []
    fallback: list[str] = []
    with path.open("r", encoding="utf-8", errors="replace") as stream:
        for line in stream:
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            payload = row.get("payload")
            if not isinstance(payload, dict):
                continue
            timestamp = row.get("timestamp", "")
            if row.get("type") == "response_item" and payload.get("type") == "message":
                role = payload.get("role")
                if role in {"user", "assistant"}:
                    message = format_message(timestamp, role, payload.get("content"))
                    if message:
                        messages.append(message)
            elif row.get("type") == "event_msg":
                event_type = payload.get("type")
                role = "user" if event_type == "user_message" else (
                    "assistant" if event_type == "agent_message" else ""
                )
                if role:
                    message = format_message(
                        timestamp, role, payload.get("message") or payload.get("content")
                    )
                    if message:
                        fallback.append(message)
    return "\n\n".join(messages or fallback)


def extract_grok_json(path: Path) -> str:
    try:
        payload = json.loads(read_session(path))
    except json.JSONDecodeError:
        return ""
    history = payload.get("chat_history")
    if not isinstance(history, list):
        return ""
    messages: list[str] = []
    for item in history:
        if not isinstance(item, dict) or item.get("type") not in {"user", "assistant"}:
            continue
        message = format_message(
            item.get("timestamp") or item.get("created_at"),
            item["type"],
            item.get("content"),
        )
        if message:
            messages.append(message)
    summary = payload.get("summary")
    if isinstance(summary, str) and summary.strip():
        messages.append("已有摘要: " + summary.strip())
    return "\n\n".join(messages)


def extract_grok_chat_history(path: Path) -> str:
    messages: list[str] = []
    with path.open("r", encoding="utf-8", errors="replace") as stream:
        for line in stream:
            try:
                item = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(item, dict) or item.get("type") not in {"user", "assistant"}:
                continue
            message = format_message(
                item.get("timestamp") or item.get("created_at"),
                item["type"],
                item.get("content"),
            )
            if message:
                messages.append(message)
    return "\n\n".join(messages)


def extract_session_text(item: SessionFile) -> str:
    path = item.path
    try:
        if item.agent == "codex" and path.suffix.lower() == ".jsonl":
            text = extract_codex_jsonl(path)
        elif item.agent == "grok":
            if path.suffix.lower() == ".json":
                text = extract_grok_json(path)
            elif path.name == "chat_history.jsonl":
                text = extract_grok_chat_history(path)
            else:
                return ""
        else:
            text = read_session(path)
    except (OSError, UnicodeError, ValueError):
        return ""
    return redact_secrets(text)


def select_session_files(files: Iterable[SessionFile]) -> list[SessionFile]:
    regular: list[SessionFile] = []
    grok_by_parent: dict[Path, list[SessionFile]] = {}
    for item in files:
        if item.agent != "grok":
            regular.append(item)
        else:
            grok_by_parent.setdefault(item.path.parent, []).append(item)
    for items in grok_by_parent.values():
        snapshots = [
            item for item in items
            if re.fullmatch(r"[0-9a-fA-F-]{36}\.json", item.path.name)
        ]
        if snapshots:
            regular.append(max(snapshots, key=lambda item: item.modified_at))
            continue
        histories = [item for item in items if item.path.name == "chat_history.jsonl"]
        if histories:
            regular.append(max(histories, key=lambda item: item.modified_at))
    return sorted(regular, key=lambda item: (item.modified_at, item.agent, str(item.path)))


def split_text(text: str, chunk_chars: int) -> list[str]:
    if chunk_chars < 1000:
        raise ValueError("AI_CHUNK_CHARS 不能小于 1000")
    return [text[index:index + chunk_chars] for index in range(0, len(text), chunk_chars)]


def parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if value and value[0] == value[-1] and value[0] in {"'", '"'}:
            value = value[1:-1]
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            values[key] = value
    return values


def load_api_config(env_file: Path) -> tuple[ApiConfig, int]:
    values = parse_env_file(env_file)
    for key, value in os.environ.items():
        if key.startswith("AI_"):
            values[key] = value

    required = ["AI_API_FORMAT", "AI_API_URL", "AI_API_KEY", "AI_MODEL"]
    missing = [key for key in required if not values.get(key)]
    if missing:
        raise ValueError("缺少接口配置：" + ", ".join(missing))
    api_format = values["AI_API_FORMAT"].strip().lower()
    if api_format not in {"openai", "anthropic"}:
        raise ValueError("AI_API_FORMAT 只能是 openai 或 anthropic")
    config = ApiConfig(
        api_format=api_format,
        api_url=values["AI_API_URL"].strip(),
        api_key=values["AI_API_KEY"].strip(),
        model=values["AI_MODEL"].strip(),
        max_tokens=int(values.get("AI_MAX_TOKENS", "4096")),
        timeout_seconds=int(values.get("AI_TIMEOUT_SECONDS", "120")),
        concurrency=max(1, min(8, int(values.get("AI_CONCURRENCY", "4")))),
        retries=max(0, min(5, int(values.get("AI_RETRIES", "2")))),
    )
    return config, int(values.get("AI_CHUNK_CHARS", "50000"))


def safe_error_detail(raw: str) -> str:
    redacted = redact_secrets(raw)
    redacted = re.sub(
        r'(?i)("?(?:api[_-]?key|token|secret|password)"?\s*:\s*")[^"]+',
        r'\1[REDACTED]',
        redacted,
    )
    return redacted[:500]


def decode_process_output(value: str | bytes | None) -> str:
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return value


def call_ai(config: ApiConfig, system_prompt: str, user_prompt: str) -> str:
    if not shutil.which("curl"):
        raise RuntimeError("未找到 curl，请先安装或加入 PATH")

    command = [
        "curl", "--silent", "--show-error", "--fail-with-body",
        "--max-time", str(config.timeout_seconds),
        "-H", "Content-Type: application/json",
    ]
    if config.api_format == "openai":
        command += ["-H", f"Authorization: Bearer {config.api_key}"]
        payload = {
            "model": config.model,
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            "max_tokens": config.max_tokens,
        }
    else:
        command += [
            "-H", f"x-api-key: {config.api_key}",
            "-H", "anthropic-version: 2023-06-01",
        ]
        payload = {
            "model": config.model,
            "system": system_prompt,
            "messages": [{"role": "user", "content": user_prompt}],
            "max_tokens": config.max_tokens,
        }
    command += ["--data-binary", "@-", config.api_url]

    request_body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    transient_codes = {28, 35, 52, 55, 56}
    for attempt in range(config.retries + 1):
        try:
            completed = subprocess.run(
                command,
                input=request_body,
                capture_output=True,
                timeout=config.timeout_seconds + 10,
                check=False,
            )
        except subprocess.TimeoutExpired as exc:
            if attempt < config.retries:
                time.sleep(2 ** attempt)
                continue
            raise RuntimeError(f"第三方接口调用超时（{exc.timeout} 秒）") from None
        stdout = decode_process_output(completed.stdout)
        stderr = decode_process_output(completed.stderr)
        if completed.returncode == 0:
            break
        if completed.returncode in transient_codes and attempt < config.retries:
            time.sleep(2 ** attempt)
            continue
        detail = stderr.strip() or stdout.strip()
        raise RuntimeError(
            f"第三方接口调用失败（curl {completed.returncode}）：{safe_error_detail(detail)}"
        )
    try:
        response = json.loads(stdout)
        if config.api_format == "openai":
            content = response["choices"][0]["message"]["content"]
        else:
            content = "".join(
                item.get("text", "") for item in response["content"]
                if item.get("type") == "text"
            )
    except (KeyError, IndexError, TypeError, json.JSONDecodeError) as exc:
        raise RuntimeError("第三方接口返回了无法识别的响应") from exc
    if not isinstance(content, str) or not content.strip():
        raise RuntimeError("第三方接口返回了空摘要")
    return content.strip()


def load_summary_cache(path: Path | None) -> dict[str, str]:
    if path is None or not path.is_file():
        return {}
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
        summaries = payload.get("summaries", {})
    except (OSError, json.JSONDecodeError):
        return {}
    if not isinstance(summaries, dict):
        return {}
    return {
        str(key): value for key, value in summaries.items()
        if isinstance(value, str) and value.strip()
    }


def save_summary_cache(path: Path | None, summaries: Mapping[str, str]) -> None:
    if path is None:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(
        json.dumps({"version": 1, "summaries": summaries}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    temporary.replace(path)


def validate_report_structure(report: str) -> None:
    required = ("1、本周工作内容", "2、遇到的问题", "3、下周计划")
    missing = [heading for heading in required if heading not in report]
    if missing:
        raise RuntimeError("最终周报结构不完整，缺少：" + "、".join(missing))


LEADER_HEADINGS = ("本周工作内容", "遇到的问题", "下周计划")


def normalize_leader_summary(raw: str) -> str:
    output: list[str] = []
    current_heading = ""
    item_number = 0
    for raw_line in raw.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("```"):
            continue
        line = line.replace("**", "").replace("`", "")
        heading = next((value for value in LEADER_HEADINGS if value in line), "")
        if heading:
            if output:
                output.append("")
            output.append(heading)
            current_heading = heading
            item_number = 0
            continue
        if not current_heading or line.startswith("|") or re.fullmatch(r"[-:| ]+", line):
            continue
        line = re.sub(r"^[#>*\-\s]+", "", line)
        line = re.sub(r"^(?:\d+|[一二三四五六七八九十]+)[、.．)）]\s*", "", line)
        line = re.sub(r"^(?:项目|问题|计划)[：:]\s*", "", line)
        line = re.sub(r"\[([^]]+)]\([^)]+\)", r"\1", line)
        line = re.sub(r"\s+", " ", line).strip()
        if not line:
            continue
        if len(line) > 30:
            boundary = next(
                (index for index, char in enumerate(line[:31]) if index >= 10 and char in "；。！？，,"),
                None,
            )
            if boundary is not None:
                line = line[:boundary].rstrip("，、；：: ")
            else:
                line = line[:29].rstrip("，、；：: ") + "…"
        item_number += 1
        output.append(f"{item_number}、{line}")
    return "\n".join(output).strip()


def validate_leader_summary(summary: str) -> None:
    lines = summary.splitlines()
    missing = [heading for heading in LEADER_HEADINGS if heading not in lines]
    if missing:
        raise RuntimeError("领导简述版结构不完整，缺少：" + "、".join(missing))
    if any(re.match(r"^[#*|\-]", line) or "**" in line or "`" in line for line in lines):
        raise RuntimeError("领导简述版包含 Markdown 标记")
    item_lines = [line for line in lines if re.match(r"^\d+、", line)]
    if not item_lines or any(len(line.split("、", 1)[1]) > 30 for line in item_lines):
        raise RuntimeError("领导简述版条目为空或超过 30 字")


def generate_leader_summary(detailed_report: str, config: ApiConfig) -> str:
    system_prompt = (
        "你是面向管理者的周报编辑。只保留原报告中有证据的关键成果、问题和计划，"
        "禁止添加推测。输出必须简短、直接、可粘贴。"
    )
    user_prompt = (
        "请将下方详细周报压缩为纯文本领导简述版。严格要求：\n"
        "1. 只使用三个标题：本周工作内容、遇到的问题、下周计划。\n"
        "2. 每项一行，格式为“序号、具体项目名：单一结论”，每项约 20 个中文字符，最多 30 字。\n"
        "3. 不要使用“项目：”“问题：”“计划：”等空泛前缀，不要在一行拼接多个分句。\n"
        "4. 不使用 Markdown：禁止 #、-、*、表格、反引号、粗体和代码块。\n"
        "5. 合并同项目重复事项，优先保留业务结果、风险和下一步。\n\n"
        "详细周报：\n" + detailed_report
    )
    raw = call_ai(config, system_prompt, user_prompt)
    summary = normalize_leader_summary(raw)
    validate_leader_summary(summary)
    return summary


def leader_output_path(detailed_path: Path) -> Path:
    return detailed_path.with_name(f"{detailed_path.stem}-leader.txt")


def summarize_sessions(
    files: Iterable[SessionFile], config: ApiConfig, chunk_chars: int,
    start: dt.datetime, end: dt.datetime,
    cache_path: Path | None = None, max_workers: int | None = None,
) -> str:
    skipped: list[str] = []
    work: list[tuple[str, str]] = []
    period = f"{start:%Y-%m-%d} ～ {end:%Y-%m-%d}"
    system_prompt = (
        "你是严谨的工作记录分析助手。只总结输入中有证据的任务、问题、结果和计划；"
        "忽略闲聊、系统提示和密钥。识别跨周任务时区分本周进展、其他时间线和当前状态；"
        "没有明确数字时不要臆造百分比。"
    )

    for item in select_session_files(files):
        content = extract_session_text(item)
        if not content:
            skipped.append(f"{item.path}: 无可总结的用户/助手消息")
            continue
        chunks = split_text(content, chunk_chars)
        for index, chunk in enumerate(chunks, start=1):
            prompt = (
                f"统计周期：{period}\n"
                f"来源 Agent：{AGENT_LABELS.get(item.agent, item.agent)}\n"
                f"Session 文件：{item.path.name}\n"
                f"文件修改时间：{item.modified_at.isoformat()}\n"
                f"分块：{index}/{len(chunks)}\n\n"
                "请提取项目、完成事项、遇到的问题、未完成事项、下周计划和跨周时间线。\n\n"
                f"Session 内容：\n{chunk}"
            )
            cache_key = hashlib.sha256(
                (config.api_format + "\0" + config.api_url + "\0" + config.model + "\0" + prompt)
                .encode("utf-8")
            ).hexdigest()
            work.append((cache_key, prompt))

    if not work:
        details = "；".join(skipped) if skipped else "没有可读取的 Session"
        raise RuntimeError("未生成任何会话摘要：" + details)

    cache = load_summary_cache(cache_path)
    pending = {key: prompt for key, prompt in work if key not in cache}
    completed_count = len(work) - len(pending)
    if completed_count:
        print(f"[周报] 已从断点恢复 {completed_count}/{len(work)} 个摘要块", flush=True)
    errors: list[Exception] = []
    if pending:
        workers = max_workers if max_workers is not None else config.concurrency
        with ThreadPoolExecutor(max_workers=max(1, workers)) as executor:
            futures = {
                executor.submit(call_ai, config, system_prompt, prompt): key
                for key, prompt in pending.items()
            }
            for future in as_completed(futures):
                key = futures[future]
                try:
                    cache[key] = future.result()
                except Exception as exc:  # Preserve other successful chunks before failing.
                    errors.append(exc)
                else:
                    completed_count += 1
                    save_summary_cache(cache_path, cache)
                    print(f"[周报] 摘要进度 {completed_count}/{len(work)}", flush=True)
    if errors:
        raise errors[0]

    summaries = [cache[key] for key, _prompt in work]

    final_prompt = (
        f"统计周期：{period}\n\n"
        "请合并以下来自多个 AI Agent 的任务摘要，删除重复任务，按项目归类，并严格输出：\n"
        f"# 周报（{period}）\n\n"
        "## 1、本周工作内容\n- 项目\n  - 内容\n\n"
        "## 2、遇到的问题\n- 问题、影响、处理状态\n\n"
        "## 3、下周计划\n- 项目\n  - 内容\n\n"
        "跨周任务须写明“本周进展 / 其他时间线 / 当前状态”。"
        "没有证据的事项不得补写；缺少某部分时写“Session 中未发现可确认的信息”。"
        "总长度控制在 4000 个中文字符以内；每个项目只保留关键成果、问题和下一步，"
        "精简文件名、接口名和重复测试细节，但必须完整输出全部三节，严禁中途截断。\n\n"
        "任务摘要：\n" + "\n\n---\n\n".join(summaries)
    )
    print("[周报] 正在合并最终周报", flush=True)
    report = call_ai(config, system_prompt, final_prompt)
    validate_report_structure(report)
    if cache_path is not None:
        cache_path.unlink(missing_ok=True)
    return report


def parse_agent_paths(agent_names: list[str], overrides: list[str]) -> dict[str, Path]:
    paths = default_agent_paths()
    for value in overrides:
        if "=" not in value:
            raise ValueError("--session-path 必须使用 agent=path 格式")
        agent, raw_path = value.split("=", 1)
        paths[agent.strip().lower()] = Path(raw_path).expanduser()
    unknown = [name for name in agent_names if name not in paths]
    if unknown:
        raise ValueError("未知 Agent：" + ", ".join(unknown))
    return {name: paths[name] for name in agent_names}


def confirmation_text(start: dt.datetime, end: dt.datetime, agents: Iterable[str]) -> str:
    labels = "、".join(AGENT_LABELS.get(agent, agent) for agent in agents)
    return (
        f"是否确认统计 {start:%Y-%m-%d} ～ {end:%Y-%m-%d}，"
        f"{labels} 下的所有任务？相关会话内容将发送至已配置的第三方 AI 接口进行总结。"
    )


def non_overwriting_output(path: Path) -> Path:
    if not path.exists():
        return path
    stamp = dt.datetime.now().strftime("%H%M%S")
    return path.with_name(f"{path.stem}-{stamp}{path.suffix}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="从 AI Agent Session 生成周报")
    parser.add_argument("--agents", default="codex,claude,grok,gemini")
    parser.add_argument(
        "--session-path", action="append", default=[], metavar="AGENT=PATH",
        help="覆盖或增加 Agent Session 路径，可重复使用",
    )
    parser.add_argument("--env-file", type=Path, default=Path(".env"))
    parser.add_argument("--output", type=Path)
    parser.add_argument("--leader-output", type=Path)
    parser.add_argument("--leader-from", type=Path, help="从现有详细周报生成领导简述 TXT")
    parser.add_argument("--yes", action="store_true", help="用户已在当前对话中明确确认")
    parser.add_argument("--discover", action="store_true", help="只显示周期与目录状态")
    return parser


def main(argv: list[str] | None = None) -> int:
    configure_console_encoding()
    args = build_parser().parse_args(argv)

    if args.leader_from is not None:
        print(f"是否确认将详细周报 {args.leader_from} 发送至第三方 AI 接口生成领导简述版？")
        if args.yes:
            answer = "yes"
        elif not sys.stdin.isatty():
            print("未确认：必须在交互式终端中确认，未调用第三方接口。", file=sys.stderr)
            return 2
        else:
            try:
                answer = input("输入 yes 确认，其他内容取消：").strip().lower()
            except EOFError:
                answer = ""
        if answer not in {"yes", "y"}:
            print("未确认，未调用第三方接口。", file=sys.stderr)
            return 2
        try:
            config, _chunk_chars = load_api_config(args.env_file)
            detailed_report = args.leader_from.read_text(encoding="utf-8")
            leader_report = generate_leader_summary(detailed_report, config)
        except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
            print(f"简述版生成失败：{exc}", file=sys.stderr)
            return 1
        leader_output = args.leader_output or leader_output_path(args.leader_from)
        leader_output = non_overwriting_output(leader_output)
        leader_output.parent.mkdir(parents=True, exist_ok=True)
        leader_output.write_text(leader_report.rstrip() + "\n", encoding="utf-8")
        print(f"\n{leader_report}\n\n已保存：{leader_output}")
        return 0

    start, end = settlement_period()
    names = [name.strip().lower() for name in args.agents.split(",") if name.strip()]
    try:
        agent_paths = parse_agent_paths(names, args.session_path)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 2

    print(confirmation_text(start, end, names))
    for agent, path in agent_paths.items():
        status = "存在" if path.is_dir() else "缺失"
        print(f"- {AGENT_LABELS.get(agent, agent)}: {path} [{status}]")
    if args.discover:
        return 0

    if args.yes:
        answer = "yes"
    elif not sys.stdin.isatty():
        print("未确认：必须在交互式终端中确认，未读取 Session 内容。", file=sys.stderr)
        return 2
    else:
        try:
            answer = input("输入 yes 确认，其他内容取消：").strip().lower()
        except EOFError:
            print("未确认：无法读取交互输入，未读取 Session 内容。", file=sys.stderr)
            return 2
    if answer not in {"yes", "y"}:
        print("未确认，未读取 Session 内容，也未调用第三方接口。", file=sys.stderr)
        return 2

    files = scan_sessions(agent_paths, start, end)
    if not files:
        print("统计周期内没有找到修改过的 Session 文件。", file=sys.stderr)
        return 3

    try:
        config, chunk_chars = load_api_config(args.env_file)
        cache_path = Path(f".weekly-report-progress-{end:%Y-%m-%d}.json")
        report = summarize_sessions(
            files, config, chunk_chars, start, end, cache_path=cache_path
        )
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"生成失败：{exc}", file=sys.stderr)
        return 1

    output = args.output or Path(f"weekly-report-{end:%Y-%m-%d}.md")
    output = non_overwriting_output(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(report.rstrip() + "\n", encoding="utf-8")
    try:
        leader_report = generate_leader_summary(report, config)
        leader_output = args.leader_output or leader_output_path(output)
        leader_output = non_overwriting_output(leader_output)
        leader_output.write_text(leader_report.rstrip() + "\n", encoding="utf-8")
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"详细周报已保存，但领导简述版生成失败：{exc}", file=sys.stderr)
        return 1
    print(
        f"\n{report}\n\n领导简述版：\n{leader_report}"
        f"\n\n已保存：{output}\n领导版：{leader_output}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
