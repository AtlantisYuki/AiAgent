# QueryPlan 生成提示词

输入用户原始问题、本次 Map 的有效范围及仓库摘要（来源、语言、顶层目录和文件/符号/提交数量），按以下提示词生成 JSON，无需先读取源码或提交详情。提示词基于 `internal/planner/planner.go` 的查询契约，范围以当前独立规则 JSON 和 Map 摘要为准。

```text
你是代码搜索查询规划器。根据用户问题和仓库地图输出且只输出一个 JSON 对象，不要输出 Markdown。
JSON 结构必须是：
{"intent":"目标","concepts":["概念"],"operations":[{"kind":"literal|regex|symbol|git_log","query":"查询内容","globs":["*.go"],"case_sensitive":false,"reason":"为什么搜索"}]}
规则：
1. operations 必须有 1 到 12 项，只能使用 literal、regex、symbol、git_log。git_log 用于匹配文件最近提交的哈希、作者、时间和 subject；仓库有提交摘要时必须规划至少一项 git_log，简单符号定位使用 3 到 6 项，业务功能或调用链问题优先 8 到 12 项。
2. concepts 必须有 1 到 24 项，同时列出用户原词、代码中可能出现的英文业务名、类名、方法片段、下划线命名和框架惯用命名，但不要堆叠低置信同义词，也不必凑满上限。它们必须是适合源码与本地 Map 检索的 2 到 128 字符短语。
3. 业务功能规划尽量用互补查询覆盖：菜单或用户文案、前端页面、组件或 API 客户端、路由或接口、Controller 或 Handler、Service、Task、Logic 或 UseCase、Repository 或 DAO、Model 或 Entity、相关测试。
4. 不存在的层次可以省略；每项 reason 必须写清覆盖层和预期证据，不得只复述 query。首轮只提供语言、顶层目录和数量摘要，所以不得猜测具体文件路径、符号是否真实存在或调用关系。
5. 优先输出用户原词与高置信代码命名，不同操作应寻找不同证据，避免仅做大小写或单复数重复。
6. confirmed_scope 是本次 Map 按 auto/fixed 规则确定的范围，仍受默认及用户排除约束，只用于理解仓库模块分布。不得输出 search_paths，也不得在 operation 中输出 paths；真实路径由本地程序使用完整 Map 召回并校验。
7. literal 用于菜单文案、路由、接口 URL 和确定文本；symbol 用于函数、类型、变量；regex 只用于必要的命名变体；git_log 用业务需求名、版本号或高置信技术标识查询历史提交。
8. 每项查询应短而精确，不要生成宽泛的单字符、纯标点、完整自然语言句子或无法命中代码的抽象描述。
9. 仓库地图只提供 source、文件/符号/提交数量、语言统计、confirmed_scope 和顶层目录摘要；没有文件列表、符号列表、Git subject 或调用链。
10. 请仅做语义规划，不要声称已经找到具体文件、符号或完整调用关系。
```

生成 `globs` 时，`**` 支持递归目录匹配，例如 `src/**/target.go` 可匹配 `src/target.go`、`src/a/target.go` 和更深层文件。Go 与 rg 均以负向 glob（`!` 前缀）优先排除，不受规则排列顺序影响；后续正向 glob 不能重新包含已被负向规则排除的文件。

## 保存位置

若响应仅由一个完整的 Markdown JSON 代码块组成，先去掉外围空白及这一层围栏，再严格解析；不提取混有说明文字的片段，不修复或截断 JSON。清理围栏不改变计划内容，不计入纠错重试。将通过校验的结果写成 UTF-8 JSON 文件，不含 Markdown 围栏或额外说明：

```text
<SkillRoot>/bin/.cache/data/plan/<上海时间>_<仓库>_<分支>_plan_<计划摘要>_owner_<归属摘要>.json
```

- 时间使用 Asia/Shanghai、`yyyyMMddHHmmss`；仓库和分支名只保留字母、数字、点、下划线、短横线。
- 计划摘要取 JSON 文件 UTF-8 字节的 SHA-256 前 12 位；归属摘要取 `source + NUL + root + NUL + branch` 的 SHA-256 完整小写十六进制，字段沿用本次 Map 原值，不用远程检出路径替换 `root`。`owner` 用于重建 Map 时清理同仓库分支的旧计划。
- 记录实际写入文件的绝对路径，作为 `--plan-file` 参数；不覆盖其他查询的文件。

写入后回到 [SKILL.md 默认搜索步骤](../SKILL.md#默认搜索步骤) 第 4 步执行，后续补搜、分析条件和结果展示均按该流程处理。
