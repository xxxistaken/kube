# Agent Note: 升级 faary/agent-worker 到 0.0.25（migration 0.0.5）并新增 crontab-dispatcher

Status: implemented

## Problem

上游 `xxxistaken-agent` 的 `worker-0.0.25` / `migration-0.0.5`（同一提交 `8abd896`）新增了用户定时任务（crontab）能力：dispatcher 提供 `crontab__*` 工具，Temporal Schedule 到点后需要由 `crontab_dispatcher` 任务队列上的 `CrontabDispatcherWorkflow` 转成 dispatcher 的 `trigger_message`；该 workflow 由新增的 `crontab-dispatcher` CLI 承载。

`faary` 的五个既有 agent-worker Deployment 仍 pin 在 `agent-worker:0.0.24`，migration init 仍是 `0.0.4`，既没有 `crontab-dispatcher` worker，也没有 `crontab` 表与 `trigger_message.conversation_id`。只升镜像不部署新 worker 时，Schedule 会创建成功但触发 workflow 一直排队；只升 worker 不升 migration 时，dispatcher 的 crontab 工具与触发链路会查不到 schema。

## Decision

### 镜像升级

1. **六份主容器一起从 `faary/agent-worker:0.0.24` 升到 `0.0.25`**：新增 `agent-worker-crontab-dispatcher-deployment.yaml`，并更新既有的 `agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让同一 Pod 跑两个 tag、进程版本漂移。
2. **migration init 从 `faary/agent-worker-migration:0.0.4` 升到 `0.0.5`**：仍只挂在 `agent-worker-activities` 的 init 容器，由 `migrate -database $(RDS_AGENT_WORKER_URI) up` 在 activities 启动前应用。`00007_crontab` 新增 `crontab` 表（`schedule_id` 非空表示有效、有效任务按 `(uid, name)` 唯一、`uid` 索引）与 `trigger_message.conversation_id`（定时任务把本轮回复路由回创建任务的会话）；`down` 删除该列与表。
3. **不新增 Secret / IAM**：0.0.25 没有新 Secret 键；新 worker 复用 ServiceAccount `agent-worker` 写 Firehose（`firehose:PutRecord` / `PutRecordBatch` 已有）。

### 上游 0.0.25 的行为

`worker-0.0.24..worker-0.0.25` 共 4 个 commit：

- `60a1920` 统一 context helper 与 activity 参数/结果模型（`activity_results.py` 改名 `activity_models.py`，facilities 配置读取的 3s 超时与单次重试改为 `ActivityReadFacilitiesConfig` 模型默认，调用方仍用默认 `invoke()`）；
- `0f2ca6b` 给 memory card 注入 account profile（`account.*` 只读项与 `profile.*` fallback），`MemoryCardContext` 在用户 uid > 0 时每轮新调用 `ActivityGetUserProfile` 并把结果缓存在 provider state（该 state 已由 `trim_state` 裁剪）；`TemporalContext` 新增 `temporal__update_account_timezone`（0.0.35 起改用 account 的 `ReportUserTimezone` 与 activity `report_user_timezone`，见 [0.0.35 note](2026-12-15-upgrade-faary-agent-worker-0.0.35.md)）；
- `bb846bf` 新增用户定时任务：`CrontabContext` 工具、`crontab` 表与 `00007_crontab` 迁移、Temporal Schedule 的创建/更新/取消 activity、`CrontabDispatcherWorkflow`、`crontab-dispatcher` CLI 与 `crontab_dispatcher` 队列；`MiscActivities` 的 `ai_client` / `think_level` 改为有默认值，因此 crontab-dispatcher 不需要 AI 配置；
- `8abd896` 文档同步。

### 新 Deployment：`agent-worker-crontab-dispatcher`

- **入口与队列**：`command: crontab-dispatcher`，消费 `crontab_dispatcher` 任务队列，注册 `CrontabDispatcherWorkflow` 与 misc activities；workflow 用 `args=[job_id]` 启动，读取 `crontab` 行后写一条 `target=dispatcher`、带 `conversation_id` 的 `trigger_message`，再 signal-with-start 唤醒 `dispatch-{uid}`（0.0.32 起先检查 schedule 是否还有未来动作，并把 `is_last` 标记写进 trigger 正文，见 [0.0.32 note](2026-12-14-upgrade-faary-agent-worker-0.0.32.md)）。DB / trigger / signal 都是 activities 队列上的远端 activity，本进程不直连数据库。
- **环境变量只保留必要项**：`TEMPORAL_SERVICE=temporal-frontend:7233`、`LOG_LEVEL=INFO`、`LOG_STREAM=AgentLogs`。CLI 的 `--temporal-service` / `--log-stream` 都是 `required=True`（缺 `LOG_STREAM` 启动即退出）；不注入 `S3_BUCKET`、`AI_*`、`THINK_LEVEL`、`USE_FACILITIES`、`DB_*` 或任何 gRPC 地址，也不引用 Secret `secrets`。
- **身份与安全上下文**：`serviceAccountName: agent-worker`（Firehose 写入走其 EKS Pod Identity）、`securityContext.seccompProfile: RuntimeDefault`、容器 `allowPrivilegeEscalation: false` 且 drop ALL capabilities，与其它 agent-worker 一致。
- **没有 init 容器**：不直接访问数据库，schema 由 `agent-worker-activities` 的 init 容器保证；依赖 `crontab` 表与 `trigger_message.conversation_id`。
- **资源与优雅关闭**：`replicas: 1`，`requests` 200m / 256Mi、`limits.memory` 1Gi，与其它 worker 一致；不设 `terminationGracePeriodSeconds`（默认 30s），因为它不包含模型调用等长任务 agent 逻辑，与 activities / bridge 一致。
- **缺少本 Deployment 的后果**：Schedule 到点触发的 `CrontabDispatcherWorkflow` 会在 `crontab_dispatcher` 队列里排队，不会写 trigger、也不会唤醒 dispatcher。

### 发布注意

- **先迁移后使用定时任务**：apply 后确认 `kubectl -n faary logs deploy/agent-worker-activities -c migrate` 成功、activities Ready，再使用 crontab 工具并确认 `agent-worker-crontab-dispatcher` 已 Ready。迁移是加法式的（新表 + 可空列），滚动窗口内旧 activities 仍可工作，但新 crontab activity 需要新 activities 注册。
- **在途 workflow 需 drain / terminate**：0.0.25 改变了 dispatcher / worker 的 `MemoryCardContext` 每轮命令序列（uid > 0 时新增 `get_user_profile` activity），dispatcher 还新增 `CrontabContext` 的 `read_env` / facilities 配置读取命令；在途 `dispatch-{uid}`、`subtask-*` 的旧 history 重放到这些点会报非确定性错误。guest（uid=0）不使用 `MemoryCardContext`，没有对应的新命令，但同一批 `apply` 会一起滚动。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。
- **注释与文档**：六个 Deployment 里的进程数、`LOG_LEVEL` 修改处数、`LOG_STREAM` 注入进程数都同步为六 / 六 / 五；`kustomization.yaml` 列入新 Deployment；`README.md`、`PROJECT_STRUCTURE.md`、`IMAGE_TAG_HISTORY.md` 同步现状与历史。

## Alternatives considered

**复用 dispatcher 队列而不新建 Deployment**——少一个部署单元，但定时触发 workflow 与用户对话 workflow 的扩缩容、故障面和版本滚动会绑在一起；独立队列让触发链路可以单独部署，因此上游新增了 `crontab_dispatcher` 队列，本仓库对应新增独立 Deployment。

**给 crontab-dispatcher 注入 `S3_BUCKET` 或 `AI_*` / `USE_FACILITIES`**——CLI 不读取这些参数，进程不读写 S3、不调用模型，也不做 facilities 覆盖；注入只会给出误导性的依赖声明，且 `AI_*` 的 `secretKeyRef` 在缺键时会阻塞 Pod 启动。落选。

**只升 migration 不升 worker，或只升 worker 不升 migration**——前者没有可用的新 crontab 代码，后者 dispatcher 的 crontab 工具与触发 workflow 需要 `crontab` 表 / `conversation_id`；两者与 `crontab-dispatcher` 必须同轮发布。落选。

**给新 Deployment 也设 `terminationGracePeriodSeconds: 600`**——只有 dispatcher / guest / worker 包含长时模型调用；crontab-dispatcher 只做短时 trigger 转发，沿用 activities / bridge 的默认 30s，避免滚动更新和节点 drain 无谓多等 10 分钟。落选。

**先确认 ECR 已有 0.0.25 / 0.0.5 再改清单**——本机 AWS 身份没有 `ecr:DescribeImages` 权限，无法核对；源码仓库存在本地 tag `worker-0.0.25` 与 `migration-0.0.5`，`docker_build.sh` 只在 `docker push` 成功后才创建本地 tag，据此推断已推送。保持配置先行的顺序。

## Consequences

- 六份 Deployment 重复公共环境变量与镜像 tag，下次升级要一起改六处；migration 镜像仍只在 activities 一处引用。
- `agent-worker-crontab-dispatcher` 成为 crontab 链路的必需组件：没有它时定时任务可创建但触发 workflow 永远排队。
- migration 0.0.5 只执行 `up`；回退 worker 不会回退 schema。若需要回滚 schema，`00007_crontab.down.sql` 会删除 `trigger_message.conversation_id` 与 `crontab` 表。
- 0.0.25 的 rolling update 窗口内，旧 activities worker 不认识 `get_user_profile` / crontab database 与 schedule activities；Temporal 会重试这些 activity 直到新 activities Ready，期间新 workflow 的相关轮次会等待。发布前 drain 在途 workflow 可避免重放失败。
- 本次未 apply；集群状态需由人执行 apply 后验证（包括 `agent-worker-activities` 的 `migrate` init 日志、`agent-worker-crontab-dispatcher` 的 poller 日志，以及创建定时任务后 Schedule 触发能写出 trigger 并唤醒 dispatcher）。

## Testing

- 源码侧核对 `git log/diff worker-0.0.24..worker-0.0.25`、`git diff --name-only worker-0.0.24..worker-0.0.25 -- migrations` 与 CLI 参数：新增 `crontab-dispatcher` 入口，只要求 `TEMPORAL_SERVICE` 与 `LOG_STREAM`；`MiscActivities` 的 `ai_client` / `think_level` 有默认值。
- `kubectl kustomize namespaces/faary` 渲染通过：共有六处 `faary/agent-worker:0.0.25`、一处 `faary/agent-worker-migration:0.0.5`；新 `Deployment/agent-worker-crontab-dispatcher` 渲染出 `command: crontab-dispatcher`、`serviceAccountName: agent-worker`、env 只有 `TEMPORAL_SERVICE` / `LOG_LEVEL` / `LOG_STREAM`、无 init 容器；既有五个 Deployment 的环境变量与 Secret 引用逐项未变。
- 本地未完成 client dry-run：`kubectl apply --dry-run=client` 在本地集群 discovery 阶段卡住（同此前 0.0.21–0.0.24 升级的本地集群不可达情况），因此仅做到 kustomize 渲染校验。
- `git diff --check` 通过（无输出）。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.24 升级](2026-12-11-upgrade-faary-agent-worker-0.0.24.md)
- [agent-worker 0.0.32 升级（trigger 的 `is_last` 标记）](2026-12-14-upgrade-faary-agent-worker-0.0.32.md)
- 上游源码仓库 `.agents/notes/implemented/feature/2026-12-14-crontab-scheduled-tasks.md`
- 上游源码仓库 `.agents/notes/implemented/feature/2026-12-14-memory-card-account-profile.md`
- 上游源码仓库 `.agents/notes/implemented/architecture/2026-12-14-context-helpers-and-activity-models.md`
