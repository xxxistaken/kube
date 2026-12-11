# Agent Note: agent-worker 0.0.24——跨 agent 短时排序门闩（semaphore）

Status: implemented

## Problem

线上 `faary` 的五个 agent-worker Deployment 仍 pin 在 `faary/agent-worker:0.0.23`。源码仓库 tag `worker-0.0.24` 相对 `worker-0.0.23` 有两个 commit：

- `2bc0521` feat(schedule): add a cross-agent semaphore primitive——新增跨 agent 的短时排序门闩：`semaphore` 信号 + `schedule/semaphore.py` 的契约 + activities 上的 `signal_semaphore` activity；`InboundWorkflow` 在每轮开始与轮次清空后等待 hold；guest 注册/绑定成功后先在 `dispatch-{uid}` 上挂 hold，`send_handoff` 写完 trigger 并发出 `trigger` 信号后才释放。要解决的是游客 onboarding 的竞态：用户注册后的第一条消息已按新 uid 路由到 dispatcher，而 guest 还要再跑一轮生成 handoff 摘要、写 `trigger_message`、唤醒 `dispatch-{uid}`，dispatcher 可能在 handoff 写入之前就用旧上下文回复。
- `8a95ae1` refactor(activity): drop iso_now and use workflow.now() for history keys——删除一直没有调用方的 `ActivityIsoNow` / `MiscActivities.iso_now`，并把 `InboundWorkflow.on_round_finish` 的历史快照 key 从「先调 local `utc_now` activity」改成 `workflow.now()`（`utc_now` 仍由 `TimeAwarenessContext` 使用）。

用户的要求是：把 `faary/agent-worker` 升到 `0.0.24`。

## Decision

1. **五份清单一起升**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge` 的主容器全部 `0.0.23` → `0.0.24`。同一个镜像被五个进程共用，只改一部分会让同一 Pod 跑两个 tag、五个进程版本漂移。
2. **迁移不动**：`worker-0.0.23..worker-0.0.24` 没有 `migrations/` 改动（`git diff --stat -- migrations` 为空），源码仓库也没有 `migration-0.0.5` tag；`agent-worker-migration` 保持 `0.0.4`，不为版本号整齐而升。
3. **不新增环境变量 / Secret / CLI 选项**：hold 的 TTL（默认 60s、1–300s）与单次等待上限（60s）都是代码内固定值，没有注入点；清单除镜像 tag 外一行不改，`LOG_STREAM`、`AI_*`、`USE_FACILITIES`、`FACILITIES_REDIS_HOST` 等既有变量与取值全部不变。
4. **发布前 drain / terminate 在途 workflow**：0.0.24 改变了 workflow 的命令序列——`on_round_finish` 每轮少一条 local `utc_now` activity 命令（`workflow.now()` 不产生命令）；`GuestWorkflow.send_handoff` 在 trigger 之后多一条 `signal_semaphore` activity 命令。旧 history 重放到这些点会报非确定性错误，workflow task 反复失败。发布前先 drain / terminate 在途的 `dispatch-{uid}`、`guest-{identity_id}`、`subtask-*`（`bridge` 不跑 workflow，不受影响）。这与 0.0.22 的 `put_log` 属于同一类约束。
5. **滚动窗口允许新旧混跑，代价是排序保护暂时失效**：五份 Deployment 由同一次 `apply` 滚动，镜像版本短暂共存。旧 dispatcher 实例没有 `semaphore` 信号处理器，Python SDK 会把未知信号缓冲（`_apply_signal_workflow` 找不到 handler 就放进 `_buffered_signals`），不会让 workflow task 失败；该实例这次执行里不响应 hold，只是这段时间没有排序保护。旧 activities worker 没有 `signal_semaphore` activity 时，guest 侧的调用按默认 `schedule_to_close_timeout=10s`（重试最多 3 次都包含在这个预算内）超时后由 `signal_guest_handoff_semaphore` 捕获 `ActivityError` 并记日志，最多让那一轮慢约 10s，不影响注册与 handoff 主流程。
6. **注释只写现状**：门闩没有部署侧配置，五份清单本次只换 tag，不改注释；行为与版本历史写在本文件与 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
7. **未 apply**：`faary` 不是 `development` 单元，按[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，发布由人确认后执行 `./namespaces/faary/apply.sh`。

## 上游 0.0.24 的行为边界

- **信号与载荷**：新增 `SignalNames.semaphore`，载荷是 `schedule/semaphore.py` 的 `SemaphoreSignal(name, holder, op, ttl_seconds)`；`op="start"` 挂 hold、`op="finish"` 释放。`ttl_seconds` 默认 60、限定 1–300，由目标侧用 `workflow.now() + ttl` 换算成绝对时间，避免发送方时钟偏差与信号排队导致 hold 一到就过期。
- **hold 有归属**：`InboundInitParam.semaphores` 是 `dict[str, SemaphoreHold]`，每条记录 `holder` 与 `expire_at`；`finish` 只释放 holder 匹配的 hold，避免多个 agent 用同名 hold 时互相误释放。guest handoff 的 holder 是稳定的 `guest-{identity_id}`，name 是 `SemaphoreNames.guest_handoff`。
- **投递是通用 activity**：`ActivitySignalSemaphore(workflow_id, signal, start_target)` 在 `activities` 队列执行。`start_target` 为 None 时只对运行中的目标 `get_workflow_handle().signal()`，目标不在（`RPCError` + `NOT_FOUND`）按 no-op 返回 False；非 None 时走 signal-with-start，由调用方给出目标 workflow、task queue 与 init param。目前只有 guest→dispatcher 的 `start` 使用 signal-with-start（目标空闲时也要先拦住），`finish` 只投递给运行中的目标。
- **等待位置与 fail-open**：目标侧的等待都在 `InboundWorkflow`——`on_round_start` 每轮取批之前等一次（覆盖「消息先进 pending、hold 后到」），`on_rounds_drained` 在轮次清空后若还有 hold 就保持实例存活继续等，释放/过期后如果等到了新消息则返回 True 让 `run_agent` 重新进入轮次循环。`wait_semaphores()` 用 `workflow.wait_condition(..., timeout=min(最早 expire_at, now + 60s))`，每次最多等 60s；到点仍有 hold 就记 warning 并清掉这些 hold 继续回复（fail-open），hold 自身过期也会被裁剪。
- **hold 不是待处理工作**：`has_pending_work` 只认 trigger / pending，hold 只决定「要不要继续等」；否则只为 hold 唤醒的实例会拿空批次调用模型一次。
- **跨实例**：`InboundWorkflow.should_continue_as_new` 把未过期 hold 也算进去，收尾阶段到达的 `start` 会经 continue-as-new 带到下一次执行（init param 重建），不会随实例结束静默丢失；但 hold 不落库，只对当前执行与它 CAN 之后的执行有意义。
- **guest handoff 的用法**：`register_channel_account` / `bind_channel_account` 成功后（`identity.user_id` 非空）best-effort 挂 hold；`GuestWorkflow.send_handoff` 的顺序固定为「写 `trigger_message` → `trigger` 信号 → 释放 hold」，释放放在 `finally`，trigger 失败也会释放，不会让 dispatcher 空等到 hold 的 TTL。反过来先释放的话，dispatcher 可能在 trigger 到达前就结束当前实例，trigger 轮只能靠 continue-as-new 或新实例补跑，所以顺序不能调换。start / finish 失败只记日志，不影响注册与 handoff 主流程。
- **删除 `iso_now`**：删除前它已经没有调用方（`TimeAwarenessContext` 早已改用 `utc_now`），所以任何在途 history 都不会引用它，删除不改变 workflow 命令；`utc_now` 保留，`TimeAwarenessContext` 仍是它唯一的调用方，模型可见时间不受影响。
- **历史快照 key**：`on_round_finish` 的 `history/...` key 改用 `workflow.now()` 后，时间精度与取值来源从 activity 的 wall clock 变成 workflow 的确定性时间；归档路径格式与 `quiet_fail` 语义不变，只是不再为 key 多付一次 activity 往返。
- **不涉及**：无新环境变量 / Secret 键 / CLI 选项、无 IAM 权限变化、无 protobuf / schema 变更、无新的远端服务依赖（`signal_semaphore` 用的还是已有的 Temporal client）。

## 发布与滚动

- **先清空在途 workflow**：`dispatch-{uid}` / `guest-{identity_id}` 常在两次消息之间保持打开，`subtask-*` 可能长时间运行，都不能等它们自然结束；发布前对这三类 workflow 做 drain 或 terminate，确认没有旧 history 还在被重放，再 `apply` 滚动。只读查看在途 workflow 与 terminate 的命令形状（`temporal-admintools` + `--namespace default`）沿用 [facilities 覆盖 note](../architecture/2026-12-07-faary-facilities-content-override-global.md#与在途-workflow-的关系) 记录的做法。
- **会话不会丢**：session 每轮已写 S3（`session/<workflow_id>.json`），terminate 后新消息会按同一 workflow id 重建并恢复会话；丢的是还没发出的 pending 批次、dispatch history 的 in-flight 标记与可能存在的 hold。
- **门闩会拖慢首条回复**：hold 存活期间 dispatcher 最多等到 handoff 完成（正常几秒），释放后立刻继续；handoff 超过 60s 未完成时 dispatcher fail-open 先回复，排序保护失效。
- **空闲 dispatcher 可能多活约 60s**：为了 hold 保持一个 workflow execution 打开，期间 `start` / `finish` 还可能各自拉起一个只处理信号的实例；这是短时语义的一部分，不是泄漏。
- **可观测性**：门闩没有查询接口，排查依赖 hold / release / timeout 与 `signal_semaphore` 的日志（`semaphore held` / `semaphore released` / `semaphore wait timed out`）。

## Alternatives considered

**不 drain，直接滚动**——`on_round_finish` 的 `utc_now` 命令被移除，旧 history 重放到该点必然报非确定性错误，workflow task 反复失败直到被 terminate，期间用户的会话卡住；比主动 drain 更难收拾。落选。

**只升 guest 与 dispatcher（门闩的两端），activities / worker / bridge 暂缓**——五份 Deployment 是同一个镜像、同一条版本线，拆开只会让同一 Pod 跑两个 tag、五个进程版本漂移；而且 `signal_semaphore` 在 activities 上，activities 不升时门闩根本无法投递。落选。

**把 TTL 或等待上限做成环境变量**——上游把默认值、上下限与 fail-open 语义写死在代码里，是为了让 hold 必然短命；开放成清单配置会让人把它当成长时间锁，反而破坏「短时安全网」的定位。落选。

**同轮把 `agent-worker-migration` 升一版**——区间没有 `migrations/` 变更，升了只会让 init 容器多跑一次无意义的 `up`。落选。

**用 workflow 内的实验性 signal API 代替 activity**——signal-with-start 需要到不在运行的 `dispatch-{uid}` 上投递，activity 侧持有 Temporal client、与 bridge 的 trigger 唤醒走同一条成熟路径；workflow 内 API 在 Python SDK 里仍是实验特性。落选。

**先确认 ECR 已有 `0.0.24` 再改清单**——本机 AWS 身份没有 `ecr:DescribeImages` 权限，无法核对；`worker-0.0.24` tag 存在，`docker_build.sh` 只在 `docker push` 成功后才创建本地 tag，据此推断已推送。落选，保持配置先行的顺序。

## Consequences

- 游客注册/绑定的竞态得到修复，但只在 hold 存活期内（默认 60s、最长 300s）；handoff 超时后 dispatcher 会正常回复，顺序保护失效。
- 每轮多一次 hold 检查（`wait_semaphores` 在无 hold 时直接返回），没有 hold 的会话几乎没有额外开销；有 hold 时 `wait_condition` 最多拖 60s。
- `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 的命令序列改变，所有在途 workflow 必须 drain / terminate；这是一次性的运维成本，不改变后续版本的语义。
- 删除 `iso_now` 后 activities worker 少注册一个 activity；没有调用方，回退旧镜像也不会因为缺 handler 出问题。
- 清单只换五处 tag：不需要迁移、不需要改 Secret、不需要动 IAM；`imagePullPolicy: IfNotPresent` 下换 tag 会重拉，复用旧 tag 则要 `kubectl -n faary rollout restart`。
- 未在集群里验证，也没有验证上游 note 列出的三条联调路径（guest 注册 → dispatcher 空闲实例等待 → handoff finish 后回复；hold 超过 60s fail-open；收尾阶段的 hold 经 continue-as-new 携带）。

## Testing

2026-12-11 只读校验：

- `kubectl kustomize namespaces/faary` 渲染通过：五处主容器都是 `faary/agent-worker:0.0.24`，init `migrate` 仍是 `faary/agent-worker-migration:0.0.4`；其余对象（环境变量、探针、资源、安全上下文）与改前逐行一致，diff 只有五行 `image:`。
- 仓库内 grep 确认没有清单再引用 `faary/agent-worker:0.0.23`；只剩历史 note 里的记录（0.0.23 升级 note 的 Testing 与 deployments note 的版本历史）。
- 没跑成 `kubectl diff -k` / `apply.sh --dry-run`：本机 orbstack 集群（`k8s.orb.local:26443`）不可达，`kubectl get ns` 报 `couldn't get current server API group list: Get "https://k8s.orb.local:26443/api?timeout=32s": EOF`，与上一版相同；没有创建或修改任何集群对象。
- 源码侧用 `git log/diff worker-0.0.23..worker-0.0.24` 核对：只有上面两个 commit，`migrations/` 无 diff，`git tag -l 'migration-*'` 最新仍是 `0.0.4`；没有 CLI 选项、环境变量或 Secret 键变化。
- 无法从本机确认 ECR 里已有 `0.0.24`：本机 AWS 身份没有 `ecr:DescribeImages` 权限；依据是 `docker_build.sh` 只在 push 成功后建 tag。
- 未跑真实 Temporal：门闩的等待 / fail-open / CAN 携带与 guest→dispatcher 的端到端顺序需要发布后联调验证。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.23 与 facilities site 0.0.11](2026-12-11-upgrade-faary-agent-worker-0.0.23-and-site-0.0.11.md)
- [guest onboarding handoff](2026-12-07-add-faary-agent-worker-guest-handoff.md)
- [agent-worker 0.0.22（用量日志 / LOG_STREAM，同属需 drain 的命令序列变更）](2026-12-10-upgrade-faary-agent-worker-0.0.22.md)
- [facilities 内容覆盖对所有会话生效（含 drain / terminate 的命令形状）](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [清单注释只写现状](../process/2026-12-08-keep-manifest-comments-current-state.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 上游设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/architecture/2026-12-11-cross-agent-semaphore.md`（跨仓库，无法用相对链接）。
