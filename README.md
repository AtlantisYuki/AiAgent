# AI 辅助开发工作流

本仓库提供 `software-dev-process` skill，以文档先行、决策回写和验证证据驱动软件开发流程。

## 新机器一键初始化（脚本驱动 / 可让 AI 自动执行）

本仓库采用**单一事实源 + 极薄特化隔离**架构：
- **用户级共享正文**统一落在 `~/.agents/AGENTS.md`，**通用 Skills** 统一落在 `~/.agents/skills/`；
- **项目级共享正文**统一落在 `<repo>/.agents/AGENTS.md`（默认走 B1 模式：项目根放纯指针软链 `AGENTS.md → .agents/AGENTS.md`，不混入任何单工具特化词）；
- 各 CLI 的 Hook、MCP、Settings 与专属特化规则仍放在各自独立目录，互不污染。

换新机器 clone 本仓库后，可直接运行脚本（建议先加 `-DryRun` 预览），或直接让任意 Agent 读取本 `README.md` 后代为执行：

```powershell
# 1. 用户级初始化（-Agent 可选 all / agy / codex / claude / grok）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bootstrap_user.ps1 -Agent all -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bootstrap_user.ps1 -Agent all

# 2. 业务项目级初始化（默认 B1 建根软链 AGENTS.md -> .agents/AGENTS.md；加 -NoRootAgentsSymlink 切 B2）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/init_project.ps1 -ProjectRoot D:\path\to\project -Agent all -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/init_project.ps1 -ProjectRoot D:\path\to\project -Agent all
```

> **新机器敏感配置与二进制提醒**：仓库内已排除本地密钥、缓存和预编译二进制；部署到新机器后如使用以下 Skill，需单独补齐：
> - `grok-search`：运行 `~/.agents/skills/grok-search/configure.ps1` 或按 `config.example.json` 创建 `config.json`；
> - `weekly-report`：按 `~/.agents/skills/weekly-report/.env.example` 创建 `.env`；
> - `fast-code`：按 `bin/.env.example` 配置 `bin/.env` 并放入对应平台二进制（如 `bin/fast-code-windows-amd64.exe`）。

## 提示词目录

- `repository/AGENTS.md`：项目级（软件开发）模板，由 `init_project.ps1` 初始化为具体项目的 `.agents/AGENTS.md`。含任务路由细化、工具能力与三工具并行检索降级、数据备份与本地真实环境验收、项目知识库及 SDLC 接入。
- `user/AGENTS.md`：用户级共享正文（跨 Codex / Claude Code / Grok / Antigravity 通用），由 `bootstrap_user.ps1` 同步至 `~/.agents/AGENTS.md`。含交互、安全底线（含禁止未经许可杀进程）、粗路由、登记指针与 CodeGraph 说明；不写单工具特化或软开工具表。
- `user/GEMINI.md`：Antigravity（`agy`）薄入口模板（部署至 `~/.gemini/GEMINI.md`），首行通过 `@[User Rules](~/.agents/AGENTS.md)` 内联共享正文，下方仅保留 AGY 专属配置（高风险任务 Carbon / Neon 模型分工、通用 Skills 目录说明）。
- `user/CLAUDE.md`：Claude Code 薄入口模板（部署至 `~/.claude/CLAUDE.md`），通过 `@~/.agents/AGENTS.md` 内联共享正文。

业务项目中的 `.agents/AGENTS.md` 从仓库根到当前工作目录逐层累积生效，仅在规则冲突时由更近层级覆盖。本仓库本身不维护业务形态的 `.agents/AGENTS.md`，分发模板只放在 `user/` 与 `repository/`。

> **个性化提示**：`user/AGENTS.md` 包含个人交互偏好（如回复开头风格），如供他人复用或公开 fork，可按需自行调整第 1 节。

## Skills 清单与原始来源

`skills/` 目录同时托管本仓库自研主 Skill 与个人常用的第三方 Skill 本地快照（均已清理密钥、缓存与预编译大二进制），以便换机时由 `bootstrap_user.ps1` 一次性同步到 `~/.agents/skills/`。第三方 Skill 版权与许可证均归原仓库作者所有，如需更新请以上游原始地址为准：

| Skill | 类型 | 用途简介 | 原始地址 / 来源 |
| :--- | :--- | :--- | :--- |
| `software-dev-process` | 本仓库自研 | 核心 SDLC 工作流（聚合文档、确定性状态、评审闭环、四端 SessionStart Hook、AI 登记与回退） | 本仓库（内置 Grill 兼容协议参考 [`mattpocock/skills`](https://github.com/mattpocock/skills)） |
| `codegraph` | 本地适配 | 本地 CodeGraph 建图、符号源码、调用链与影响面分析 | 上游工具：[`colbymchenry/codegraph`](https://github.com/colbymchenry/codegraph) |
| `domain-modeling` | 第三方快照 | 维护领域模型、统一语言（`CONTEXT.md`）与架构决策记录（ADR） | [`mattpocock/skills`](https://github.com/mattpocock/skills)（`skills/engineering/domain-modeling`） |
| `fast-code` | 自研 / 内部配套 | 结合配置中心 MCP 或当前会话生成 QueryPlan，由 Go 引擎高速检索代码库 | 自研配套 Skill（需配合本地 `fast_code` Go 二进制使用） |
| `find-skills` | 第三方快照 | 通过 `npx skills` 与开放生态目录检索和安装 Agent Skills | [`vercel-labs/skills`](https://github.com/vercel-labs/skills) / [skills.sh](https://skills.sh/) |
| `git-commit-helper` | 自用通用 | 按提交历史与 Conventional Commits / GitMoji 风格生成 Git Commit 信息 | 本地自用 Skill |
| `graphify` | 第三方快照（v0.9.92） | 将代码、文档与多模态目录构建为可查询知识图谱并支持 query / path / explain | [`safishamsi/graphify`](https://github.com/safishamsi/graphify) |
| `grill-with-docs` | 第三方快照 | 持续追问压测设计方案并同步沉淀术语表与 ADR | [`mattpocock/skills`](https://github.com/mattpocock/skills)（`skills/engineering/grill-with-docs`） |
| `grilling` | 第三方快照 | 针对计划、决策或想法逐分支深度追问，直至达成共识 | [`mattpocock/skills`](https://github.com/mattpocock/skills)（`skills/productivity/grilling`） |
| `grok-search` | 第三方快照（含配置示例） | 通过兼容 OpenAI 的 Grok 接口执行实时联网检索并输出结构化 JSON | [`Frankieli123/grok-skill`](https://github.com/Frankieli123/grok-skill) |
| `powercontext-project-context` | 第三方快照（v1.4.0，含本地说明） | PowerContext 项目记忆检索、保存、盘点、交接与候选审查 | [`oceanbase/powercontext`](https://github.com/oceanbase/powercontext) |
| `pua` | 第三方快照（MIT） | 任务卡壳或多次失败时强制切换思路、补齐排查与验证闭环 | [`tanweai/pua`](https://github.com/tanweai/pua) |
| `weekly-report` | 本人自研 | 从本地多 Agent（Codex / Claude Code / Grok / Gemini）Session 汇总结算周中文周报与领导简述 | 本地自研 Skill |

## 核心流程

```text
design-1：在 001-设计文档完成概要层级 → 有疑问时 grill → 决策回写 → 定稿
design-2：在同一设计文档补齐详细层级 → 有疑问时 grill → 决策回写 → 定稿
implement：002-施工文档初稿 → 强制 grill 压测 → 计划/执行/文件改动同文维护
test：003-测试文档内维护风险用例 → 执行证据 → 结论 → 待关闭
close：前置门禁／未测试二次确认 → 文档收口 → AI 登记 → 知识沉淀 → 已关闭
```

辅助入口：

- `sdlc-debug`：必须显式调用；只在 `Debug排查记录.md` 维护取证、决定、修改和验证，不补建标准设计/施工文档。
- `sdlc-script`：必须显式调用；只在 `脚本任务.md` 维护计划、脚本、执行和验证，中高风险强制评审，生产执行独立授权。
- `sdlc-solo`：只串联 `design → implement → test → close` 标准流程，在低风险可逆决策边界内自动推进，不处理 Debug 或 Script。
- `sdlc-close`：正常路径在前置流程和测试完成后关闭；测试完全未执行时，警告风险并在用户二次确认后例外关闭。
- `sdlc-history`：查询 PostgreSQL/MySQL 或降级 SQLite 登记，不生成开发文档。

## 使用方式

在 Codex、Claude Code、Grok 或 Antigravity（`agy`）中显式提及 skill 和入口，例如：

```text
Use $software-dev-process with sdlc-design-1 for docs/my-task.
Use $software-dev-process with sdlc-implement for docs/my-task.
Use $software-dev-process with sdlc-debug in diagnose mode.
Use $software-dev-process with sdlc-close for docs/my-task.
```

Antigravity CLI 中也可通过 `/software-dev-process` 触发，或按阶段切换模型（高风险任务在 `design-1/2` 前切 `/model` 至 Gemini 4 Carbon，`implement/test` 前切回 Gemini 4 Neon）。

`grill-with-docs` 已安装时优先显式调用它；未安装时，skill 使用内置兼容协议，仍保持一次一个问题、事实自行查证、决定即时回写、ADR/glossary 沉淀和待确认项归零等门禁。

## 结构

```text
repository/AGENTS.md              # 项目级共享提示词模板（初始化为 <repo>/.agents/AGENTS.md）
user/AGENTS.md                    # 用户级共享提示词正文（部署为 ~/.agents/AGENTS.md）
user/GEMINI.md                    # Antigravity 用户级薄入口（@[User Rules](~/.agents/AGENTS.md) + AGY 特化）
user/CLAUDE.md                    # Claude Code 用户级薄入口（@~/.agents/AGENTS.md）
scripts/bootstrap_user.ps1        # 新机器/单工具用户级一键初始化（规则 + ~/.agents/skills + hooks）
scripts/init_project.ps1          # 业务项目级一键初始化（.agents/AGENTS.md + B1 根软链 + 隔离入口）
skills/
├── software-dev-process/         # 主 SDLC Skill（入口、references、assets、scripts、agents）
└── <其他通用 skills>/            # 本机个性化与常用通用 skills 备份（已排除密钥/缓存/大二进制）
```

阶段完成不能仅根据文件存在判断。必须同时校验主文档状态、未确认项、评审决策回写和验证证据。

未执行测试的关闭不生成虚假测试报告；`status.md` 与 `summary.md` 必须记录未测试事实、风险和用户二次确认。此时 `100%` 仅表示流程已经关闭，不表示质量验证通过。

## 确定性任务状态

每个新任务使用 `docs/[任务目录]/onlyAI/task-state.json` 作为工作流、阶段、门禁和进度的机器事实源，`workflow` 区分 `standard / debug / script`，`status.md` 由状态脚本投影为面向人的视图并保留状态日志。Schema v3 还记录评审证据、Debug 授权模式、Script 风险/环境/生产批准、阶段结论证据和 Close 收口结果。阶段切换、评审、未确认项、施工任务、测试结论和 Close 都通过 `scripts/task_state_core.py` 的专用命令提交；旧任务先从 `status.md` 迁移并复核，v1/v2 机器状态由脚本兼容升级，不能用手工改字段绕过门禁。

状态脚本要求 Implement 完成 Grill 并记录证据后才能进入 `ready`，施工任务完成和测试通过也必须附实际验证证据。未测试关闭使用一次性确认 token；`close-request` 到 `close-confirm` 之间工作树变化会使确认失效，用户确认后以明确留痕为准，不再追加指纹复检。Close 只有在 summary、AI 登记和知识沉淀结果均记录终态与证据后才能完成。

## AI 登记后端

登记脚本优先读取项目 `docs/ai-register.json`，使用 PostgreSQL 或 MySQL；配置、驱动或连接不可用时降级到项目 `docs/ai-register.db`。配置模板位于 `skills/software-dev-process/assets/ai-register.config.example.json`，密码直接写在 JSON 的 `password` 字段中。

所有后端统一记录 session、任务目录、工具、模型、Git 分支、已完成任务和进度。`sdlc-close` 负责最终同步为 `100%`。

批准进入 SDLC 仅授权维护任务文档、AI 登记数据和 Close 阶段的知识沉淀同步，不授权业务数据库写入、迁移或生产执行；这些操作仍需单独明确批准。

## 验证

```powershell
python -m unittest discover -s ai_test -p "test_*.py"
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_codex_session_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_install_codex_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_claude_session_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_install_claude_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_grok_session_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_install_grok_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_agy_session_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_install_agy_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ai_test/test_bootstrap_and_init.ps1
```

SessionStart hook 单独安装（`bootstrap_user.ps1` 默认会自动调用对应安装脚本）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File skills/software-dev-process/scripts/install_codex_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File skills/software-dev-process/scripts/install_claude_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File skills/software-dev-process/scripts/install_grok_hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File skills/software-dev-process/scripts/install_agy_hook.ps1
```

Skill 元数据可使用 Codex 自带 `skill-creator/scripts/quick_validate.py` 校验。
