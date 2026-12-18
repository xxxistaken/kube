# Agent Note: 升级 faary/agent-worker 到 0.0.40（worker 子任务响应 abort）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.39`，migration 为 `0.0.6`。上游 `worker-0.0.40` 相对 `worker-0.0.39` 有 4 个提交（`81f28fa`、`dacbcbf`、`bbf22f3`、`57cf17e`），主要修正子任务取消链路：

- `task_management__cancel_sub_task` 过去只向 worker workflow 投递 `abort` 信号，而 `WorkerWorkflow` 没有 handler，信号被 SDK 缓冲后忽略；即使注册了 handler，`agent.run` 也不会因为一个布尔标记自动停住，被取消的 worker 仍会继续跑完当前轮、处理 pending 消息，甚至 continue-as-new 后继续执行。
- 另外 `cancel_sub_task` 传给 `ActivitySubTaskDispatch` 的 `signal_arg` 之前是 `[reason]` 列表，而 handler 参数声明为 `reason: str`，类型不匹配。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.39` 升到 `0.0.40`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.40 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：清单除六处 worker tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.40 的行为（`xxx.agent`）

- `81f28fa`（stop worker sub-task on abort signal）：
  - `AgentWorkflow` 统一保存 `agent_aborted` 与 `abort_reason`，新增 `@workflow.signal(name=SignalNames.abort)` 的 `on_abort`（基类默认只记录 warning 并置标记）；`can_run_next_round` 与 `should_continue_as_new` 在 abort 后都为 false，保证停下后不再开新一轮、也不会把剩余 `pending` 带进下一次执行。
  - 终止 agent 运行通过 chat middleware 完成：`AgentWorkflow.create_abort_chat_mw()` 在模型调用前后检查 `agent_aborted`，命中时抛出 `MiddlewareTermination`，结果是一个只含 `ABORT_MESSAGE`（`<aborted!>`）的 `ChatResponse`。已经开始的模型 / 工具步骤不被打断，在当前步骤结束后停止，不开始下一步；不使用 asyncio task cancel，避免 session 停在损坏状态。
  - `WorkerWorkflow` 自己注册 `abort` handler；`decide_final_reply` 在 abort 时返回 `None`，所以 `on_round_finish` 仍正常标记当前批次 dispatch history 完成、归档历史并清空 `_running_message_id`，但不会把 `ABORT_MESSAGE` 发给用户。
  - `WorkerWorkflow.finish_if_unreported` 增加 abort 分支：若子任务尚未落 `finish_at`，清空 `pending` / `initial_message` / `has_trigger` / `semaphores`，用 `mark_sub_task_failed` 写 `status=error` 状态事件（detail 带取消原因）并落 `finish_at`；若已经上报过终态则保持原记录。取消不会伪装成 `finished`，因为结果是用户尚未拿到的半成品。
  - `WorkerWorkflow.run` 在执行 agent 之前、`run_agent` 之后以及收尾 activity 期间都检查 abort；`InboundWorkflow.wait_semaphores` 在 abort 时清空 semaphore 并立即返回，不再等满 60 秒。
  - 修正 `cancel_sub_task` 的信号参数：`ActivitySubTaskDispatch` 内部调用 `h.signal(name, signal_arg)`，`signal_arg` 改为字符串 `reason`；任务管理工具描述与 `task_management_instructions.md` 同步为「当前步骤结束后停止并上报 `error`」。
- `dacbcbf`（`get_usage_item` logs and overloads）与 `bbf22f3`（code polish）：新增 `helpers.get_usage_item`（带 overload 与日志），兼容 usage 字段缺失、`int` 或可解析为 `int` 的字符串，统一 `AgentUsageLog` 各 token 字段的取值；`inbound_workflow.py` 加一条 pyrefly 忽略注释。用量日志语义不变。
- `57cf17e`（remove redundant `--no-dev` flag）：`worker.dockerfile` 的 `uv sync --locked --no-dev` 改为 `uv sync --locked`（镜像已设 `UV_NO_DEV=1`，等价）；运行时内容不变。

### 发布注意

- **正常路径无 workflow 命令变化**：新增的 `abort` handler 与 chat middleware 只在收到取消信号时改变流程；普通消息 / 子任务的 activity 与 timer 命令序列不变；在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / crontab workflow 无需 drain / terminate。
- **行为变化**：`cancel_sub_task` 不再是「只停止后续工作」的弱承诺——worker 会在当前模型 / 工具步骤结束后停住，跳过剩余轮次与待处理消息，不会 continue-as-new；被取消的子任务以 `status=error` 结束并带取消原因，dispatcher 收到状态事件后不会把它当作成功结果。已经上报的 `finished` / `error` 不会被迟到的 abort 覆盖；等待用户确认中且尚未落 `finish_at` 的任务若被 abort 会落终态。
- **滚动窗口**：旧 worker 镜像不认识 `abort` 信号（仍按旧行为继续跑），新镜像收到 `abort` 才生效；滚动更新期间已发给旧实例的取消不会追溯停止，必要时重发或 terminate。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证六个 Deployment rollout。

## Alternatives considered

**只升 `agent-worker-worker` 一份清单**——六份清单是同一个镜像、六个进程共用同一份代码；只改 worker 会让同一服务版本漂移，且 `AgentWorkflow` / `InboundWorkflow` 是共享代码。落选。

**把 `migration` 顺手也改个 tag**——0.0.40 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线，不能因为主镜像升级就顺带改。落选。

**在清单侧做任何配套改动（环境变量、探针、资源等）**——上游变更只涉及取消信号处理、用量取值 helper 与 Dockerfile 构建参数，没有新增可配置项；清单保持只换 tag。落选。

**因为 signal handler 变化而要求发布前排空所有在途 workflow**——新增 handler 在正常路径不产生新的 Temporal 命令，旧历史重放安全；只有收到 `abort` 信号的 worker 会按新语义提前停止，这正是取消功能的目的。全量排空代价大且无必要。落选。

## Consequences

- 被取消的子任务会在当前步骤结束后停止，以 `status=error` 状态事件通知 dispatcher，并在 detail 中带上取消原因（截断到 1000 字符）。
- 取消过程中当前批次仍正常完成 dispatch history 归档；用户不会收到 `<aborted!>` 占位消息，用户可见说明由发起取消的一方决定。
- 已经完成的 `finished` / `error` 上报不会被迟到的 abort 覆盖；`waiting_confirmation` 且尚未落 `finish_at` 的任务被 abort 后会落终态。
- 六份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.39..worker-0.0.40`（`81f28fa`、`dacbcbf`、`bbf22f3`、`57cf17e`）与 `git diff --stat worker-0.0.39..worker-0.0.40`（`agent_workflow.py` / `worker.py` / `inbound_workflow.py` / `task_management.py` / `helpers.py` / `worker.dockerfile` 等与上游 note）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.40' namespaces/faary` 为六处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`kubectl create --dry-run=client` 与 `git diff --check` 通过。

## Related

- [agent-worker 0.0.39（上一版本）](2026-12-17-upgrade-faary-agent-worker-0.0.39.md)
- [agent-worker 0.0.36（子任务与消息 id 解绑，abort 涉及的 `finish_if_unreported` 路径）](2026-12-17-upgrade-faary-agent-worker-0.0.36.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.40` tag（`81f28fa`）
- 上游 note `.agents/notes/implemented/architecture/2026-12-18-worker-abort.md`（跨仓库，无法用相对链接）
