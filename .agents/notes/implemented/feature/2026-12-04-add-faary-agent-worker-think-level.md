# Agent Note: agent-worker 0.0.11 的 think level 配置与 facilities 覆盖

Status: implemented

## Problem

`xxxistaken-agent` 0.0.11（应用 commit `48fb3c4 feat(agent): add configurable think level`）新增思考深度配置：

- `dispatcher` 与 `guest` 两个 worker 的 CLI 新增 `--think-level` / `THINK_LEVEL`（`click.Choice(["off", "low", "medium", "high", "max"])`，默认 `high`），并按 `AI_CLIENT` 映射成 provider 专用参数：openai 用 `reasoning.effort`，gemini 用 `thinking_config.thinking_level`。
- workflow 在 `create_agent` 时读取 facilities 的 `override:dispatcher-think` / `override:guest-think`，覆盖 worker 默认值。该覆盖只受 `USE_FACILITIES` 控制，**不检查 developer**——它作用于整个 workflow run，不是面向用户的内容。
- `activities` 与 `sub-task-demo` 入口没有这个参数，`MiscActivities` 仍传占位值。

清单若不同步：dispatcher / guest 会用镜像默认 `high`（行为与 0.0.10 基本一致，但清单里看不到、也无法调整）；guest 进程没有 `USE_FACILITIES=true`，读不到 `override:guest-think`；取值与 provider 映射只留在镜像里。

## Decision

- 五份 `agent-worker` Deployment 一起升到 `faary/agent-worker:0.0.13`（同一镜像规则）；`agent-worker-migration` 仍 `0.0.2`。0.0.12 修正 facilities think 值的 JSON 解析、0.0.13 修正 `create_chat_options` 未声明 async，清单除 tag 外不变（0.0.11 引入了 `THINK_LEVEL` / think 覆盖）。
- `agent-worker-dispatcher`：新增固定值 `THINK_LEVEL=high`。
- `agent-worker-guest`：新增固定值 `THINK_LEVEL=high` 与 `USE_FACILITIES=true`。
- `agent-worker-activities` / `agent-worker-sub-task-demo` / `agent-bridge`：**不**加 `THINK_LEVEL`（前两个的 `MiscActivities` 用占位值，bridge 不建模型客户端；变量会被忽略）。

## 为什么 guest 现在要开 USE_FACILITIES

- 0.0.10 及以前 guest 不注入 `USE_FACILITIES`：游客 `uid=0` 被 `check_is_developer` 显式拒绝，facilities 的指令 / skill 覆盖对游客永远不会生效。该内容门控在 0.0.17 被取消（见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)），下面这条结论仅对 0.0.10–0.0.16 成立。
- 0.0.11 的 think 覆盖走另一条路径：`InboundWorkflow.create_chat_options` 只用 `check_use_facilities()` 做门控，不查 developer；不开 `USE_FACILITIES` 就读不到 `override:guest-think`。
- 0.0.11–0.0.16 时打开开关不会让游客拿到其它覆盖：`FacilitiesInstructionProvider` 与 skill 提供方仍要求 developer，guest workflow 也没有 skills provider。0.0.17 起内容覆盖取消 developer 门控，`override:guest-instructions` 对游客同样生效，技能覆盖仍只在 dispatcher 侧存在。代价是每轮多一次本地 `read_env` 判定，facilities 不可达时回退内置值 / `THINK_LEVEL`。

## think level 的取值与映射（0.0.11）

- 五个值 `off` / `low` / `medium` / `high` / `max`，必须精确小写；`click.Choice` 会拒绝其它值，进程启动即退出。
- openai：`reasoning.effort`，`off → none`，其余同名；这条同时覆盖 DeepSeek 的 OpenAI 兼容端点。
- gemini：`thinking_config.thinking_level`，`off` / `low → LOW`、`medium → MEDIUM`、`high` / `max → HIGH`。
- 默认 `high` 与旧行为基本一致（DeepSeek 默认 effort 为 high，Gemini 4 Neon 默认也是 HIGH），所以这次升级本身不改变思考强度。
- 解析时机：`create_agent` 里每个 workflow run 解析一次，即 run 内固定；改 facilities 值后，已有 run 要等下次新 run 或 `continue-as-new` 才生效。

## activity 实现（0.0.13）

- `create_chat_options` 在 0.0.11 / 0.0.12 里用同步 `def` 注册，而同一 worker 的其它 activity（`utc_now` / `iso_now` / `read_env`）都是 `async def`；0.0.13 改成 `async def`（应用 commit `e1403f3 bugfix: activity must be async`）。
- activity 名、参数与返回值不变，所以清单只需换 tag；workflow history 的事件类型不变，不需要 `workflow.patched`。已经失败的 run 需要重新触发才能用上新实现，activity 重试中的 run 会由新 worker 接手。
- 应用 commit 没有记录同步实现的具体报错；这里只记录「它被当作 bug 修复」，不要把原因反推成 SDK 的确定性限制。

## facilities think 值的格式（0.0.12 起）

- facilities site 0.0.8 对两个 think 键先 `JSON.parse` 再校验，Redis 里存的是带引号的 JSON 字符串（如 `"high"`）；不带引号的 `high` 会在站点保存阶段被拒绝。
- worker 0.0.12 起 `InboundWorkflow.create_chat_options` 用 `ThinkLevelAdapter.validate_json(raw_think)` 解析，与站点格式一致；值非法或为空时记日志并回退 worker 的 `THINK_LEVEL`。
- 0.0.11 用的是 `validate_python`，读不到带引号的 JSON 字符串，会静默回退默认值；0.0.12 修复该缺陷（应用 commit `ed87df5 bugfix: redis think level is string with '"'`）。因此清单在 0.0.11 与 0.0.12 之间只需换 tag，`THINK_LEVEL` / `USE_FACILITIES` 不变。
- 当前两侧约定是 JSON 字符串，与 `config:developer-list` 一致；若以后把站点改成存纯文本，worker 要同步改用 `validate_python`。

## Alternatives considered

**只升 tag，不注入 `THINK_LEVEL`**——dispatcher / guest 会落到镜像默认 `high`，行为与现在一致；但“配置”在清单里不可见，也没法确认容器实际拿到的值。落选。

**把 `THINK_LEVEL` 放进 Secret**——它不是凭据，改值要同时动集群侧 Secret 与清单；facilities 覆盖才是日常调整入口。落选。

**给 `activities` / `sub-task-demo` 也注入 `THINK_LEVEL`**——这两个入口没有 `--think-level` 参数，变量会被忽略，只会让人误以为它们参与思考强度。落选。

**guest 继续不开 `USE_FACILITIES`，只靠 `THINK_LEVEL`**——可以省掉每轮的 facilities 判定，但 `override:guest-think` 就永远不生效，与本次“动态调整”的目标冲突。落选。

**把两个 think 覆盖改成 developer 门控**——游客不是 developer，这样游客完全没有动态调整入口；应用侧明确把该覆盖设计为 workflow 级。落选。

## Consequences

- 五份清单仍是同一镜像；`THINK_LEVEL` 只出现在 dispatcher / guest 两处，`USE_FACILITIES` 从 dispatcher 一处变成 dispatcher + guest 两处。
- 改 `THINK_LEVEL` 要重新 apply（env 变化触发滚动；`imagePullPolicy: IfNotPresent` 不会重拉镜像）；facilities 覆盖则在下一个新 workflow run / `continue-as-new` 后生效，在途 run 保持旧 options。
- 动态调整从 0.0.13 起可用（0.0.12 修 JSON 解析、0.0.13 修 activity async）；排障看 dispatcher / guest 日志里的 `chat options: client=... think_level=...`、`create_chat_options` 与 `parse think level from facilities`。
- facilities 的值必须是精确小写；非法值回退默认而不是让 workflow 失败，排查时容易误以为“没生效”。
- `faary` 仍是线上单元，只交付 `apply.sh` 命令，由人确认后执行；facilities 侧的键也要人通过站点写入。

## Verification

2026-12-04 只读校验（本地 orbstack context，`kubectl apply --dry-run=server` 落在 `default` 命名空间、只校验 schema）：

- `kubectl kustomize namespaces/faary`：五处主容器为 `agent-worker:0.0.13`，migration init 仍 `agent-worker-migration:0.0.2`；
- 渲染结果里 `THINK_LEVEL` 恰好两处（`agent-worker-dispatcher`、`agent-worker-guest`，值 `high`），`USE_FACILITIES` 也恰好两处（同两个 Deployment，值 `true`）；activities / sub-task-demo / bridge 没有这两个变量；
- `kubectl apply --dry-run=client -f -` 与 `kubectl apply --dry-run=server -n default -f -` 都通过；
- `bash -n namespaces/faary/apply.sh` 通过。

同日把 tag 从 `0.0.11` 换到 `0.0.12`（应用修正 JSON 解析）、再换到 `0.0.13`（修复 activity async）后各重跑一次同样的 kustomize 与 client / server dry-run，结果不变（仅镜像 tag 变化）；`THINK_LEVEL` / `USE_FACILITIES` 的分布与上面一致。

未在线上 apply；镜像拉取、facilities 覆盖端到端都需要人工应用后验证。

## Related

- [agent-worker Deployments note](2026-11-30-add-faary-agent-worker-deployments.md)
- [dispatcher facilities 与 AI_CLIENT note](2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md)
- [guest note](2026-12-04-add-faary-agent-worker-guest.md)
- [facilities site note](2026-12-02-add-facilities-site.md)
- [facilities 内容覆盖对所有会话生效（0.0.17）](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- 应用仓库：`2026-12-04-think-level-chat-options`
