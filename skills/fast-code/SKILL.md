---
name: fast-code
description: 使用 fast_code 为本地目录或远程 Git 仓库建立或复用 Map，配置中心存在可调用的 fast-code AI 时通过 MCP 生成查询计划，否则由当前会话规划，再用 Go 引擎定位业务代码、接口和符号。
---

# Fast Code

默认流程：判定检索类型 → 检测配置中心 MCP 并发现 AI → 检查 Map → 生成并校验计划 → Go 搜索 → 报告来源与结果。仅有本地第三方 AI 配置不触发直接模型调用。默认最多返回 150 条证据，每项查询默认最多召回 150 条；可用 `--top-k` 和 `--max-per-operation` 分别调整。不追加会话源码分析或第三方第二轮分析。

## 入口检查

QueryPlan 的 `concepts` 为 1–24 项，`operations` 为 1–12 项；先清理完整 JSON 围栏再校验，细则见 [MCP 规划流程](references/mcp-query-plan.md)。保存给 `--plan-file` 的文件必须是纯 JSON。

- 探索业务功能、相似实现或调用链时，必须先执行下述规划来源分流。已知文件名不代表已经理解业务上下文，不能据此跳过探索流程。任务仅为已核实位置的精确定位时，可按“精确路径”直接搜索；用户明确指定规划来源或禁止外部模型时遵从用户选择。
- 检测“安装了 config_center MCP”以当前会话的工具目录或工具发现结果为依据：确认工具来自该连接，并查找 `list_ai_configs` 与 `call_ai`，不硬编码命名空间。有工具发现能力时先查询可用工具；仅有 Skill 目录或历史安装记录不能证明连接可用，不读取客户端凭证文件来探测。
- 检测到两个工具后，必须实际发现 `fast-code` 配置，再决定规划来源；不能未经查询就声称未配置或不可调用。同一任务可复用已确认的发现结果，连接或权限变化时重新发现。

## 规划来源分流

需要生成查询计划时，先检查当前连接是否提供配置中心的 `list_ai_configs` 和 `call_ai`。用 `list_ai_configs` 查询 `fast-code`，按返回的 `name == "fast-code"` 精确匹配，并确认 `enabled == true`、`can_call == true`；有分页时继续查询，不能把模糊匹配当成命中。同一任务复用已确认结果，连接或权限变化时重新发现。

- 存在可调用的 `fast-code` AI：必须读取 [MCP 规划流程](references/mcp-query-plan.md)，调用 `call_ai` 由配置中心生成 QueryPlan，校验并保存后沿用 `--plan-file` 执行；不能直接改由当前会话生成计划。MCP 负责规划，本地程序负责建图和搜索。
- 工具未提供，或列表成功返回但没有可调用的精确匹配：简要说明原因，使用下文原有的当前会话规划流程。只说明“当前连接不可用”，不推断服务端全局不存在配置。
- 发现或调用报错：报告实际错误，不能视为“没有配置”而静默切换。按 MCP 参考中的失败规则处理。

用户明确指定当前会话规划、不调用外部模型或其他规划来源时，优先遵守其选择。已核实的精确路径定位仍按“精确路径”章节直接搜索，不额外调用 AI。AI 配置发现使用 `list_ai_configs`，不是 Skill 配置分组映射 `list_skill_configs`；无需读取 API Key、模型地址或真实 `.env`。

## 调用入口

使用本 Skill 的平台脚本，自动选择 Windows amd64、Linux amd64/arm64 或 macOS amd64/arm64 原生二进制，并固定工作目录和缓存位置。以下使用常见安装目录，其他位置按本 Skill 的实际路径调整。

Windows PowerShell：

```powershell
$SkillRoot = Join-Path $HOME ".agents\skills\fast-code"
$FastCode = Join-Path $SkillRoot "scripts\fast-code.ps1"
```

Linux / macOS：

```sh
SKILL_ROOT="$HOME/.agents/skills/fast-code"
FAST_CODE="$SKILL_ROOT/scripts/fast-code.sh"
```

macOS 直接执行 `bin/fast-code-darwin-arm64`（Apple Silicon）或 `bin/fast-code-darwin-amd64`（Intel），无需 Docker；不能使用 Linux ELF 代替 macOS Mach-O。缺少对应 bin 时，从 `fast_code` 源码根目录用 `CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags='-s -w' -o skill/bin/fast-code-darwin-arm64 ./cmd/fast_code` 构建；Intel 将架构及输出文件名中的 `arm64` 改为 `amd64`，再同步到已安装 Skill 的 `bin/`。

本地传绝对 `--root`；远程传 `--repo` 和明确的 `--br`。本地不传 `--br`，两种来源不混用。脚本已固定缓存目录，不传 `--cache-dir`。默认 Go 引擎，只有用户指定时才使用 `--search-engine rg`。

## 默认搜索步骤

1. **确定范围并准备 Map。** 首次接手仓库或目标目录缺失时，用 `scope --show` 查看模式和实际范围。新项目默认 auto，旧项目可能迁为 fixed；普通 search 不会把 fixed 自动切成 auto。用户已要求自动发现或搜索整个仓库时，执行 `scope --mode auto`，保留已有排除规则；用户明确固定的边界继续保留。随后执行 `search --map-only --json` 检查 Git/文件指纹并增量刷新，不请求 AI。后续同仓库查询直接复用摘要里的 `scope_mode` 和 scope，无需重复 show。不要用自然语言 search 探测配置。
2. **检查并告知 Map 范围。** 查看 `scope_mode`、实际 scope、`freshness_checked` 和本次构建统计。自动模式会纳入新源码目录；固定模式保持边界。目标被固定范围或排除规则挡住时说明缺口，按“范围与 Map 更新”处理，不把漏搜当成代码不存在。
3. **生成查询计划。** 按“规划来源分流”选择 MCP 或当前会话。MCP 分支执行 [MCP 规划流程](references/mcp-query-plan.md)；当前会话分支读取 [QueryPlan 提示词](references/query-plan.md)，以用户原始问题、确认范围和 Map 摘要为输入，生成 JSON 并保存到其中指定的路径。两种分支均不额外读取源码、符号列表或提交详情，也不将整个 Map 贴入上下文或发给 MCP；具体路径由程序根据完整 Map 召回。
4. **执行计划。** 保留用户原始 `--query`，传入实际文件的绝对路径 `--plan-file`。远程第二次调用使用 `--refresh=false`，固定刚才建图的检出版本。命中不足时按实际证据调整计划，最多两次有变化的补搜。
5. **交付位置并结束。** 对“搜、找、定位某功能/文件/接口”等位置请求，根据返回的文件、行号、片段和证据类型整理结果，不默认追加逐文件核对、读取方法体或分析调用链。路径拼接、归并行号属于结果整理，无需再读源码。

### 何时继续取证

- 命中不足或明显偏题：调整计划补搜；返回路径、行号有矛盾或文件已变化：只核实受影响的位置。先说明具体问题，不把“再确认一下”作为固定步骤。
- 用户任务已包含解释实现、排查问题、修改代码或梳理调用链：由当前会话在本次范围内读取命中位置的必要源码并分析，不额外生成分析 JSON。不要仅因查到多个模块、历史提交或想补充用途说明，就自行扩大为分析任务。
- 只有 Git 提交关联：如实标注为文件级线索，不为凑出代码行号默认展开源码分析；需要代码命中时用相关标识补搜。工具输出被截断时取回完整结果，不能用额外源码扫描代替获取搜索输出。

准备 Map：

```powershell
& $FastCode search --root "D:\workspace\sample-project" --map-only --json
& $FastCode search --repo "ssh://git@example.com:2222/team/sample-project.git" --br main --map-only --json
```

```sh
sh "$FAST_CODE" search --root "/srv/workspace/sample-project" --map-only --json
sh "$FAST_CODE" search --repo "ssh://git@example.com:2222/team/sample-project.git" --br main --map-only --json
```

根据返回的 `map_path` 完成规划，再执行：

```powershell
& $FastCode search --root "D:\workspace\sample-project" --query "库存预警" --plan-file $PlanPath
& $FastCode search --repo "ssh://git@example.com:2222/team/sample-project.git" --br main --refresh=false --query "库存预警" --plan-file $PlanPath
```

```sh
sh "$FAST_CODE" search --root "/srv/workspace/sample-project" --query "库存预警" --plan-file "$PLAN_PATH"
sh "$FAST_CODE" search --repo "ssh://git@example.com:2222/team/sample-project.git" --br main --refresh=false --query "库存预警" --plan-file "$PLAN_PATH"
```

`$PlanPath` / `$PLAN_PATH` 必须指向本次写出的文件。`--plan-file` 跳过二进制内部的两轮第三方 AI，即使附加 `--analyze=true` 也不会调用第二轮；不代表此前没有通过 MCP 调用配置中心 AI。当前会话本身也可能使用远程模型服务，不将这种方式描述为模型完全本地运行。

## 范围与 Map 更新

- 新项目默认 `auto`：每次发现含源码的顶层目录，根目录有源码时范围为 `.`，排除仍有效。`fixed` 只搜索固定目录。旧 `.env` 范围首次迁为固定模式，避免静默扩大；可显式切换 `scope --mode auto`。
- 范围规则保存为 `bin/.cache/data/scope/<身份SHA256>.json`，以本地物理路径或远程来源及分支隔离；`scope --show` 展示模式、路径和实际范围。JSON 校验版本、身份、字段、尾随数据及路径边界，失败保留旧文件。
- Agent 不读取或编辑真实 `.env`。用 `scope --mode auto|fixed`、`--set`、`--include`、`--exclude` 调整范围；`--set` 切为 fixed，`--mode fixed` 固定最近一次发现结果，首次则发现后固定。`--exclude src/generated` 持久排除该子树，允许未来目录；同次 exclude 优先，后续 include 同一路径可撤销旧排除。路径不支持 glob；排除大小写不敏感。下一次搜索自动更新 Map。

| 目的 | scope 参数 | 后续行为 |
| --- | --- | --- |
| 查看模式和范围 | `--show` | 显示规则路径与实际范围；auto 会重新发现 |
| 持续发现源码目录 | `--mode auto` | 旧 fixed 目录列表被发现结果替代，已有 exclude 保留 |
| 固定当前范围 | `--mode fixed` | 后续新增顶层目录不会自动加入 |
| 只搜索指定目录 | `--set src,app` | 切为 fixed，替换 include，保留 exclude |
| 加入指定目录 | `--include extra` | 保持当前模式，并撤销同路径旧排除 |
| 排除指定子树 | `--exclude src/generated` | 持久生效，不能用 include 绕过默认依赖过滤 |

Linux / macOS，首次启用自动发现后直接准备 Map，不需要额外运行 map：

```sh
sh "$FAST_CODE" scope --root "/srv/workspace/sample-project" --show
sh "$FAST_CODE" scope --root "/srv/workspace/sample-project" --mode auto
sh "$FAST_CODE" search --root "/srv/workspace/sample-project" --map-only --json
# 只在需要固定或追加排除时执行：
sh "$FAST_CODE" scope --root "/srv/workspace/sample-project" --mode fixed
sh "$FAST_CODE" scope --root "/srv/workspace/sample-project" --exclude "src/generated,docs/.tmp"
```

Windows PowerShell 对应入口：

```powershell
& $FastCode scope --root "D:\workspace\sample-project" --show
& $FastCode scope --root "D:\workspace\sample-project" --mode auto
& $FastCode search --root "D:\workspace\sample-project" --map-only --json
```

远程把 `--root <目录>` 换成 `--repo <URL> --br <分支>`，后续同次查询用 `--refresh=false`。

- `auto` 是发现方式，`.` 表示根范围，默认依赖和用户排除仍有效；不能把 `scope=["."]` 解释成无过滤扫描。
- 大仓库实测时先检查 Map 的文件分布。测试夹具、临时输出等可能位于未默认过滤的隐藏目录，例如 `docs/.tmp`、`subproject/docs/.tmp`；按真实相对路径追加排除，避免计入搜索、制造语法失败或因测试日志变化反复刷新。不能直接排除整个 docs 或业务目录来美化结果。
- 报告初建、无变化检查、实际搜索分别耗时及实际文件数量；不要把旧 fixed 范围的结果称作整个仓库测试。

- Map、Plan、AI 缓存不按时间失效。搜索前检查 Git 状态、HEAD，并遍历允许范围核对内容 SHA-256；只重新解析变化文件。Git clean 不是唯一判据，未跟踪、未提交和同状态连续修改也能识别。非 Git 目录按指纹更新。
- 数据在 `bin/.cache/data/map`、`bin/.cache/data/plan`、`bin/.cache/ai`、`bin/.cache/repositories`。Map/Plan 文件名使用 Asia/Shanghai 的 `YmdHis` 时间前缀。
- 无变化不重写 Map/规则 JSON；变化时通过同目录临时文件原子发布，成功后只清理同来源、仓库、分支的旧缓存，并保留本次 `--plan-file`。失败保留旧文件，不清空检出目录。
- Map 保存文件、声明和 Git 提交关联，默认既不计算也不保存调用树。每文件显示最近三次提交，`commit_files` 保留更早的可见历史关联。搜索 JSON 的 `map_summary` 不输出 `commit_files`，完整关联仍保存在 Map 文件中供历史检索使用，不能因摘要缺少该字段就判断没有历史关联；共享提交、导入和继承不能直接证明函数调用。
- `map`、`search`、`plan` 默认 `--max-symbols 0`，文件和声明不按数量截断。Go 使用 AST，PHP/JS/TS/Vue 使用受限词法；其他语言仅有文件元数据和文本搜索，不代表符号解析已覆盖所有语言。
- 依赖排除在自动发现、建图、Go/rg 搜索和证据读取中共同生效，包括 `node_modules`、`vendor`、`bower_components`、包管理缓存、虚拟环境和构建目录；显式 include 也不能绕过默认过滤。`IGNORE_DIRS` 仍只追加全局目录名排除。
- `search --map-only --json` 的 `build_stats` 和 `history_status` 是本次检查统计；未变化的磁盘 Map 保留原统计。`parse_error`、`too_large`、`symbol_limit` 表示语法失败、大文件只收元数据和显式预算截断；`text_only` 表示未提供符号解析器。大于 1 MiB 的文件不做内容指纹/声明解析；正文搜索和证据读取另按各自大小上限执行。
- 每次新鲜度检查需要读取允许范围内的合格文件；不会把 Git 状态相同误当内容不变。未变声明和 Git 历史继续复用，不进行全量重新解析。

## 精确路径

Map 中已核对存在的完整仓库相对文件路径，或 `/...` 接口路径，可直接执行 `search --query <路径>`，程序跳过第一轮 AI。未确认的文件名仍走会话规划，避免被普通搜索当成语义问题请求第三方模型。

文件路径沿用 Map 或搜索结果返回的实际大小写，不转为小写去重。Linux/macOS 上的 `Foo` 与 `foo` 可以是不同文件或目录；Windows 搜索保留原有大小写兼容行为。

接口对应目录不在 Scope 时，说明范围限制并提示修改配置后重建，不自行加入目录，也不把“没搜到”说成“代码不存在”。

## 按需使用第三方 AI

本节指二进制直接访问模型的原有模式，与配置中心 MCP 分支分开。只有用户明确要求二进制直接进行第三方规划时，才执行不带 `--plan-file` 的自然语言 `search`。独立终端直接运行该命令仍沿用第三方规划；MCP 与当前会话规划均由 Skill 编排，不是二进制自行调用 MCP 或当前会话。

程序沿用 `bin/.env`、进程环境和命令行覆盖。用户自行配置 `API_URL`、`MODEL`（或 `PLAN_MODEL` / `ANALYZE_MODEL`）、`API_KEY`。不读取真实配置探测是否可用，不索取或回显密钥，不另起模型客户端。

- 用户明确要求第三方第二轮分析时，在不带 `--plan-file` 的搜索中使用 `--analyze=true`，默认 `--detail concise`；会话计划模式下由当前会话分析，不为此重新触发第三方规划。
- `PLAN_MAX_TOKENS` / `ANALYZE_MAX_TOKENS` 分别配置，取值 1–64000，留空走默认；DeepSeek / `ds*` 默认至少 7200。临时覆盖用对应 `FAST_CODE_` 前缀变量。
- `AI_TIMEOUT_SECONDS` 控制每次请求时限，默认 120 秒，允许 1–600 秒；`FAST_CODE_AI_TIMEOUT_SECONDS` 可临时覆盖。仓库读取和确定性搜索各自限时 5 分钟，不占用 AI 请求预算。
- 服务根地址自动补全。普通兼容接口走 Chat Completions；Anthropic 官方接口或显式 `/messages` 端点走 Messages 协议，第三方 Claude 网关按实际协议填写。
- 空正文或第二轮 JSON/调用树结构错误，程序最多重试两次；`finish_reason=length` 只在仍能增加 Token 预算时重试。第一轮上限 `max(7200, PLAN_MAX_TOKENS)`，第二轮 `max(16000, ANALYZE_MAX_TOKENS)`。
- 网络失败、请求超时、HTTP 4xx/5xx、第一轮非空无效 JSON 不自动重复请求。缺配置或超时时，说明真实原因，复用 Map 改由当前会话规划；用户要求必须使用指定模型时则停下报告。鉴权、非法配置、范围及安全校验错误不能当成超时绕过。
- 外部工具确实不可用时才按项目规则降级，仍遵守相同范围和过滤。HTTP 错误不回显网关正文，不因排查去修改 SSH 认证或密钥。

## 结果展示

先简要报告执行凭据：MCP 工具是否可用、精确匹配 AI 的 enabled / can_call、实际规划来源、`call_ai` 的 code / status 与计划校验结果（仅实际调用时）、Map 范围及搜索结果数量。未进入 MCP 分支或发生错误时说明实际原因；缓存复用要注明，不能将旧调用说成本次新调用。无需为此另建日志文件，不输出凭证、完整 Map 或模型提示词。

回答定位结果时，注明本次 Map 时间、距搜索的间隔和提交差，再将代码位置合成一棵目录树。不展示每条计划的 `reason` 或整份 Map；用途说明只概括命中片段，未读源码时不声称已验证业务实现。

- **相对路径与目录折叠**：使用结果中的仓库相对 `file`，不在每行重复本地绝对根目录或远程缓存目录。公共目录只展示一次，文件节点仅写文件名、行号和简短说明；连续的单子目录合并为 `src/module/controller/`。父目录与文件节点拼接后须能还原原始相对路径，折叠不省略命中文件。仓库来源和分支在摘要中说明一次即可。
- **真实行号**：源码命中按文件合并，保留各条返回的行号，例如 `:18,45,102`；离散命中不写成 `:18-102`，以免暗示整个区间都命中。`git_log` 是文件级历史关联，其 `L1` 只是入口占位，不作为具体代码行展示；同文件有源码命中时使用那些真实行号。
- **完整结果**：默认展示本次返回的全部文件及命中行号，注明“返回 N 条证据、M 个文件”。合并不等于删除低排名文件。用户只要概览或确因长度限制摘选时，明确写“展示 X/M 个文件，部分结果”，并给出可用的完整结果位置；没有保存完整结果时不能编造文件路径。`--top-k` 返回集不等于仓库中的所有匹配。
- **路径链接**：需要可点击位置时，标签用相对路径或文件名，链接目标使用本次 `repository_root` 与结果 `file` 拼接的实际绝对路径，不猜测远程检出目录。Plan/Map 路径单独展示或使用短标签链接，不混入代码树，不手动折断路径或用省略号替换路径片段。

展示示例：

```text
代码位置（5 条证据，4 个文件，全部展示；路径相对仓库根目录）：
├─ src/
│  ├─ controller/
│  │  ├─ ExampleController.go:18 — [符号召回] 示例入口声明
│  │  └─ StatusController.go:24 — [直接文本] 示例状态接口
│  └─ service/
│     └─ ExampleService.go:45,102 — [直接文本] 示例状态处理
└─ internal/repository/
   └─ ExampleRepository.go — [Git 提交关联] 文件级线索，未定位具体代码行
```

程序先按文件相关性覆盖不同文件，再为每文件补充至多三条互补证据；`--top-k` 是证据总上限，文件少时可以不足 150 条。声明、调用片段、导入、注释是片段类型提示，RRF 是排序分而非正确率。用户要求的调用树放在最后，与目录树分开，并说明证据缺口。
