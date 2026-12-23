# Agent Note: 升级 faary/agent-worker 到 0.0.62（持久化全部 context 消息以稳定 prompt 前缀）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.61`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.62` 相对 `worker-0.0.61` 有 3 个提交：

- `1022c64`（feat: persist all context messages to stabilize prompt prefix）：dispatcher / guest / worker 每轮注入的 user 消息（`TimeAwarenessContext` 时间提示、`MemoryCardContext` 的 memory card 变更、`TemporalContext` 的 `(!trigger)`、`GuestContext` 的 `<onboarding_context>`）此前只有 MemoryCard / TimeAwareness 进入历史（guest 只有 TimeAwareness），`(!trigger)` 与 `<onboarding_context>` 只存在于当轮 prompt；下一轮临时消息消失，prompt 在注入位置与上一轮分叉，模型服务的 prompt cache 从该位置起全部失效。三个 workflow 还各自复制了一份 history / compaction provider 配置。
- `3093d78`（fix: clarify (!trigger) only applies to the current round）：`temporal_instructions.md` 说明历史里的 `(!trigger)` 是已处理记录，只有当前轮最新消息里出现才算待处理 trigger。
- `6616e74`（fix: persist messages injected by CustomMessageInjectionMiddleware）：`CustomMessageInjectionMiddleware` 中途注入的 pending 消息此前只进入当轮 prompt，不进入 response transcript，因此也不会被 history provider 持久化。

需要判断：哪些 tag 要改、是否涉及 schema / 环境变量 / Secret / IAM、是否影响在途 workflow，以及清单 / 文档如何同步。

## Decision

1. **七份主容器一起从 `faary/agent-worker:0.0.61` 升到 `0.0.62`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.61..worker-0.0.62` 的 `migrations/` 无变化，最新 migration tag 仍为 `migration-0.0.8`。
3. **清单除 tag 外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化。
4. **上游 0.0.62 的行为**（`xxx.agent`，`worker-0.0.61..worker-0.0.62`）：
   - `schedule/workflows/agent_workflow.py` 新增 `create_memory_history_provider()`：`InMemoryHistoryProvider(store_context_messages=True, store_context_from={GuestContext.SOURCE_ID, TemporalContext.SOURCE_ID, MemoryCardContext.SOURCE_ID, TimeAwarenessContext.SOURCE_ID}, skip_excluded=True)`；新增 `create_compaction_provider()`：`CompactionProvider(before_strategy=SlidingWindowStrategy(keep_last_groups=256), after_strategy=SlidingWindowStrategy(keep_last_groups=256))`。dispatcher / guest / worker 都改用这两个方法，并把 history provider、compaction provider 放在 `context_providers` 最前面（compaction 从原先的 instruction provider 之后移到 history provider 之后），再挂 instructions / context providers。
   - 历史范围变化：dispatcher / worker 从只保存 MemoryCard + TimeAwareness 扩到四个来源（dispatcher 没有 `GuestContext`、guest 没有 skills provider，但 provider 集合统一）；guest 从只保存 TimeAwareness 扩到四个来源；`(!trigger)` 与 guest `<onboarding_context>` 从此进入历史。仍然使用显式 source 集合而非 `store_context_from=None`，以后新增消息 provider 时必须显式决定是否纳入。
   - `harness/custom_message_injection.py`：`_drain_pending_messages` 改为返回注入消息列表；非流式路径把注入的 user 消息 prepend 到 `ChatResponse.messages`（`response.messages[:0] = injected`），并把各轮 response transcript 累加，使后续 function-loop 迭代、history provider 与返回的 response 都按模型看到的顺序包含注入消息；流式路径在对应 updates 前为每条注入消息产出一条 `ChatResponseUpdate`（`_message_update`）。
   - `harness/temporal_instructions.md`：明确 `(!trigger)` 只在当前轮消息里出现才表示有待处理 trigger；历史中的旧 `(!trigger)` 是已处理记录，`temporal__get_trigger` 不可用时不要调用，也不要理会旧历史里的 `(!trigger)`。工具的挂载条件（只在当前轮触发时注册）不变。
5. **在途 workflow**：本次没有新增 / 删除 activity、timer 或 local activity，`AgentWorkflow` 的运行路径只是改变 history / compaction provider 的配置与消息保存范围，workflow 命令序列不变，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `video-analyse` / `CrontabDispatcherWorkflow` 都无需 drain / terminate。新规则从下一轮起生效，旧 history 不会被补写；`CustomMessageInjectionMiddleware` 的 transcript 变化只影响 workflow 内计算的 response 消息，不新增命令。
6. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前行并追加历史；`README.md` 与 `PROJECT_STRUCTURE.md` 补充 0.0.62 的持久化行为。

## Alternatives considered

- **只升 dispatcher / worker 或 guest**：同一镜像七个进程共用，按历史约定七份清单同一 tag，避免版本漂移；落选。
- **同轮升 migration**：`worker-0.0.61..worker-0.0.62` 没有 migration 改动，最新 tag 仍 `migration-0.0.8`；保持 `0.0.8`。落选。
- **在 `store_context_from` 写 `None` 保存全部 provider 消息**：新增 provider 无需改配置，但未来任何临时大消息都会静默进入历史、挤占 `keep_last_groups=256` 窗口并增大 session payload；上游选择显式四个来源，清单侧沿用。落选。
- **只升镜像、不写新 note**：上游改变了历史持久化范围与 prompt 构造，属于非平凡行为变更，且历史约定每次升级留 note 并同步 `IMAGE_TAG_HISTORY.md` / README / PROJECT_STRUCTURE；不写会丢失 drain 判断与回滚说明。落选。

## Consequences

- prompt 前缀在 trigger 轮、guest 轮之后不再于临时消息注入处断开，模型服务的 prompt cache 命中率更稳定。
- 历史里会多出每轮的时间提示、memory card 差异、guest onboarding 快照与 trigger 标记，实际对话可用的 `keep_last_groups=256` 名额相应减少；`session.state` 中被滑窗排除（只加 `_excluded` 标记）的消息仍会累积，session payload 体积会增加。
- guest 历史会出现多份带 `registered` 的 `<onboarding_context>`；指令已声明它可能过期、应以 `check_registration_status` 为准，按可接受的过期提示处理。
- `(!trigger)` 会留在历史中；指令已说明只有当前轮消息里的 `(!trigger)` 才是新 trigger，旧记录忽略，`temporal__get_trigger` 的挂载条件不变。
- 中途注入的 pending 消息现在进入 response transcript 与持久化历史，后续 function-loop 迭代也会看到它们。
- 回滚只需把七处 tag 换回 `0.0.61`；无 schema / 环境变量变更，回滚后 session state 中已保存的额外 context 消息会保留，但旧代码的 `store_context_from` 不再新存，已存的普通消息仍按历史消息参与 prompt，无结构性副作用。
- 本次未 apply；`faary` 是线上单元，按应用边界由人确认后执行 `./namespaces/faary/apply.sh`（用户本机带 `--context faary-production`）。

## Testing

只读校验（2026-12-23，本机）：

- 上游 tag 核对：`worker-0.0.62` 指向 `6616e74`，相对 `worker-0.0.61` 的提交为 `1022c64`、`3093d78`、`6616e74`；`git diff --stat worker-0.0.61..worker-0.0.62 -- migrations` 为空；最新 migration tag 仍为 `migration-0.0.8`，与当前 pin 一致。
- `git diff worker-0.0.61..worker-0.0.62` 确认改动仅在 `agent_workflow.py` / `dispatcher.py` / `guest.py` / `worker.py`、`custom_message_injection.py`、`temporal_instructions.md`、上游文档与 note；没有 `migrations/`、Dockerfile、CLI 或环境变量改动。
- 上游提交附带的验证记录：`uv run python -m compileall` 编译与导入 `dispatcher` / `guest` / `worker` 通过；`uv run pyrefly check` 0 errors（66 个既有 warning）；上游 note 说明未运行真实 Temporal workflow、当前也没有覆盖该 history provider 配置的自动化测试。
- 清单核对：七处 `faary/agent-worker:0.0.62`、一处 `agent-worker-migration:0.0.8`；`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。
- 本次未连接集群或运行应用测试；生产集群的 `kubectl diff -k namespaces/faary -n faary --context faary-production` 与真正 apply 由人用正确 context 执行。

## Related

- [agent-worker 0.0.61（上一版本）](2026-12-23-upgrade-faary-agent-worker-0.0.61-and-site-0.0.16.md)：新增 `video-analysis` 内置技能与覆盖键。
- [agent-worker 0.0.53](2026-12-22-upgrade-faary-agent-worker-0.0.53.md)：自定义消息注入 middleware 首次引入；本次修正其注入消息进入 transcript / 历史。
- [agent-worker 0.0.34 / 0.0.25](2026-12-15-upgrade-faary-agent-worker-0.0.34-and-site-0.0.14.md)：MemoryCard 指令与 account profile 接入。
- [agent-worker 0.0.14 / 0.0.15](2026-12-06-add-faary-agent-worker-trigger-oauth.md)：`(!trigger)` 与 trigger 工具。
- [agent-worker 0.0.10 / guest](2026-12-04-add-faary-agent-worker-guest.md)：guest workflow 与 `<onboarding_context>`。
- [agent-worker Deployments note](2026-11-30-add-faary-agent-worker-deployments.md)：七个进程共用同一镜像的基础说明。
- 上游 `xxx.agent` 的 `worker-0.0.62` tag、其 note `.agents/notes/implemented/feature/2026-12-23-persist-context-messages-in-history.md` 与 `.agents/notes/implemented/architecture/2026-12-22-custom-message-injection.md`。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：镜像当前 tag 与升级历史。
