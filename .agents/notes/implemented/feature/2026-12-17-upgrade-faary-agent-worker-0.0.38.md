# Agent Note: 升级 faary/agent-worker 到 0.0.38（移除 run_id 上下文注入）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.37`，migration 为 `0.0.6`。上游 `worker-0.0.38`（单个提交 `fd057f4`）移除了 run_id 的模型侧注入：

- 此前为了让用户在出错时向开发者提供定位会话的唯一标识，`TemporalContext.before_run` 每轮向模型上下文追加一条 `(run_id: ...)` user message，`temporal_instructions.md` 并要求模型在无法处理异常时让用户报告 run_id。
- 产品现在面向非技术人员测试，run_id 对用户是看不懂的干扰项；developer 已有可点击的 Trace 链接（`_append_run_id` 给 developer 的 `temporal__send_message` 追加 Temporal 时间线链接），模型侧反馈 run_id 的路径已无必要。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.37` 升到 `0.0.38`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.38 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：纯上下文内容变化，清单除六处 worker tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.38 的行为（`xxx.agent`）

- `src/xxxistaken_agent/harness/temporal.py` 的 `TemporalContext.before_run` 不再 `extend_messages` 注入 `(run_id: ...)` user message（同时删掉只为取 run_id 的 `workflow.info()` 调用）；run_id 不再进入模型上下文。
- `temporal_instructions.md` 删除 run_id 格式说明与「需要开发者支持时让用户报告 run_id」的建议。
- developer 的 Trace 链接不受影响：`_append_run_id` 仍在 `ActivitySendMessage` 出站路径上给 developer 消息追加 Temporal 时间线链接，是独立机制。
- run_id 的其它用途（`agent_message_dispatch_history`、`agent_message_sub_task`、usage log、activity `execution_id`）都不经模型上下文，不受影响。
- 上游同提交附 note `2026-12-17-remove-run-id-context-injection.md`（simplification），完全取代已归档的 `2026-11-27-run-id-in-agent-context.md`（跨仓库，无法相对链接）。

### 发布注意

- **无 workflow 命令变化**：0.0.38 只改 context provider 注入的指令与消息内容，不新增 / 删除任何 workflow / activity 命令，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / crontab workflow 无需 drain / terminate。
- **已有会话下一轮起即不再注入**：`(run_id: ...)` 消息只在 `TemporalContext.before_run` 临时注入，不写入 session history（`store_context_from` 仅含 MemoryCard / TimeAwareness）；新 worker 接手后的下一轮即不再出现，无需 continue-as-new 或新建会话。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证六个 Deployment rollout。

## Alternatives considered

**只升部分 Deployment**——六份清单是同一个镜像，只改一部分会让同一服务不同进程版本漂移；且 `TemporalContext` 是共享代码，六个进程行为一致才能避免会话在进程间迁移时看到不同的 run_id 行为。落选。

**把 `migration` 顺手也改个 tag**——0.0.38 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线，不能因为主镜像升级就顺带改。落选。

**在清单侧做任何配套改动（环境变量、探针等）**——上游变更只涉及 prompt 内容与 context 注入，没有可配置项；清单保持只换 tag。落选。

## Consequences

- 每轮模型上下文少一条 `(run_id: ...)` user message；模型不会再主动向用户索要 run_id。
- 开发者定位会话仍走 developer 消息里的 Trace 链接与 Temporal UI，不受影响。
- `config:developer-list` 的 run 链接用途（0.0.17 起 facilities 覆盖取消 developer 门控后名单只剩此用途）保持不变。
- 六份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉，migration tag 仍是 `0.0.6`。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.37..worker-0.0.38`（单个提交 `fd057f4`）与 `git diff --stat worker-0.0.37..worker-0.0.38`（仅 `temporal.py` / `temporal_instructions.md` / 两份上游 note）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.38' namespaces/faary` 为六处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 0.0.37（上一版本）](2026-12-17-upgrade-faary-agent-worker-0.0.37.md)
- [tiktok shop 与 run 链接（`_append_run_id` Trace 链接机制，不受本次影响）](2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.38` tag（`fd057f4`）
- 上游 note `.agents/notes/implemented/simplification/2026-12-17-remove-run-id-context-injection.md`（跨仓库，无法用相对链接）