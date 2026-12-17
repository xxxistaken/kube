# Agent Note: 升级 faary/agent-worker 到 0.0.36（子任务与消息 id 解绑、重启已完成子任务与查询过滤）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.35`，migration 为 `0.0.5`。上游 `worker-0.0.36`（提交 `c9b9c3f`，与 `migration-0.0.6` 同提交；相对 `worker-0.0.35` 还有 `b4687b5` / `1f31a4a` / `9992a3e` / `a00aeff` / `ede396f`）改变子任务生命周期与数据模型：

- `create_sub_task` 原先强制传入用户 `message_id`，但 `create_message_id` / `update_message_id` 没有查询消费方，且 worker 必须靠带消息的 `dispatch` 信号启动。
- `find_sub_task` 固定只查 1 天内的 running 任务，无法按状态或时间范围查询；已完成子任务也不能通过 `dispatch_message_to_worker` 重启做小修改。
- migration `00008_sub_task_conversation` 删除上述两列并新增 `conversation_id` 与 `(uid, finish_at)` 索引，必须先于 0.0.36 activities 使用。
- 同批同步了 facilities 中的指令 / 技能文案，并新增 `facilities_script.sync_facilities_instructions` CLI（无清单变更）。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.35` 升到 `0.0.36`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 同轮从 `0.0.5` 升到 `0.0.6`**：`00008_sub_task_conversation` 删除 `agent_message_sub_task.create_message_id` / `update_message_id`，新增 `conversation_id text not null default ''` 与 `(uid, finish_at)` 索引；旧关联数据丢弃，down 迁移只能回填 0 占位。
3. **不新增环境变量 / Secret / IAM**：`conversation_id` 从 dispatcher 当前会话取得，worker 首轮用 `initial_message` 启动；清单除六处 worker tag 与一处 migration tag 外不变。新增的同步 CLI 只在本机运行，`FACILITIES_REDIS_HOST` / `FACILITIES_REDIS_PORT` 为可选 envvar，不进容器清单。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.36 的行为（`xxx.agent`）

- `create_sub_task` 去掉 `message_id`，新增到 DB 的 `conversation_id`；`WorkerInitParam` 新增 `description` / `initial_message` / `conversation_id`。首次创建改用普通 `start_workflow`（不带 `dispatch` 信号），worker 用 `initial_message` 跑无入站消息的 kickoff 首轮（不写 dispatch history），后续用户消息仍走 `dispatch` 信号。
- worker 的 `TaskManagementContext` 接收 `description`，替换 `task_management_worker_instructions.md` 的 `{{task_description}}` 段。
- `dispatch_message_to_worker` 允许 `finish_at` 非空的子任务：以同一 workflow id 新开 run 恢复原会话，`mark_sub_task_started` 在新执行刷新 `start_at` 并清空 `finish_at`，continue-as-new 保留原 `start_at`。
- `find_sub_task` 新增 `status`（running / finished / all，默认 running）、`started_after` / `started_before` / `finished_after` / `finished_before`（左闭右开，按 UTC 归一化）与 `limit`（1-100，默认 50）；传 `task_id` 时忽略其它过滤。
- 新增 `facilities_script.sync_facilities_instructions`：从 Redis 读全部 `override:*` 指令 / 技能键，写回本地 markdown（支持 `--dry-run`）；同批提交已把 facilities 现有覆盖文案同步进内置指令与技能。
- 指令文案变化：dispatcher 增加子任务委派、注册 / OAuth 完成后先告知、时区询问与提醒规则、iMessage 授权链接单独发送等；guest 调整注册邀请与确认措辞。运行时行为以代码为准，未新增工具。

### 发布注意

- **先完成 migration 0.0.6**：0.0.36 代码依赖 `conversation_id` 并查询新索引。activities 的 init 容器会在启动前执行 `migrate up`；但旧 0.0.35 activities 仍会 select 被迁移删除的 `create_message_id` / `update_message_id`，apply 滚动窗口内可能短暂报错，严格场景可先缩掉旧 activities 或接受短暂失败。
- **在途 workflow 需 drain / terminate**：dispatcher 的创建 / 派发 / 查询子任务参数与 worker 启动命令序列改变，发布前先 drain / terminate 在途 `dispatch-{uid}` 与 `subtask-*`；guest / crontab-dispatcher / bridge 的 workflow 命令序列未变。
- **旧子任务数据**：`create_message_id` / `update_message_id` 被删除，旧任务的这两个字段不再可用；`message_history` 保留。已完成子任务可经 dispatcher 重启继续。
- **未 apply**：需由人执行 apply 并验证 `agent-worker-activities` 的 `migrate` 日志与各 Deployment rollout。

## Alternatives considered

**保留旧两列仅改为 nullable**——没有消费方且会继续误导读写方按消息关联创建任务，直接删除更干净。落选。

**首次创建仍用带 `dispatch` 信号启动**——仍需伪造或复用 `message_id`，无法真正解绑；改为独立 kickoff 路径。落选。

**只升 worker 不升 migration**——0.0.36 代码读写 `conversation_id` 并查询 `(uid, finish_at)` 索引，旧 schema 会直接失败，必须同轮升级。落选。

## Consequences

- 新建子任务不再有消息关联；首轮 kickoff 不写 `agent_message_dispatch_history`，回复按 `conversation_id` 路由。
- `find_sub_task` 不再有 1 天兜底窗口，默认最多返回 50 条；`report_status` 可按 `task_id` 查任意时间已启动任务。
- 已完成子任务被重启后进入新的 run（`start_at` 刷新为最近一次启动时间），同一 workflow id 下保留原会话上下文。
- 六份 `agent-worker` Deployment 的 tag 与 activities 的 migration tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.35..worker-0.0.36` 与 `git diff --stat worker-0.0.35..worker-0.0.36`（含新增 `migrations/00008_sub_task_conversation.up.sql` / `.down.sql`）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.36' namespaces/faary` 为六处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.20（worker 子任务首次引入）](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)
- [agent-worker 0.0.35（上一版本）](2026-12-15-upgrade-faary-agent-worker-0.0.35.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.36` / `migration-0.0.6` tag（`c9b9c3f`）
- 上游 note `.agents/notes/implemented/architecture/2026-12-17-subtask-lifecycle-and-query.md` 与 `…/feature/2026-12-15-facilities-instruction-sync-script.md`（跨仓库，无法用相对链接）
