# Agent Note: 升级 faary/agent-worker 到 0.0.33（数据库时间戳 UTC 约定与优雅停机）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.32`。上游 `worker-0.0.33`（提交 `ab3500d`，含 `3bac0cb`、`967fa16`、`5304c1d`）带来三项变化：

- 数据库中的时间戳列多为不带时区的 `timestamp`，此前 activities 的连接池没有显式设置会话时区，依赖数据库服务端默认值；查询返回的 `timestamp` 被 psycopg 解析成 naive `datetime`，与项目里带 UTC 时区的 `datetime` 混用时容易产生错误假设。
- Temporal worker 的优雅停机超时此前用 SDK 默认值，升级后显式设为 8 分钟。
- `worker.dockerfile` 把 `uv_*.json` 单独成层复制，避免污染依赖层缓存（运行时不变）。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.32` 升到 `0.0.33`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.32..worker-0.0.33` 不含 `migrations/` 变更，schema 不变。
3. **不在清单显式注入 `DB_TIMEZONE`**：上游新增可选环境变量 `DB_TIMEZONE`（默认 `UTC`），只有唯一带数据库连接的 activities CLI 使用；默认值就是期望的 UTC，清单保持不变即可。无新 Secret / IAM。
4. **同步文档**：`IMAGE_TAG_HISTORY.md` 的当前版本与更新历史、`README.md`、`PROJECT_STRUCTURE.md` 记录 0.0.33 的现状。

### 上游 0.0.33 的行为（`xxx.agent`）

- `worker/activities.py`：新增 `--db-timezone` / `DB_TIMEZONE`（默认 `UTC`），连接参数加 `options=-c timezone=<db_timezone>`，并在启动日志记录该值。
- `helpers.py` 新增 `fix_db_timestamp`：`None` 原样返回，仅当 `tzinfo is None` 时补上 UTC；`DatabaseActivities`（`expire_at` / `occurred_at` / `create_at`）与 `SubTaskActivities`（`start_at` / `finish_at`）的查询结果映射全部经过该函数。
- `worker/__init__.py`：Temporal `Worker` 构造参数加 `graceful_shutdown_timeout=timedelta(minutes=8)`。
- `worker.dockerfile`：`--exclude=/opt/.venv/lib/python3.13/site-packages/uv_*.json` 后再单独 COPY `uv_*.json`，运行时内容不变。
- 上游 note `.agents/notes/implemented/feature/2026-12-15-db-timestamp-timezone.md` 记录了时区决策与备选方案。

### 发布注意

- **无 migration 变更**：migration 仍为 `0.0.5`。
- **无 workflow 代码 / 命令序列变化**：在途 workflow 无需 drain / terminate。
- **返回给 workflow 的 `datetime` 变为 aware UTC**：Pydantic 的 ISO 8601 序列化会带 `+00:00`；已有 history 里存的是旧 payload，重放不受影响，新执行的 activity 返回值为新格式。
- **优雅停机 8 分钟与 K8s 宽限期**：dispatch / guest / worker 三个 Deployment 的 `terminationGracePeriodSeconds: 600` 能覆盖 8 分钟；activities / bridge / crontab-dispatcher 仍用默认 30s，K8s 会在 30s 后 SIGKILL，清单本次不改。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。

## Alternatives considered

**同轮升级 migration 镜像**——`worker-0.0.32..worker-0.0.33` 没有 `migrations/` 变更，最新仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。
**给六份清单显式加 `DB_TIMEZONE=UTC`**——上游默认值已是 `UTC`，只有 activities 进程使用该变量，显式注入六份反而制造噪音与漂移点；保持默认即可。落选。
**只升 activities**——DB 时区修复只在 activities，但同一镜像被六份 Deployment 共用，且 8 分钟优雅停机与 Dockerfile 分层对六个进程都生效；部分升级会让同一镜像出现两个 tag。落选。

## Consequences

- 数据库会话时区不再依赖数据库服务端默认配置，新建数据库入口或连接池也必须同样固定会话时区并对查询结果标记 UTC。
- 返回给 workflow 的数据库时间戳均为 aware UTC；依赖 naive 格式的代码需留意。
- 六个进程在滚动发布 / 缩容时最多等待 8 分钟完成在途活动（受各自 Pod 的 `terminationGracePeriodSeconds` 约束）。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status` 各 Deployment，检查 activities 启动日志中的 `timezone=UTC`）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.32..worker-0.0.33`（4 个提交：`5304c1d`、`967fa16`、`3bac0cb`、`ab3500d`）与 `git diff --stat worker-0.0.32..worker-0.0.33`（无 `migrations/`）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.33' namespaces/faary` 为六处、`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染校验通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.32 升级（trigger 的 is_last 标记）](2026-12-14-upgrade-faary-agent-worker-0.0.32.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.33` tag（`ab3500d`）
- 上游 note `.agents/notes/implemented/feature/2026-12-15-db-timestamp-timezone.md`
