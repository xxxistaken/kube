# Agent Note: 升级 faary agent-worker 到 0.0.65 与 facilities site 到 0.0.19

Status: implemented

## Problem

`xxx.agent` 在 `worker-0.0.64` 之后合入了 10 个提交：历史消息搜索工具、按每次 model call 记录用量、token 预算 compaction、带货视频事件组与配额错误处理、`shoppable_video_job.status` 枚举化，以及新增内置技能 `tiktok-shop-affiliate-video`。其中状态枚举需要 migration 0.0.10，新增技能需要 facilities 站点同步一对可编辑覆盖键；session 历史与 workflow 命令序列也发生变化，部署时需要在途 workflow 的 drain 与旧事件的交接。

## Decision

将七份 `faary` 的 `agent-worker` Deployment（activities / dispatcher / guest / worker / crontab-dispatcher / video-analyse / bridge）从 `0.0.64` 升到 `0.0.65`，`agent-worker-migration` 从 `0.0.9` 升到 `0.0.10`，`facilities` 的 `site` Deployment 从 `0.0.18` 升到 `0.0.19`。清单只换 tag（`site` 同时更新头部白名单注释，`agent-bridge` 更新事件组注释，`agent-worker-activities` 更新迁移 schema 注释），无环境变量、Secret、探针、资源或安全上下文变更。

### `agent-worker` 0.0.65

上游 10 个提交：

- `64377de`（feat: add history message search tool）：新增 `temporal__search_messages` 工具（`TemporalContext`，登录用户与游客都注册）与 `ActivitySearchMessages` / activities 的 `search_messages`；按 `uid`（游客按 `identity_id`）查本仓库 `persist_message` 与 `agent_message_dispatch_history`，支持关键词（最长 200 字符）与 `occurred_after` / `occurred_before` 时间范围，返回最新 1–100 条（默认 20）的文本、图片附件与 `message_id` / 时间标记。不新增消息服务 RPC，也不改 schema。
- `124d588`（feat: report agent usage per model call）：`AgentUsageLog` 新增 `model_call_index`，用量日志改为每次成功的 model call 一行，新增 `UsageLoggingMiddleware` 并放在 `CustomMessageInjectionMiddleware` 内层（一次调用触发多次 model call 时逐次记录）；移除 round 结束时构造聚合日志的 `put_log` 与 `agent round usage` 文本日志。`VideoAnalyseWorkflow` 的 VLM 请求也改用 `round_index=1` + `model_call_index`。Athena 的 `ai_usage` 表需要新增 `model_call_index` 列（集群外）。
- `1be4b39`（feat: switch context compaction to token budget）：`AgentWorkflow.create_compaction_strategy()` 改为缓存一个 `TokenBudgetComposedStrategy`（budget 256K message tokens、truncate 到 128K，依次 `ToolResultCompactionStrategy(keep_last_tool_call_groups=4)` → `SlidingWindowStrategy(512/256/128)` → `TruncationStrategy`），`TokenEstimator` 实现 `TokenizerProtocol.count_tokens`；dispatcher / guest / worker 的 `Agent` 传入该策略，每次 model call 前执行 in-run 压缩，`CompactionProvider` 复用同一实例负责持久化历史。只影响 messages，不含 instructions / skills / tool schemas。
- `1862e6f`（fix: sync shoppable video upstream contracts）：`FixedExternalNames.media_consumer_group` 由 `default` 改为 `agent-media`，`render_shoppable_video` / `resume_shoppable_video` 的 `ExecuteToolRequest` 传 `consumer_group=agent-media`；新增非重试配额错误 `video_daily_quota_exceeded` / `video_budget_cap_exceeded` 分支，保留 `allocated` 任务让模型在用户确认降档后用同一 `job_id` 重试；同步 `shoppable_video_instructions.md` 与 `EXTERNAL_COUPLING.md`。
- `9be7295`（refactor: use enum for shoppable_video_job status）：新增 migration `00012_shoppable_video_job_status_enum`（见下），`record_shoppable_video_job_event` 的状态参数显式 `::shoppable_video_job_status`。
- `48c3f78`（sync facilities override）：同步 account-diagnosis / account-launch / video-analysis 技能与 dispatcher / worker 指令文案，无新增键。
- `b9a0843`（feat: add tiktok-shop-affiliate-video skill）：新增第 13 个内置技能 `tiktok-shop-affiliate-video`（排在 `tiktok-live-shopping` 之后），`FacilitiesKey` 新增 `override:skill-tiktok-shop-affiliate-video-description` / `-instructions`；site 0.0.19 同步白名单。
- `a9b2cc9` / `0973335` 为文档（新增 `EXTERNAL_COUPLING.md` 与修正站点白名单说明），`a0b3bf2` 让 `docker_build.sh` 省略 version 时自动 patch+1，运行时均不变。

七份 Deployment 同一镜像一起升，无新环境变量 / Secret 键 / IAM；migration 同轮升 `0.0.10`。

### `agent-worker-migration` 0.0.10

新增 `00012_shoppable_video_job_status_enum`：创建 `shoppable_video_job_status` 枚举（`allocated` / `rendering` / `awaiting_cost_gate` / `completed` / `failed` / `cancelled` / `unknown`），删除原 `shoppable_video_job_status_check` 约束，把 `shoppable_video_job.status` 从 text 改为该枚举（`using status::shoppable_video_job_status`）并保留默认值 `allocated`；`down` 改回 text + check 并删除类型。旧 worker 0.0.64 的写状态语句对 enum 列会报 `DatatypeMismatch`，不能与新 schema 混跑；由 activities 的 init 容器在 0.0.65 主容器启动前应用。

### `facilities/site` 0.0.19

上游单个提交 `091eaa5`：白名单新增 `override:skill-tiktok-shop-affiliate-video-description`（`short-chunk`）与 `override:skill-tiktok-shop-affiliate-video-instructions`（`article`），两键都未登记 zod schema；可编辑键总数 32 → 34、技能覆盖组 11 → 12。读取方是 worker 0.0.65 的同名内置技能；同 tag 另含三份 note / 文档变更。清单只换 tag 并更新白名单注释，环境变量、探针、资源与安全上下文不变。

### 外部依赖与发布注意

- `agent-media` 事件组依赖 tools 按 render ticket 保存的调用方事件上下文路由（`faary-tools` 提交 `e9a7768`，2026-12-24 09:37 -0800）；本仓库 pin 的 `faary/tools` 0.0.21 于同日 16:14 -0800 入库，晚于该提交，但本机无法从镜像内容确认。发布前确认集群 tools 已包含该提交，否则 `media.render.completed` / `media.job.cost_gate_paused` 不会投递到 `agent-media` 组。
- 旧 worker 0.0.64 创建的 render ticket 事件仍落在 `default` 组，而新 bridge 只订阅 `agent-media`；发布前应让在途带货视频任务结束（或接受旧任务事件丢失）。
- `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 在途 workflow 因每次 model call 新增 `put_log` local activity、新增工具与 compaction 改变模型输入，发布前需 drain / terminate；`video-analyse` 的命令序列不变，`CrontabDispatcherWorkflow` 不受影响。
- `faary` 与 `facilities` 都不是 `development` 单元，按[非 development 不自动 apply](process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，不执行 apply。

## Alternatives considered

**只升 worker 不升 site。** 这样 `tiktok-shop-affiliate-video` 的两个覆盖键无法在站点查看或编辑，与 `FacilitiesKey` 不同步。落选。

**不升 migration，沿用 text + check。** 新代码的 SQL 显式转换到 `shoppable_video_job_status` 类型，旧 schema 下会直接报错，必须同轮升级。落选。

**为 bridge 单独保留 `default` 组订阅以兼容旧 ticket。** 会与新协议双写或长期订阅废弃组，且旧 worker 已不再传 `consumer_group`；与其在桥接层兼容，不如发布前让在途带货视频任务结束。落选。

## Consequences

- 七份 worker 一起换 tag，站点先应用或 worker 先应用都不会因新白名单键出错（旧 worker 不读取新键）。
- migration 0.0.10 是破坏性 schema 变更：迁移后旧 worker 0.0.64 不能继续写 `shoppable_video_job.status`；activities 的滚动窗口内需要接受短暂错误或先停旧实例再升级。
- 用量日志粒度变为每次 model call，Firehose 写入量与 workflow history 中的 local activity marker 增加；Athena 现有按 round 的查询需适配 `model_call_index`。
- 历史消息搜索覆盖当前用户 / 游客全部会话的入站消息，不包含 assistant 回复；`persist_message` 数据量大时无索引可使用。
- token 预算 compaction 的 256K / 128K 与滑窗层级是经验值；模型或工具变化后需要重新评估。
- 两个仓库都已存在目标 tag（`worker-0.0.65`、`migration-0.0.10`、`v0.0.19`），本次未构建或推送镜像；`faary` 与 `facilities` 都未 apply，需由人确认后执行。

## Testing

- `kubectl kustomize namespaces/faary` 渲染出的七份 `agent-worker` 镜像均为 `0.0.65`，`agent-worker-activities` 的 init 迁移镜像为 `0.0.10`。
- `kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.19`。
- `git diff --check` 通过；未对集群执行 apply 或 diff，未创建或修改任何集群对象。

## Related

- [site note](2026-12-02-add-facilities-site.md)
- [同批 0.0.64 升级 note](2026-12-24-upgrade-faary-agent-worker-0.0.64-and-site-0.0.18.md)
- [带货视频与 migration 0.0.9 引入 note](2026-12-24-upgrade-faary-agent-worker-0.0.63-and-site-0.0.17.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
