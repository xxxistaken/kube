# Agent Note: 升级 faary/agent-worker 到 0.0.39（模型调用重试上限与 agent.run 失败收尾）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.38`，migration 为 `0.0.6`。上游 `worker-0.0.39`（两个提交）修正两处失败处理：

- `NamedTemporalChatClient` 构造时没有传 `retry_policy`，Temporal activity 使用默认 `RetryPolicy(maximum_attempts=0)`，模型 provider 持续故障（5xx / 429）时单次模型调用无限重试，workflow 无法结束。
- 模型 activity 重试耗尽后 `agent.run` 抛出的 `ActivityError` 直接冒泡使 workflow 失败：dispatcher / guest 不给用户任何回复并留下未标记完成的批次，worker 也不把子任务标记失败或通知 dispatcher。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.38` 升到 `0.0.39`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.39 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：清单除六处 worker tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.39 的行为（`xxx.agent`）

- `c52468b`（code polish）：`trim_session_for_persist` 直接接收 `trim_session_state_for_persist(session.state)` 的返回值（helper 本来就在 `state_out=None` 时新建 dict），持久化内容不变。
- `5509d5c`（Limit model activity retries and handle agent run failures）：
  - `NamedTemporalChatClient.__init__` 未显式传 `retry_policy` 时默认 `RetryPolicy(maximum_attempts=10)`（常量 `MODEL_CALL_MAX_ATTEMPTS = 10`），对所有 provider 的模型 activity（普通与流式）统一生效；activity 自身的错误分类不变（408 / 409 / 429 / 5xx 重试，其它 4xx 直接失败）。
  - `AgentWorkflow.run_agent` 捕获 `invoke_agent`（`agent.run`）抛出的 `ActivityError`，交给可覆盖的 `on_agent_error(error)` 钩子；返回 `True` 时设置 `_agent_failed`、停止后续轮次、持久化 session、等待 signal handler 结束并返回 `False`（不做 continue-as-new），默认实现返回 `False` 重新抛出。只捕获 `ActivityError`，不吞其它异常。
  - `InboundWorkflow.on_agent_error`（dispatcher 与 guest 共用）记录异常，发送固定英文回复 `AGENT_UNAVAILABLE_REPLY`（`Sorry, the service is temporarily unavailable. Please try again later.`，`biz="round_finish"`，沿用当前批次的 `reply_to_message_id` 与 `conversation_id`），随后对当前批次执行 `ActivityMarkMessageDispatchFinish` 并清空 `_running_message_id`；`GuestWorkflow.run` 在 `agent_failed` 时直接返回，跳过注册检查与 handoff 收尾。
  - `WorkerWorkflow.on_agent_error` 记录异常、通过 `ActivityFindSubTask` 取子任务信息，用 `emit_status_event(status="error")` 通知 dispatcher 并 `ActivityMarkSubTaskFinished`，把 session 的 `task_management_status` 设为 `error`；`WorkerWorkflow.run` 在 `agent_failed` 时直接返回，跳过 `finish_if_unreported` 与 continue-as-new；`finish_if_unreported` 复用同一 `mark_sub_task_failed` 路径。

### 发布注意

- **正常路径无 workflow 命令变化**：新增的 `ActivitySendMessage` / `ActivityMarkMessageDispatchFinish` / `ActivityFindSubTask` / `ActivityMarkSubTaskFinished` / `emit_status_event` 只在 `agent.run` 失败的 `on_agent_error` 路径调用，正常对话 / 任务的命令序列不变；在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / crontab workflow 无需 drain / terminate。
- **行为变化**：模型 provider 持续不可用时，原来无限重试挂住，现在最多尝试 10 次后失败——dispatcher / guest 给用户一条暂不可用回复并结束当前轮，worker 子任务标记失败并通知 dispatcher；失败批次之外的 pending 消息不在本实例立即重试（仍在 init param 中随 workflow 结束，由 bridge 的 1 小时兜底重投未被标记完成的 dispatch history）。
- **已进入重试中的模型 activity**：Temporal 按历史记录的重试策略重放，滚动窗口内已在无限重试中的 activity 沿用旧策略；新发起或在途 workflow 后续新调度的模型 activity 使用 10 次上限。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证六个 Deployment rollout。

## Alternatives considered

**只升部分 Deployment**——六份清单是同一个镜像，只改一部分会让同一服务不同进程版本漂移；`AgentWorkflow` / `InboundWorkflow` / 模型调用客户端都是共享代码，六个进程一起升才能让失败收尾行为一致。落选。

**把 `migration` 顺手也改个 tag**——0.0.39 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线，不能因为主镜像升级就顺带改。落选。

**在清单侧做任何配套改动（环境变量、探针、资源等）**——上游变更只涉及模型调用的重试策略与失败收尾逻辑，没有新增可配置项；清单保持只换 tag。落选。

## Consequences

- 单次模型 activity 最多执行 10 次；连续可重试失败后该次 `agent.run` 失败并触发对应 workflow 的失败收尾，不再无限挂起。
- dispatcher / guest 的用户侧失败反馈是固定英文暂不可用回复；worker 子任务失败会以 `status=error` 状态事件通知 dispatcher 并标记 finished。
- 失败时未进入当前批次的 pending 消息留给 bridge 的 1 小时兜底重投；当前批次已回复并标记完成，不会被重投。
- 六份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.38..worker-0.0.39`（`c52468b`、`5509d5c`）与 `git diff --stat worker-0.0.38..worker-0.0.39`（`chat_client.py` / `trim_state.py` / `agent_workflow.py` / `guest.py` / `inbound_workflow.py` / `worker.py` 与上游 note）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.39' namespaces/faary` 为六处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 0.0.38（上一版本）](2026-12-17-upgrade-faary-agent-worker-0.0.38.md)
- [agent-worker 0.0.36（子任务与消息 id 解绑、`finish_if_unreported` 兜底路径，本次失败收尾复用其通知 + 标记逻辑）](2026-12-17-upgrade-faary-agent-worker-0.0.36.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.39` tag（`5509d5c`）
- 上游 note `.agents/notes/implemented/bug-fix/2026-12-17-model-call-retry-limit.md` 与 `2026-12-17-agent-run-error-handling.md`（跨仓库，无法用相对链接）
