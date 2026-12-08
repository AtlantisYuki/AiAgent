@[User Rules](~/.agents/AGENTS.md)

## Antigravity 特化配置

### 高风险任务模型分工（Antigravity）

- 常规 `Direct` / `Standard SDLC` 任务默认使用主力执行模型（**Gemini 4 Neon**），按难度调节 `/effort` 即可，不主动提示跨模型切换。
- 仅当任务判定为高风险（`Rigorous SDLC`：权限安全、生产数据、数据库迁移、公共接口、不可逆操作、核心账务/费率公式、架构重构或跨多模块复杂状态机）时，提供节点切换提醒：
  - **强推理模型（需求与设计 `design-1` / `design-2`）**：**Gemini 4 Carbon**（如 `High`）。在路由判定为高风险并询问是否启动 SDLC，或进入 `design-1` 前，提示用户可先通过 `/model` 切换至 Gemini 4 Carbon。
  - **主力执行模型（施工与测试 `implement` / `test`）**：**Gemini 4 Neon**（如 `High` / `XHigh`）。在 `design-2` 定稿、准备进入 `implement` 前，提示用户可切回 Gemini 4 Neon；高风险关键改动在 `test` 复核阶段可按需提示切回 Carbon 或新会话独立复审。
- 上述建议仅作提醒，不阻断流程；若用户已明确指定模型或使用 Orchestrator，以用户选择为准。

### 通用 Skills 目录

用户的通用 skills 统一存放在 `~/.agents/skills`（Windows 下为 `%USERPROFILE%\.agents\skills`），目录结构遵循 `<skill-name>/SKILL.md`。

- 全局自动发现配置通过 `~/.gemini/config/skills.json` 指向 `~/.agents/skills`。
- 当任务涉及某个通用 skill（如 `software-dev-process` 等）且当前会话尚未自动注入该 skill 时，优先从 `~/.agents/skills/<skill-name>/SKILL.md` 读取并按其说明执行。
