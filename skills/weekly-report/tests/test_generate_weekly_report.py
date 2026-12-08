import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).parents[1] / "scripts" / "generate_weekly_report.py"
SKILL = Path(__file__).parents[1] / "SKILL.md"
ENV_EXAMPLE = Path(__file__).parents[1] / ".env.example"
OPENAI_YAML = Path(__file__).parents[1] / "agents" / "openai.yaml"


def load_module():
    spec = importlib.util.spec_from_file_location("generate_weekly_report", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class WeeklyReportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_module()

    def test_period_is_saturday_through_friday_and_clamped_to_now(self):
        now = dt.datetime(2026, 7, 10, 15, 30, 0).astimezone()
        start, end = self.mod.settlement_period(now)
        self.assertEqual(start.date(), dt.date(2026, 7, 4))
        self.assertEqual(end, now)

    def test_period_ends_friday_when_now_is_after_cycle_end(self):
        now = dt.datetime(2026, 7, 10, 23, 59, 59).astimezone()
        start, end = self.mod.settlement_period(now)
        self.assertEqual(start.date(), dt.date(2026, 7, 4))
        self.assertEqual(end, now)

    def test_scan_filters_by_mtime_and_skips_binary_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            included = root / "included.jsonl"
            included.write_text('{"message":"implemented feature"}', encoding="utf-8")
            excluded = root / "excluded.jsonl"
            excluded.write_text('{"message":"old"}', encoding="utf-8")
            binary = root / "binary.bin"
            binary.write_bytes(b"\x00\x01\x02")

            inside = dt.datetime(2026, 7, 8, 12, 0, 0).astimezone().timestamp()
            outside = dt.datetime(2026, 7, 3, 12, 0, 0).astimezone().timestamp()
            os.utime(included, (inside, inside))
            os.utime(binary, (inside, inside))
            os.utime(excluded, (outside, outside))

            start = dt.datetime(2026, 7, 4, 0, 0, 0).astimezone()
            end = dt.datetime(2026, 7, 10, 23, 59, 59).astimezone()
            found = self.mod.scan_sessions({"codex": root}, start, end)

            self.assertEqual([item.path.name for item in found], ["included.jsonl"])
            self.assertEqual(found[0].agent, "codex")

    def test_extracts_only_user_and_assistant_messages_from_codex_jsonl(self):
        rows = [
            {"timestamp": "2026-07-08T01:00:00Z", "type": "response_item", "payload": {"type": "message", "role": "developer", "content": [{"type": "input_text", "text": "system rules"}]}},
            {"timestamp": "2026-07-08T01:01:00Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "实现周报功能"}]}},
            {"timestamp": "2026-07-08T01:02:00Z", "type": "response_item", "payload": {"type": "reasoning", "summary": "private reasoning"}},
            {"timestamp": "2026-07-08T01:03:00Z", "type": "response_item", "payload": {"type": "function_call_output", "output": "huge tool output"}},
            {"timestamp": "2026-07-08T01:04:00Z", "type": "response_item", "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "周报功能已完成"}]}},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session.jsonl"
            path.write_text("\n".join(json.dumps(row, ensure_ascii=False) for row in rows), encoding="utf-8")
            item = self.mod.SessionFile("codex", path, dt.datetime.now().astimezone())
            extracted = self.mod.extract_session_text(item)
        self.assertIn("实现周报功能", extracted)
        self.assertIn("周报功能已完成", extracted)
        self.assertNotIn("system rules", extracted)
        self.assertNotIn("private reasoning", extracted)
        self.assertNotIn("huge tool output", extracted)

    def test_extracts_grok_chat_history_without_raw_response(self):
        payload = {
            "chat_history": [
                {"type": "system", "content": "system prompt"},
                {"type": "user", "content": "排查登录故障"},
                {"type": "assistant", "content": "定位为令牌过期"},
                {"type": "tool_result", "content": "large tool result"},
            ],
            "summary": "已修复登录故障",
            "raw_response": "unused raw response" * 100,
        }
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session.json"
            path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
            item = self.mod.SessionFile("grok", path, dt.datetime.now().astimezone())
            extracted = self.mod.extract_session_text(item)
        self.assertIn("排查登录故障", extracted)
        self.assertIn("定位为令牌过期", extracted)
        self.assertIn("已修复登录故障", extracted)
        self.assertNotIn("system prompt", extracted)
        self.assertNotIn("tool result", extracted)
        self.assertNotIn("unused raw response", extracted)

    def test_ignores_grok_transport_and_event_jsonl(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "updates.jsonl"
            path.write_text('{"method":"update","params":{"update":"large duplicate"}}', encoding="utf-8")
            item = self.mod.SessionFile("grok", path, dt.datetime.now().astimezone())
            self.assertEqual(self.mod.extract_session_text(item), "")

    def test_redact_secrets_before_external_request(self):
        text = (
            "Authorization: Bearer abcdefghijklmnop\n"
            "api_key=secret-value\n"
            "mongodb://root:root123456@localhost:27017/app\n"
            "normal work"
        )
        redacted = self.mod.redact_secrets(text)
        self.assertNotIn("abcdefghijklmnop", redacted)
        self.assertNotIn("secret-value", redacted)
        self.assertNotIn("root123456", redacted)
        self.assertIn("mongodb://root:[REDACTED]@localhost", redacted)
        self.assertIn("normal work", redacted)

    def test_openai_request_and_response(self):
        config = self.mod.ApiConfig(
            api_format="openai",
            api_url="https://example.test/v1/chat/completions",
            api_key="test-secret",
            model="test-model",
            max_tokens=1000,
            timeout_seconds=30,
        )
        completed = subprocess.CompletedProcess(
            args=[], returncode=0,
            stdout=json.dumps({"choices": [{"message": {"content": "摘要"}}]}),
            stderr="",
        )
        with mock.patch.object(self.mod.subprocess, "run", return_value=completed) as run:
            result = self.mod.call_ai(config, "system", "user")

        self.assertEqual(result, "摘要")
        args = run.call_args.args[0]
        body = json.loads(run.call_args.kwargs["input"])
        self.assertIn("Authorization: Bearer test-secret", args)
        self.assertEqual(body["model"], "test-model")
        self.assertEqual(body["messages"][1]["content"], "user")

    def test_anthropic_request_and_response(self):
        config = self.mod.ApiConfig(
            api_format="anthropic",
            api_url="https://example.test/v1/messages",
            api_key="test-secret",
            model="test-model",
            max_tokens=1000,
            timeout_seconds=30,
        )
        completed = subprocess.CompletedProcess(
            args=[], returncode=0,
            stdout=json.dumps({"content": [{"type": "text", "text": "摘要"}]}),
            stderr="",
        )
        with mock.patch.object(self.mod.subprocess, "run", return_value=completed) as run:
            result = self.mod.call_ai(config, "system", "user")

        self.assertEqual(result, "摘要")
        args = run.call_args.args[0]
        body = json.loads(run.call_args.kwargs["input"])
        self.assertIn("x-api-key: test-secret", args)
        self.assertIn("anthropic-version: 2023-06-01", args)
        self.assertEqual(body["system"], "system")

    def test_api_failure_does_not_echo_key_from_response(self):
        config = self.mod.ApiConfig(
            api_format="openai",
            api_url="https://example.test/v1/chat/completions",
            api_key="test-secret",
            model="test-model",
        )
        completed = subprocess.CompletedProcess(
            args=[], returncode=22,
            stdout='{"api_key":"leaked-secret-value","error":"denied"}', stderr="",
        )
        with mock.patch.object(self.mod.subprocess, "run", return_value=completed):
            with self.assertRaises(RuntimeError) as raised:
                self.mod.call_ai(config, "system", "user")
        self.assertNotIn("leaked-secret-value", str(raised.exception))

    def test_request_uses_utf8_bytes_for_emoji_content(self):
        config = self.mod.ApiConfig(
            api_format="openai",
            api_url="https://example.test/v1/chat/completions",
            api_key="test-secret",
            model="test-model",
        )
        completed = subprocess.CompletedProcess(
            args=[], returncode=0,
            stdout=json.dumps({"choices": [{"message": {"content": "摘要✨"}}]}).encode(),
            stderr=b"",
        )
        with mock.patch.object(self.mod.subprocess, "run", return_value=completed) as run:
            result = self.mod.call_ai(config, "system", "包含 Emoji ✨")
        self.assertEqual(result, "摘要✨")
        self.assertIsInstance(run.call_args.kwargs["input"], bytes)
        self.assertNotIn("text", run.call_args.kwargs)

    def test_timeout_error_never_contains_api_key(self):
        config = self.mod.ApiConfig(
            api_format="openai",
            api_url="https://example.test/v1/chat/completions",
            api_key="exposed-test-secret",
            model="test-model",
        )
        timeout = subprocess.TimeoutExpired(
            cmd=["curl", "-H", "Authorization: Bearer exposed-test-secret"], timeout=1
        )
        with mock.patch.object(self.mod.subprocess, "run", side_effect=timeout):
            with self.assertRaises(RuntimeError) as raised:
                self.mod.call_ai(config, "system", "user")
        self.assertNotIn("exposed-test-secret", str(raised.exception))

    def test_transient_curl_receive_error_is_retried(self):
        config = self.mod.ApiConfig(
            api_format="openai",
            api_url="https://example.test/v1/chat/completions",
            api_key="test-secret",
            model="test-model",
            retries=1,
        )
        failed = subprocess.CompletedProcess(
            args=[], returncode=56,
            stdout=b"", stderr=b"curl: (56) schannel: missing close_notify",
        )
        succeeded = subprocess.CompletedProcess(
            args=[], returncode=0,
            stdout=json.dumps({"choices": [{"message": {"content": "摘要"}}]}).encode(),
            stderr=b"",
        )
        with mock.patch.object(
            self.mod.subprocess, "run", side_effect=[failed, succeeded]
        ) as run, mock.patch.object(self.mod.time, "sleep"):
            result = self.mod.call_ai(config, "system", "user")
        self.assertEqual(result, "摘要")
        self.assertEqual(run.call_count, 2)

    def test_console_is_reconfigured_to_utf8(self):
        stdout = mock.Mock()
        stderr = mock.Mock()
        self.mod.configure_console_encoding(stdout, stderr)
        stdout.reconfigure.assert_called_once_with(encoding="utf-8", errors="replace")
        stderr.reconfigure.assert_called_once_with(encoding="utf-8", errors="replace")

    def test_cli_refuses_to_read_without_confirmation(self):
        completed = subprocess.run(
            [sys.executable, str(SCRIPT), "--agents", "codex"],
            text=True,
            encoding="utf-8",
            errors="replace",
            capture_output=True,
        )
        self.assertEqual(completed.returncode, 2)
        self.assertIn("未确认", completed.stderr)

    def test_prompt_eof_is_treated_as_no_confirmation(self):
        with mock.patch.object(self.mod.sys.stdin, "isatty", return_value=True), mock.patch(
            "builtins.input", side_effect=EOFError
        ):
            result = self.mod.main(["--agents", "codex"])
        self.assertEqual(result, 2)

    def test_yes_flag_accepts_prior_explicit_confirmation(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(
                self.mod, "parse_agent_paths", return_value={"codex": Path(tmp)}
            ):
                result = self.mod.main(["--agents", "codex", "--yes"])
        self.assertEqual(result, 3)

    def test_summary_cache_resumes_chunks_after_final_call_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session_path = root / "session.jsonl"
            session_path.write_text("fixture", encoding="utf-8")
            item = self.mod.SessionFile("codex", session_path, dt.datetime.now().astimezone())
            config = self.mod.ApiConfig(
                api_format="openai",
                api_url="https://example.test/v1/chat/completions",
                api_key="test-secret",
                model="test-model",
            )
            cache_path = root / "progress.json"

            def fail_only_final(_config, _system, prompt):
                if "请合并以下" in prompt:
                    raise RuntimeError("final failed")
                return "chunk summary"

            with mock.patch.object(self.mod, "select_session_files", return_value=[item]), mock.patch.object(
                self.mod, "extract_session_text", return_value="x" * 1500
            ), mock.patch.object(self.mod, "call_ai", side_effect=fail_only_final):
                with self.assertRaises(RuntimeError):
                    self.mod.summarize_sessions(
                        [item], config, 1000,
                        dt.datetime(2026, 7, 4).astimezone(),
                        dt.datetime(2026, 7, 10).astimezone(),
                        cache_path=cache_path,
                        max_workers=2,
                    )
            self.assertTrue(cache_path.exists())

            with mock.patch.object(self.mod, "select_session_files", return_value=[item]), mock.patch.object(
                self.mod, "extract_session_text", return_value="x" * 1500
            ), mock.patch.object(
                self.mod,
                "call_ai",
                return_value=(
                    "## 1、本周工作内容\n- 内容\n\n"
                    "## 2、遇到的问题\n- 问题\n\n"
                    "## 3、下周计划\n- 计划"
                ),
            ) as call:
                report = self.mod.summarize_sessions(
                    [item], config, 1000,
                    dt.datetime(2026, 7, 4).astimezone(),
                    dt.datetime(2026, 7, 10).astimezone(),
                    cache_path=cache_path,
                    max_workers=2,
                )
            self.assertIn("## 3、下周计划", report)
            self.assertEqual(call.call_count, 1)
            self.assertFalse(cache_path.exists())

    def test_incomplete_final_report_keeps_summary_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            session_path = root / "session.jsonl"
            session_path.write_text("fixture", encoding="utf-8")
            item = self.mod.SessionFile("codex", session_path, dt.datetime.now().astimezone())
            config = self.mod.ApiConfig(
                api_format="openai", api_url="https://example.test/v1/chat/completions",
                api_key="test-secret", model="test-model",
            )
            cache_path = root / "progress.json"
            responses = ["chunk summary", "## 1、本周工作内容\n- truncated"]
            with mock.patch.object(self.mod, "select_session_files", return_value=[item]), mock.patch.object(
                self.mod, "extract_session_text", return_value="x" * 1000
            ), mock.patch.object(self.mod, "call_ai", side_effect=responses):
                with self.assertRaisesRegex(RuntimeError, "结构不完整"):
                    self.mod.summarize_sessions(
                        [item], config, 1000,
                        dt.datetime(2026, 7, 4).astimezone(),
                        dt.datetime(2026, 7, 10).astimezone(),
                        cache_path=cache_path,
                        max_workers=1,
                    )
            self.assertTrue(cache_path.exists())

    def test_normalizes_leader_summary_to_plain_short_text(self):
        raw = (
            "## 本周工作内容\n"
            "- 项目：HR2.4门店配置及接口修复完成；AI测试迁移；待用户确认\n"
            "## 遇到的问题\n"
            "| 问题 | 状态 |\n"
            "- 问题：金融小程序Excel及车型数错误已修正，本机无psql导致数据库脚本无法执行\n"
            "## 下周计划\n"
            "- 金融系统：开发客户画像"
        )
        result = self.mod.normalize_leader_summary(raw)
        self.assertIn("本周工作内容", result)
        self.assertIn("遇到的问题", result)
        self.assertIn("下周计划", result)
        self.assertNotRegex(result, r"(?m)^[#*|\-]")
        self.assertNotIn("**", result)
        self.assertNotIn("`", result)
        self.assertIn("1、HR2.4门店配置及接口修复完成", result)
        self.assertNotIn("项目：", result)
        self.assertNotIn("待用户…", result)
        self.assertIn("1、金融小程序Excel及车型数错误已修正", result)
        self.assertNotIn("…", result)
        item_lines = [line for line in result.splitlines() if re.match(r"^\d+、", line)]
        self.assertTrue(item_lines)
        self.assertTrue(all(len(line.split("、", 1)[1]) <= 30 for line in item_lines))

    def test_leader_from_cli_writes_txt_without_scanning_sessions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            detailed = root / "weekly-report-2026-07-10.md"
            detailed.write_text("## 1、本周工作内容\n详细内容", encoding="utf-8")
            leader = root / "leader.txt"
            config = self.mod.ApiConfig(
                api_format="openai", api_url="https://example.test/v1/chat/completions",
                api_key="test-secret", model="test-model",
            )
            plain = "本周工作内容\n1、HR系统：完成接口修复\n\n遇到的问题\n1、历史数据：待确认\n\n下周计划\n1、金融系统：开发画像"
            with mock.patch.object(
                self.mod, "load_api_config", return_value=(config, 12000)
            ), mock.patch.object(
                self.mod, "generate_leader_summary", return_value=plain
            ), mock.patch.object(self.mod, "scan_sessions") as scan:
                result = self.mod.main([
                    "--leader-from", str(detailed),
                    "--leader-output", str(leader),
                    "--yes",
                ])
            self.assertEqual(result, 0)
            self.assertEqual(leader.read_text(encoding="utf-8"), plain + "\n")
            scan.assert_not_called()

    def test_skill_requires_confirmation_and_discloses_external_transfer(self):
        content = SKILL.read_text(encoding="utf-8")
        self.assertTrue(content.startswith("---\nname: weekly-report\n"))
        self.assertIn("明确确认", content)
        self.assertIn("第三方 AI 接口", content)
        self.assertIn("--yes", content)

    def test_env_example_supports_both_api_formats_without_a_secret(self):
        content = ENV_EXAMPLE.read_text(encoding="utf-8")
        for key in (
            "AI_API_FORMAT", "AI_API_URL", "AI_API_KEY", "AI_MODEL",
            "AI_MAX_TOKENS", "AI_TIMEOUT_SECONDS", "AI_CHUNK_CHARS",
        ):
            self.assertIn(f"{key}=", content)
        self.assertIn("openai", content)
        self.assertIn("anthropic", content)
        self.assertNotRegex(content, r"sk-[A-Za-z0-9]{12,}")

    def test_openai_yaml_has_required_interface_fields(self):
        content = OPENAI_YAML.read_text(encoding="utf-8")
        self.assertIn('display_name: "Weekly Report"', content)
        self.assertIn("$weekly-report", content)


if __name__ == "__main__":
    unittest.main()
