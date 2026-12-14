# Agent Note: 升级 faary/agent-worker 到 0.0.32（trigger 的 is_last 标记）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.31`。定时任务的 `CrontabDispatcherWorkflow` 在写 `trigger_message` 后才检查 Temporal Schedule 是否还有未来动作，因此 trigger 正文不携带「这是最后一次触发」的信息。一次性任务，或设了 `end_at` 的周期性任务的最后一次触发，模型无法区分它与普通周期触发，不会主动告诉用户后续不再有提醒。

上游 `worker-0.0.32`（单个提交 `afd7885`，Mark last crontab trigger runs）在写 trigger 前先检查 schedule 是否还有未来动作，把结果作为 `is_last` 标记写进 trigger 正文，并在 `crontab_instructions.md` 中指示模型在 `is_last: true` 且合适时用自然语言告知用户这是最后一次。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.31` 升到 `0.0.32`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.31..worker-0.0.32` 不含 `migrations/` 变更，schema 不变。
3. **不新增环境变量 / Secret / IAM**：本版本只改 `CrontabDispatcherWorkflow`、`crontab_instructions.md` 与上游文档。
4. **同步清单注释与文档**：crontab-dispatcher / dispatcher 清单的 crontab 注释改为触发前检查与 `is_last` 现状；`IMAGE_TAG_HISTORY.md`、`README.md`、`PROJECT_STRUCTURE.md`，以及 0.0.25 / 0.0.27 note 中关于触发顺序的事实。

### 上游 0.0.32 的行为（`xxx.agent`）

单个提交 `afd7885`：

- `crontab_dispatcher.py`：`ActivityScheduleHasNextAction` 的调用从写完 trigger 并唤醒 dispatcher 之后移到开头，结果写入 trigger 正文的 `is_last: true|false`（`has_next` 为假时 `true`，即一次性任务或带结束时间的周期任务最后一次）；没有未来动作时的 `finish_crontab_job` + `cancel_schedule` 收尾逻辑不变。
- `crontab_instructions.md`：trigger 示例增加 `is_last: false`；说明 `true` 时在合适时机自然告知用户这是最后一次（不提及字段本身），`false` 时不提。
- 上游 note 与 `PROJECT_STRUCTURE.md` 同步描述新顺序。

### 发布注意

- **无 migration 变更，也无需先升 migration**：migration 仍为 `0.0.5`。
- **workflow 命令序列**：dispatcher / guest / worker / bridge 的命令序列不变，在途 workflow 无需 drain；`CrontabDispatcherWorkflow` 的 `schedule_has_next_action` 命令从写 trigger 之后移到之前，命令顺序改变。该 workflow 只在定时触发时短时运行，滚动窗口内恰停在写入前后的在途实例可能重放失败，必要时 terminate。
- **指令生效时机**：`crontab_instructions.md` 在 dispatcher workflow 启动时构建一次，已有会话要等下次 continue-as-new 或新建会话才看到 `is_last` 说明；crontab-dispatcher 侧的新 trigger 正文立即生效（旧会话读到未知字段也不会报错）。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。

## Alternatives considered

**同轮升级 migration 镜像**——`worker-0.0.31..worker-0.0.32` 没有 `migrations/` 变更，最新仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。
**只升 `agent-worker-crontab-dispatcher` 与 `agent-worker-dispatcher`**——同一镜像被六份 Deployment 共用，且 dispatcher 的 crontab 指令也随镜像变更；只升部分进程会让同一镜像出现两个 tag。落选。
**不由上游改 trigger 而让模型自己查 schedule 判断最后一次**——Temporal Schedule 状态只在 activities / crontab-dispatcher 侧可查，模型轮次里再调用会多一次往返且依赖模型主动调用；上游把结果直接放进 trigger 正文。落选。

## Consequences

- 一次性任务与带 `end_at` 的周期任务最后一次触发时，模型知道 `is_last: true`，可在合适时告知用户后续不再有提醒；普通周期触发不提及。
- `CrontabDispatcherWorkflow` 在每次触发时先查 schedule 再写 trigger，若 `schedule_has_next_action` 因 Temporal 错误失败，本次 trigger 写入会被推迟并重试（与 0.0.27 起收尾检查的错误语义一致）。
- 六份 Deployment 的镜像 tag 仍需一起维护。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status` 各 Deployment，创建一次性任务后确认 trigger 正文含 `is_last: true` 且模型最后一条回复说明这是最后一次）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.31..worker-0.0.32`（单个提交 `afd7885`）与 `git diff --stat worker-0.0.31..worker-0.0.32`（只改 `crontab_dispatcher.py`、`crontab_instructions.md`、上游 note / PROJECT_STRUCTURE，无 `migrations/`）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.32' namespaces/faary` 为六处、`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染校验通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.25 升级与 crontab-dispatcher](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)
- [agent-worker 0.0.27 升级（一次性定时任务与 schedule 时间窗口）](2026-12-14-upgrade-faary-agent-worker-0.0.27.md)
- [agent-worker 0.0.31 升级（一次性定时任务改用 calendar schedule）](2026-12-14-upgrade-faary-agent-worker-0.0.31-and-site-0.0.12.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.32` tag（`afd7885`）
