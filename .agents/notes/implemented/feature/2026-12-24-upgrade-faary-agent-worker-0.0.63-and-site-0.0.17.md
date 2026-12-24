# Agent Note: 升级 facilities/site 到 0.0.17 与 faary/agent-worker 到 0.0.63（带货视频、catalog activities 与移除 content-performance-review 技能）

Status: implemented

## Problem

线上 `faary` 的七份 `agent-worker` Deployment 仍 pin 在 `faary/agent-worker:0.0.62`、activities 的 init 迁移仍 pin 在 `faary/agent-worker-migration:0.0.8`，`facilities` 的运维站点 `site` 仍 pin 在 `facilities/site:0.0.16`。上游仓库已经给出新 tag：

- `xxx.agent` 的 `worker-0.0.63` 与 `migration-0.0.9` 指向同一提交 `c7a1ca4`（feat: add shoppable video agent tools with DB-backed jobs），相对 `worker-0.0.62` 有 8 个提交：`64eb274`（video_analyse__read_markdown）、`1777cd4`（移除 content-performance-review 技能）、`7958610`（视频分析 child workflow 5 分钟 task_timeout 与 activity task queue）、`2cd33b7` / `1675ffc` / `6b44ab2`（proto 更新）、`6284f0c`（catalog gRPC activities）、`c7a1ca4`（带货视频 context provider 与 DB 任务表）。
- `xxx.facilities-site` 的 `v0.0.17` 指向 `116315c`（chore: sync facilities redis keys with agent），相对 `v0.0.16` 只移除 worker 0.0.63 退役的 `content-performance-review` 技能的一对白名单键，与 worker 侧改动配对。

需要判断：哪些 tag 要改、是否涉及 schema / 环境变量 / Secret / IAM、是否影响在途 workflow，以及清单 / 文档如何同步。

## Decision

1. **七份主容器一起从 `faary/agent-worker:0.0.62` 升到 `0.0.63`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 同轮从 `0.0.8` 升到 `0.0.9`**：`0.0.9` 新增 `00011_shoppable_video_jobs`，创建 `shoppable_video_job`（带货视频任务，`job_id` 主键同时是渲染 workflow id，保存 allocation 快照与 token、商品字段、状态 / revision、媒体任务与票据、成本、产物 R2 key、错误与 `finish_at`，`media_job_id` / `ticket_id` 各有非空 partial unique index）与 `shoppable_video_job_event`（`event_id` 幂等、`triggered` 标记）两张表。worker 0.0.63 的 `shoppable_video__*` 工具与 bridge 的媒体事件记录依赖它，必须先让 activities 的 init 迁移成功；`down` 删表会丢任务与事件数据，回退 worker 不自动回退 schema。
3. **`agent-worker-activities` 新增 `CATALOG_SERVICE` / `CATALOG_SERVICE_TOKEN`**：`catalog_activities` 在 activities 入口创建 catalog channel，CLI 里 `--catalog-service` / `CATALOG_SERVICE` 是 `required=True`（缺失会让 activities 启动即退出），token 可选。清单注入固定值 `CATALOG_SERVICE=catalog-headless:50057`（与 catalog 的 gRPC 端口一致）与 `CATALOG_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryCatalog`，对应 catalog 的 `GRPC_AUTH_TOKEN`）；其它六个进程不直接连 catalog，不注入。
4. **`facilities/site` 从 `0.0.16` 升到 `0.0.17`**：只换 tag，并把清单注释 / `kustomization.yaml` 与文档里的白名单从 33 个键 / 12 组技能更新为 31 个键 / 11 组技能；环境变量、探针、资源、安全上下文不变。
5. **上游行为**（`xxx.agent`，`worker-0.0.62..worker-0.0.63`）：
   - 新增 `ShoppableVideoContext`（挂在 `DispatcherWorkflow` 与 `WorkerWorkflow`，只对登录用户注册），提供 `shoppable_video__find_products` / `get_product` / `prepare` / `render` / `resume` / `release` / `get_job` 本地工具；任务状态不再放 session state，而是存 `shoppable_video_job` 表，由 `ShoppableVideoActivities` 读写。
   - 新增 `CatalogActivities`（activities 队列），封装 catalog 的 7 个 unary RPC：`match_skus` / `get_sku_detail` / `allocate_creative_assets` / `confirm_asset_allocation` / `release_asset_allocation` / `get_blueprint` / `ingest_asset_performance`；`get_sku_detail` / `get_blueprint` 的 `NOT_FOUND` 转 `None`。
   - `bridge` 的 tools 事件循环改为两路订阅：保留 `agent-worker` 组的 `oauth.completed`，新增 `default` 组的 `media.render.completed` / `media.job.cost_gate_paused`。媒体事件先调 `record_shoppable_video_job_event` 幂等落库并更新任务，再写 `target=dispatcher` 的 trigger 并 signal `dispatch-{uid}`，发出后调 `mark_shoppable_video_job_event_triggered`（重试时不重复触发）；只处理登录用户（uid > 0）。
   - 移除内置技能 `content-performance-review` 及 `FacilitiesKey` 的一对覆盖键，技能数从 12 回到 11；site 0.0.17 同步从白名单移除这两键。
   - 新增 `video_analyse__read_markdown` 工具（按 `video_analyse__run` 返回的 uuid 读取 `output/<uuid>.md` 存档报告，uuid 校验为单段路径）；`video_analyse__run` 启动 child workflow 时把 `task_timeout` 设为 5 分钟（Temporal workflow task timeout 是启动参数，Worker 无此选项），11 个视频分析 activity 模型显式声明 `video_analyse` task queue。
6. **在途 workflow**：本次没有新增无条件 workflow 命令；新增的 tool / context provider 只在模型调用时产生 activity，移除技能只改 instructions / skills 内容，新增 activity 模型 task queue 只影响新记录。在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `video-analyse` / `CrontabDispatcherWorkflow` 无需 drain / terminate。新工具、指令与技能列表在 workflow 启动时构建，已有会话要等下一次 `continue-as-new` 或新建会话才看到。
7. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新三行当前版本并追加三条历史；[`SECRETS.md`](../../../../SECRETS.md) 的 `grpcTokenFaaryCatalog` 消费方与轮换说明补上 `agent-worker-activities`；`README.md` / `PROJECT_STRUCTURE.md` / worker 部署 note / site note 同步新行为与键数；新增本 note。
8. **未 apply**：`faary` 与 `facilities` 都不是 `development` 单元，按[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，发布由人确认后执行。应用前确认 `faary/secrets` 已有 `grpcTokenFaaryCatalog`（catalog 服务自 2026-12-23 入库起已在 SECRETS.md 登记）；缺键会让 activities 停在 `CreateContainerConfigError`。

## Alternatives considered

- **只升 worker、不升 migration**：0.0.63 依赖 `shoppable_video_job` / `shoppable_video_job_event` 两张表，缺表时 `shoppable_video__*` 工具、bridge 媒体事件记录都会报错；`migration-0.0.9` 与 `worker-0.0.63` 来自同一提交，必须同轮发布。落选。
- **给所有 worker 注入 `CATALOG_SERVICE` / `CATALOG_SERVICE_TOKEN`**：只有 activities 入口创建 catalog channel，其它进程经 activities 队列调用，注入只会给出误导性的依赖声明。落选。
- **把 `CATALOG_SERVICE` 写成 `catalog:50057`**：与其它 gRPC 客户端一致使用 headless Service 做客户端负载均衡，端口仍用 catalog 的 gRPC 端口 50057；`50050` 是 account / message / tools 的 gRPC 端口，不适用于 catalog。落选。
- **只升 worker、不升 site**：站点会保留两个已经没有读取方 / 内置技能已删除的覆盖键，运营还能编辑出无效配置；两个仓库的改动本来配对，一起升。落选。
- **把 site 移除的白名单键从 Valkey 一并删除**：清单与镜像只控制白名单，不管理数据；旧键留在 Valkey 里无害（worker 0.0.63 已不读），要清理需人工确认后 `redis-cli` / 站点以外操作。落选。
- **发布前 drain 在途 workflow**：本次没有新增无条件 workflow 命令，drain 只是让服务短暂停摆；唯一需要顺序的是先迁移后跑 0.0.63，由 activities 的 init 容器自动保证。落选。

## Consequences

- 模型可以通过 `shoppable_video__*` 完成选品 → 分配素材 → 写脚本 → 提交渲染 → 成本闸门 / 完成事件 → 上传预检 → 挂商品锚点发布的完整链路，但发布工具需 tools 服务实际启用（`WithShoppableVideo`）才会出现在工具列表；媒体渲染 / 成本闸门事件由 tools 服务写入 `default` consumer group，目前工作区内只有 bridge 订阅该组，后续若新增订阅方会竞争消费。
- activities 新增必填的 `CATALOG_SERVICE`；catalog 服务不可达时 `catalog_activities` 的调用会失败并按默认重试策略重试（`get_sku_detail` / `get_blueprint` 的 `NOT_FOUND` 不重试）。
- migration 0.0.9 新增两张表，目前没有清理 / TTL，任务与事件行会累积；`media_job_id` / `ticket_id` 的唯一索引要求同一媒体任务 / 票据只关联一个带货视频任务。
- site 可编辑白名单 33 → 31 个键、12 → 11 组技能；被移除的两个键仍在 Valkey 里（若之前写入过），但已无读取方；回滚 site 到 0.0.16 会重新显示它们。
- 回滚 worker 到 0.0.62 只需把七处 tag 换回并保留新 schema（旧代码不读写新表）；不要盲目执行 `migrate down`（会丢 `shoppable_video_job` / `shoppable_video_job_event` 数据）。`agent-worker-activities` 上多出的 `CATALOG_SERVICE` / `CATALOG_SERVICE_TOKEN` 对 0.0.62 无害，可留待下次变更清理。
- 本次未 apply；`faary` 与 `facilities` 按应用边界由人确认后执行 `./namespaces/<ns>/apply.sh`（用户本机带 `--context faary-production`），先确认 migration init 成功、activities Ready，再验证新功能。

## Testing

2026-12-24 只读校验（本机）：

- 上游 tag 核对：`worker-0.0.63` / `migration-0.0.9` 都指向 `c7a1ca4`，`worker-0.0.62..worker-0.0.63` 为 8 个提交；`migration-0.0.8..migration-0.0.9` 的 `migrations/` diff 只有 `00011_shoppable_video_jobs.{up,down}.sql`；`v0.0.17` 指向 `116315c`，`v0.0.16..v0.0.17` 只有移除一对技能覆盖键与 note 变更。
- `git diff worker-0.0.62..worker-0.0.63` 确认新增的必填 CLI 参数只有 activities 的 `CATALOG_SERVICE`（`CATALOG_SERVICE_TOKEN` 可选），其它入口未新增参数；`site` 的清单环境变量未变。
- 清单 grep：七处 `faary/agent-worker:0.0.63`、一处 `faary/agent-worker-migration:0.0.9`、一处 `facilities/site:0.0.17`；无残留旧 tag 引用。
- `kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过（渲染结果七处 worker 为 `0.0.63`、init 为 `0.0.9`、activities 有 `CATALOG_SERVICE=catalog-headless:50057` 与 `CATALOG_SERVICE_TOKEN` 引用 `grpcTokenFaaryCatalog`，七个 worker 中仅 activities 有这两变量）；`git diff --check` 通过。
- 本次未连接集群或运行应用测试；生产集群的 `kubectl diff -k namespaces/faary -n faary --context faary-production` / `kubectl diff -k namespaces/facilities -n facilities --context faary-production` 与真正 apply 由人用正确 context 执行。

## Related

- [agent-worker 0.0.62（上一版本）](2026-12-23-upgrade-faary-agent-worker-0.0.62.md)：持久化全部 context 消息。
- [agent-worker 0.0.61 与 site 0.0.16](2026-12-23-upgrade-faary-agent-worker-0.0.61-and-site-0.0.16.md)：上一轮技能覆盖键同步。
- [facilities 内部运维站点 site](2026-12-02-add-facilities-site.md)：站点白名单与升级史。
- [agent-worker Deployments 基础说明](2026-11-30-add-faary-agent-worker-deployments.md)：七个进程共用镜像、迁移只在 activities 的 init 上。
- [catalog 服务入库与 media 服务](2026-12-23-add-faary-media-and-catalog.md)：catalog 的 gRPC 端口 50057、`grpcTokenFaaryCatalog` 与 `shoppable video` 依赖的服务侧配置。
- 上游 `xxx.agent` 的 `worker-0.0.63` / `migration-0.0.9` tag 与其 notes：`2026-12-24-shoppable-video-context-provider.md`、`2026-12-24-catalog-activities.md`、`2026-12-24-remove-content-performance-review-skill.md`、`2026-12-24-video-analyse-workflow-task-timeout.md`；上游 `xxx.facilities-site` 的 `v0.0.17` tag。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：镜像当前 tag 与升级历史。
