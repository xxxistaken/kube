# Agent Note: 升级 faary/agent-worker 到 0.0.27（一次性定时任务与 schedule 时间窗口）

Status: implemented

## Problem

上游 `xxx.agent` 的 `worker-0.0.27`（提交 `4091ded`，前置构建优化 `2019fed`）扩展了用户定时任务（crontab）能力：

- `interval` / `calendar` 两类 schedule 新增可选的 `start_at` / `end_at` 绝对时间窗口（必须带时区偏移的 ISO 8601，`end_at > start_at`），模型需要能用时间窗口限定任务生效区间；
- 支持一次性任务：用精确到 `year` / `month` / `day_of_month` / `hour` / `minute` / `second` 的日历 schedule 表达；`start_at` / `end_at` 时间窗口只用于周期性任务，0.0.31 起明确禁止用短 interval 加窗口表达一次性任务（见 [0.0.31 note](2026-12-14-upgrade-faary-agent-worker-0.0.31-and-site-0.0.12.md)）；
- 一次性任务触发完后，`CrontabDispatcherWorkflow` 检查 Temporal Schedule 是否还有下一次动作：没有就通过新的 `finish_crontab_job` database activity 条件把 `crontab.schedule_id` 置空，并删除已经耗尽的 Temporal schedule，使其从有效任务列表中自动消失；
- 工具描述与 `crontab_instructions.md` 同步补充上述一次性任务与时间窗口的用法。

`faary` 的六份 agent-worker Deployment 仍 pin 在 `0.0.26`，不升级就仍然只支持周期性任务，模型无法创建带时间窗口或触发后自动收尾的一次性任务。

## Decision

1. **六份主容器一起从 `faary/agent-worker:0.0.26` 升到 `0.0.27`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.26..worker-0.0.27` 不包含 `migrations/` 变更；收尾只用既有的 `crontab` 表与 `schedule_id` 列（把 `schedule_id` 置空，不新增列），schema 不变。
3. **不新增环境变量 / Secret / IAM**：本版本没有新增 CLI 参数或必需环境变量，也没有新的 AWS 权限或 gRPC 调用。新增的 `finish_crontab_job` database activity 与 `schedule_has_next_action` temporal activity 注册在同一个镜像的 activities worker 上。
4. **更新 crontab-dispatcher / dispatcher 清单注释**：描述触发后的 schedule 检查与一次性任务收尾、以及 schedule 的 `start_at` / `end_at` 时间窗口，保持注释只写现状。

### 上游 0.0.27 的行为

两个 commit：

- `2019fed` 优化 `worker.dockerfile` 的构建阶段，让依赖安装层可复用缓存；只影响镜像构建，不改变运行时内容或行为；
- `4091ded` 增加一次性 crontab 任务与 schedule 时间窗口：
  - `activity_models.py` 的 `ScheduleTypeInterval` / `ScheduleTypeCalendar` 新增可选 `start_at` / `end_at`（`AwareDatetime`，模型层校验 `end_at > start_at`），`temporal_activities.py` 把它们映射到 Temporal `ScheduleSpec.start_at` / `end_at`；
  - `crontab.py` 工具描述与 `crontab_instructions.md` 增加一次性任务写法（0.0.27 当时允许精确日历字段或短 interval + 目标前后半个 interval 的 `start_at` / `end_at` 窗口；0.0.31 起改为一次性任务一律用 calendar schedule，见 [0.0.31 note](2026-12-14-upgrade-faary-agent-worker-0.0.31-and-site-0.0.12.md)）；
  - 新增 `ActivityScheduleHasNextAction`（`schedule_has_next_action`，Temporal `describe` 读取 `info.next_action_times`，schedule 已不存在按无后续处理）与 `ActivityFinishCrontabJob`（`finish_crontab_job`，按 `id + uid + schedule_id` 条件把 `schedule_id` 置空，返回是否更新行）；
  - `CrontabDispatcherWorkflow` 在写 `trigger_message` 并 signal-with-start 唤醒 `dispatch-{uid}` 之后，调用 `schedule_has_next_action`；若没有未来动作，先调用 `finish_crontab_job`，再调用 `cancel_schedule` 删除耗尽的 Temporal schedule（重试最多 3 次，删除失败只记日志、不影响已送达的 trigger）。该检查与清理对所有 schedule（包括周期性任务）都会执行，只是周期性任务通常仍有下一次动作而直接返回。（0.0.32 起该检查移到写 `trigger_message` 之前，并把结果作为 `is_last` 标记写进 trigger 正文，见 [0.0.32 note](2026-12-14-upgrade-faary-agent-worker-0.0.32.md)。）

### 发布注意

- **无 migration 变更，也无需先升 migration**：migration 仍为 `0.0.5`；`finish_crontab_job` 只更新既有 `crontab.schedule_id`。
- **workflow 命令序列**：dispatcher / guest / worker / bridge 的既有命令序列不变；新增的 `schedule_has_next_action` / `finish_crontab_job` / `cancel_schedule` 只追加在 `CrontabDispatcherWorkflow` 原有「写 trigger → 唤醒 dispatcher」命令之后（0.0.32 起 `schedule_has_next_action` 移到写 trigger 之前，见 [0.0.32 note](2026-12-14-upgrade-faary-agent-worker-0.0.32.md)）。在途 workflow 无需 drain / terminate；滚动窗口内若旧 activities worker 尚未认识新 activity，Temporal 会重试直到新 activities Ready（期间 crontab 触发 workflow 会等待）。
- **指令与工具描述生效时机**：`crontab_instructions.md` 与工具描述在 workflow 启动时构建一次，已有 dispatcher 会话要等下次 continue-as-new 或新建会话才看到一次性任务与时间窗口的说明；一次性任务的收尾逻辑在 crontab-dispatcher worker 侧立即生效。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。
- **文档同步**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史、`README.md` 与 `PROJECT_STRUCTURE.md` 的 crontab 描述已在本变更中同步。

## Alternatives considered

**为一次性任务新增独立的任务类型 / schema 字段（如 `one_off` 或 `repeat_count`）**——需要新增 migration 与改表，且上游已经用既有日历/interval 模型加 `start_at` / `end_at` 表达一次性任务；消费方必须跟随新的协议字段。落选。

**同轮顺手升级 migration 镜像到更高 tag**——`worker-0.0.26..worker-0.0.27` 没有 `migrations/` 变更，最新 migration tag 仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。

**只更新 `agent-worker-crontab-dispatcher` 与 `agent-worker-activities`**——同一镜像被六份 Deployment 共用，且 dispatcher 的 crontab 工具描述 / 指令也随镜像变更；只升部分进程会让同一镜像出现两个 tag，工具 schema 与 activity 注册版本不一致。落选。

**由 dispatcher 在回复后自行判断并清理一次性任务**——调度与触发状态在 Temporal Schedule 上，只有 `CrontabDispatcherWorkflow` 能在每次触发后读取 schedule 的下一次动作并可靠地做收尾；放在模型轮次里会依赖模型是否回复或调用工具。落选。

## Consequences

- 用户可以用一次性任务（精确日期时间或相对时间窗口）创建提醒；触发后任务自动变为失效并删除对应的 Temporal schedule，不再出现在 `crontab__find_jobs(must_active=True)` 列表。
- 定时任务 schedule 的 `start_at` / `end_at` 变为持久化在 `crontab.schedule` JSON 里的可选字段；创建时若填了已过去/永不命中的时间，Temporal 不会触发，任务会保持有效（上游已知缺口，创建路径不校验至少有未来触发）。
- 收尾检查与用户同时更新 schedule 存在很小的竞态窗口（上游注明的已知边界）；条件更新 `id + uid + schedule_id` 可避免覆盖期间被用户改过/取消的任务。
- 六份 Deployment 的镜像 tag 仍需一起维护。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status deploy/agent-worker-crontab-dispatcher` 等），并验证创建一次性任务后到点触发、任务自动失效。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.26..worker-0.0.27` 与 `git diff --stat worker-0.0.26..worker-0.0.27`：两个提交、无 `migrations/` 变更。
- 清单侧核对 `grep -rn 'agent-worker:0.0.27' namespaces/faary` 为六处，`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染校验通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.25 升级与 crontab-dispatcher](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)
- [agent-worker 0.0.26 升级](2026-12-14-upgrade-faary-agent-worker-0.0.26.md)
- 上游源码仓库 `.agents/notes/implemented/feature/2026-12-14-crontab-scheduled-tasks.md`

