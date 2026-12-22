# Agent Note: 升级 faary/agent-worker 到 0.0.53（agent 运行中注入新消息、trigger 图片附件）

Status: implemented

> 注：0.0.53 未部署，随后由 [0.0.54](2026-12-22-upgrade-faary-agent-worker-0.0.54.md) 取代其中 `trigger_message_image` 子表设计（改为 `trigger_message_content` 有序内容项）。

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.52`，migration 为 `0.0.6`。上游 `xxx.agent` 的 `worker-0.0.53` 相对 `worker-0.0.52` 有 3 个提交，需要处理两类问题：

- **agent 运行期间到达的用户消息要等到下一轮才被模型看到**：入站消息进入 workflow 的 `pending` 后，只有下一轮 `process_next_batch()` 才会被消费；`agent.run` 内部已有模型调用与工具调用循环，但中途 signal 到达的消息不会被合并进当前批次，用户会感觉回复慢、且同一轮对话被拆成多次回复。
- **guest handoff 期间的 pending 消息只有文本，图片无法作为图片交给模型**：handoff 轮会跳过回复并把期间到达的 pending 消息写进 `trigger_message.content`，图片 URL 只是文本，主 agent 调用 `temporal__get_trigger` 只能拿到字符串，无法把图片作为 image Content 传给模型。
- **session state / 工具 kwargs 的 key 不带命名空间**：`uid` / `identity_id` / `task_id` 与 `custom.*` 系列不一致，容易撞 key。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.52` 升到 `0.0.53`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 同轮从 `0.0.6` 升到 `0.0.7`**：`migration-0.0.7` 与 `worker-0.0.53` 是同一提交 `21291ac`，新增 `00009_trigger_message_image`（`trigger_message_image` 子表）。更新 `agent-worker-activities` 的 init 容器 tag，并在清单注释的 schema 列表里补上该表。
3. **清单其余配置不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化；`facilities` 覆盖键没有新增，`facilities/site` 白名单无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.53 的行为（`xxx.agent`，`worker-0.0.52..worker-0.0.53`，3 个提交）

- **自定义消息注入 middleware**（`1d996f9`、`f92a1f2`）：新增 `harness/custom_message_injection.py` 的 `CustomMessageInjectionMiddleware` 与 `MessageSource`（照搬 Agent Framework 1.28.0 的注入循环、function-call 结束条件与 streaming finalizer 控制状态传递，但把待消费消息交给外部 source，消费时可直接更新 `AgentSession.state`）；`schedule/workflows/inbound_message_source.py` 提供 `InboundMessageSource` adapter。`InboundWorkflow` 在默认 `TOOL_ERROR_MIDDLEWARE` 之后追加该 middleware，dispatcher / guest / worker 三个入站 workflow 共用：`agent.run` 中途到达的 pending 消息按 FIFO 与当前轮次剩余批次预算（`MAX_BATCH_SIZE` / `MAX_TOKEN_COUNT`，已用量记在易失 session key `custom.in_progress_message_count` / `custom.in_progress_token_count`，`trim_state` 持久化前裁掉）在 model call 边界注入当前批次，追加到 `_running_message_id` / `in_progress_message_id` / `recent_*` 并调用 `ActivityMarkMessageDispatchStart`；预算耗尽后剩余 pending 留到后续轮次从头处理，保证消息顺序。
- **guest handoff 跳过注入并携带 pending 消息**（`f92a1f2`）：`GuestWorkflow.should_skip_message_injection()` 在 `generating_handoff` 时返回 `True`，handoff 轮期间到达的 pending 消息不注入 guest 模型，改由 `send_handoff` 按到达顺序附进 `guest.onboarding_handoff` trigger 正文（含正文、附件 URL / mime、`message_id` / `occurred_at`），并补齐这些消息的 dispatch start / finish，避免 bridge 的 recover 再次投递；`WorkerWorkflow` 的 `initial_message` 合成首轮也重置轮次消息预算。
- **trigger 图片附件**（`21291ac`）：migration `00009_trigger_message_image` 建立 `trigger_message_image` 子表（`trigger_message_id` 外键 `on delete cascade`、`url`、`mime_type`、自增 `id` 保序、`(trigger_message_id)` 索引）；`activity_models` 新增 `TriggerImage(url, mime_type)`，`TriggerMessage` 与 `ActivityCreateTriggerMessage` 增加默认空的 `images` 字段；`create_trigger_message` 写入主表后写入子表，`find_trigger_message` 一次查询回填每个 trigger 的图片；`guest.send_handoff` 只把 `url` 非空且 `mime_type` 以 `image/` 开头的 pending 消息转成 `TriggerImage`；`TemporalContext` 的 `temporal__get_trigger` 返回值从单个文本字符串改为 `list[Content]`，第一项仍是 trigger 文本 JSON 字符串，之后按顺序追加每张图片的 `Content.from_uri(url, media_type=mime_type)`，`temporal_instructions.md` 同步说明。
- **session state / 工具 kwargs key 改名**（`f92a1f2` 同批）：`FunctionArgsKeyNames` 与 `AgentSessionKeyNames` 的 `uid` / `identity_id`（以及只有 worker 会传的 `task_id`）改为 `custom.uid` / `custom.identity_id` / `custom.task_id`；旧 session 存档残留旧 key，当前只有内部测试用户，没有读取方依赖。

### 发布注意

- **先应用 migration 00009 再使用新 worker**：activities 的 init 容器会自动 `migrate ... up` 应用 `00009_trigger_message_image`；表不存在时新 `create_trigger_message` / `find_trigger_message` 会失败，因此 apply 后确认 activities 的 migrate init 成功、随后新 Pod Ready。回退 worker 不会回退 schema。
- **在途 workflow 需要 drain / terminate**：`dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 的命令序列改变（新 middleware 会在 model call 边界按 pending 条件插入 `mark_message_dispatch_start` activity、guest handoff 新增 dispatch start / finish activity、session state key 改名），旧 history 重放可能报非确定性错误；发布前先 drain 或 terminate 这些在途 workflow。`video_analyse` 队列与新 `CustomMessageInjectionMiddleware` 无关，`CrontabDispatcherWorkflow` 未改，二者无需 drain。
- **旧 session 存档**：旧的 `uid` / `identity_id` 根 key 不再被读取，只影响存档体积，无兼容处理。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.53` 启动、`agent-worker-migration` init 为 `0.0.7` 且迁移日志显示已升到版本 9；跑一次对话确认 agent 运行中的新消息能并入当前回复；跑一次游客注册 handoff 带图片确认主 agent 的 `temporal__get_trigger` 能收到图片内容。

## Alternatives considered

- **只升部分 Deployment**：同一镜像被七个进程共用，按仓库约定七份一起升，避免版本漂移。落选。
- **直接用 Agent Framework 自带的 `MessageInjectionMiddleware`**：它把待注入消息存在 `AgentSession.state` 的固定队列里，消费时只清空 state，无法同步更新 workflow 的 `in_progress_message_id` / `_running_message_id` / `recent_*` 与 dispatch history，会导致重复 signal 去重、回复路由和 finish 标记出错。落选。
- **把图片元数据 JSON 塞进 `trigger_message.content`**：模型仍只能看到文本 URL，不能得到 image Content，也污染现有 trigger 文本摘要协议。落选。
- **本仓库不升 migration 只升 worker**：新 worker 会读写 `trigger_message_image` 表，缺表直接报错，必须同轮升 migration。落选。

## Consequences

- 用户在 agent 运行期间发送的新消息会尽量并入当前批次，由同一轮模型处理并只产生一次最终回复；单轮已消费消息数或估算 token 达到上限后不再注入，剩余消息留到后续轮次从头按 FIFO 处理。
- guest handoff 期间到达的消息（含图片）由主 agent 在 trigger 中统一处理，不会留给 guest 再跑一轮，也不会被 bridge recover 重复投递。
- 七份 `agent-worker` Deployment 的 tag 需一起维护，migration `0.0.7` 只在 `agent-worker-activities` 的 init 容器使用；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.52..worker-0.0.53` 为 `1d996f9`、`f92a1f2`、`21291ac` 三个提交；`migrations/` 新增 `00009_trigger_message_image.up.sql` / `.down.sql`；最新 migration tag 为 `migration-0.0.7`（与 `worker-0.0.53` 同一提交 `21291ac`）。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.53`，`agent-worker-migration` 升到 `0.0.7`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.53` 与一处 `agent-worker-migration:0.0.7`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.52（上一版本，视频分析空闲释放原生内存、报告与 OCR 语言默认改为 en）](2026-12-22-upgrade-faary-agent-worker-0.0.52.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.53` tag（`21291ac`）与 notes `2026-12-22-custom-message-injection`、`2026-12-22-trigger-image-attachments`
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
