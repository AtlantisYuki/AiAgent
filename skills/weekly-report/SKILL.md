---
name: weekly-report
description: Use when a user wants to summarize work completed during the current Saturday-to-Friday settlement week from local Codex, Claude Code, Grok, Gemini, or other AI Agent session files.
---

# Weekly Report

从用户确认的 AI Agent Session 中生成中文周报。Session 内容会发送到用户配置的第三方 AI 接口；必须先披露并获得明确确认。

## 工作流

1. 先运行发现模式，不读取 Session 内容：

   ```powershell
   python scripts/generate_weekly_report.py --discover
   ```

2. 向用户显示周六至本周五的统计范围、Agent 及目录状态，并询问：

   > 是否确认统计 `YYYY-MM-DD ～ YYYY-MM-DD`，Codex、Claude Code、Grok、Gemini 下的所有任务？相关会话内容将发送至已配置的第三方 AI 接口进行总结。

3. 允许用户增删 Agent 或通过 `--session-path agent=路径` 补充来源。未获得明确确认时停止；不得读取 Session 内容、不得调用第三方接口。
4. 确认后运行：

   ```powershell
   python scripts/generate_weekly_report.py --yes
   ```

   仅在当前对话已取得明确确认后使用 `--yes`；直接运行脚本时仍须在交互式终端输入 `yes`。

## 配置

将 `.env.example` 复制为 `.env` 并填写接口配置。支持 `AI_API_FORMAT=openai` 和 `AI_API_FORMAT=anthropic`；`AI_API_URL` 必须是完整请求地址。

不要读取、展示或提交用户的 `.env`。脚本自行加载配置，并以环境变量覆盖同名值。Session 文件只读；脚本会排除 `.env`、常见凭证文件、二进制文件，并对文本中的常见密钥模式脱敏。

## 汇总规则

- 按文件最后修改时间筛选当前结算周；周期为上周六 `00:00` 至本周五，若尚未到周五结束则截止当前时间。
- 合并跨 Agent 的重复任务，按项目归类。
- 跨周任务标注“本周进展 / 其他时间线 / 当前状态”。没有明确数字时不臆造百分比。
- 只写 Session 中有证据的内容；缺少问题或计划时写“Session 中未发现可确认的信息”。
- 输出必须包含“1、本周工作内容”“2、遇到的问题”“3、下周计划”。
- 保留详细 Markdown，同时生成无 Markdown 标记的领导简述 TXT；每项约 20 字，最多 30 字。

## 常用参数

| 参数 | 用途 |
|---|---|
| `--agents codex,claude` | 只统计指定 Agent |
| `--session-path name=PATH` | 覆盖或增加 Session 目录 |
| `--env-file PATH` | 指定接口配置文件 |
| `--output PATH` | 指定 Markdown 输出位置 |
| `--leader-output PATH` | 指定领导简述 TXT 输出位置 |
| `--leader-from PATH` | 从现有详细周报单独生成领导简述版 |

若周期内无 Session，不调用接口。接口失败时报告错误，不生成伪完整周报。
