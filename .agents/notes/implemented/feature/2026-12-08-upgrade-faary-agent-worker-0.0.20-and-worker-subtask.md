# Agent Note: agent-worker 0.0.20——worker 子任务与删除 sub-task-demo

Status: implemented

## Problem

线上 `faary` 的 agent-worker 部署仍 pin 在 `faary/agent-worker:0.0.19`、迁移镜像 `faary/agent-worker-migration:0.0.3`。源码仓库 tag `worker-0.0.20` 与 `migration-0.0.4` 指向同一个提交 `1c55895`，相对 `worker-0.0.19` 有六个 commit：

- `1aef4ae` feat(activities): add agent assets markdown service——activities 注册 Markdown 读写 activity，dispatcher 新增长文档工具。
- `18fc158` feat(harness): add long-form markdown asset tools——`AssetsContext` 与 `assets__save_markdown` / `read_markdown` / `list_markdown`。
- `5e110f8` feat(harness): add the post-writing skill——运营可覆盖的 `post-writing` 技能。
- `10a1bda` feat(workflow): add the worker sub-task agent——新 `worker` 队列 / `WorkerWorkflow` / `worker` CLI，dispatcher 可派发子任务；删除 `SubTaskDemo` workflow 与 `sub-task-demo` CLI。
- `1c55895` fix(workflow): harden the worker sub-task lifecycle——结束兜底、状态上报与失败处理。
- `56cdd75` update proto——submodule 指针，运行时无额外配置。

0.0.20 同时带来一个启动期硬依赖：activities 的 CLI 新增 `--agent-assets-service`（`envvar=AGENT_ASSETS_SERVICE`，`required=True`）。清单里没有这个变量时 activities 进程会直接退出，而不仅是长文档工具不可用。migration 0.0.4 的 `00006_worker_sub_task` 给 `agent_sub_task_type` 与 `trigger_target` 各加 `worker` 枚举值；迁移未执行时 worker 的 `TemporalContext` 每轮查询 trigger 会报 `invalid input value for enum`。

用户的要求是：升级两个镜像，删除 `sub-task-demo`，新增 `worker`（仍是 `faary/agent-worker`，启动命令改为 `worker`，参数与 dispatcher 完全一致）。

## Decision

本 note 中「子任务必须绑定用户 `message_id`、以带 `dispatch` 信号的 signal-with-start 启动、`find_sub_task` 只查 1 天内 running 任务」的细节已被 [0.0.36 note](2026-12-17-upgrade-faary-agent-worker-0.0.36.md) 部分取代：0.0.36 的 `create_sub_task` 不再接收 `message_id`，首次启动不带信号，`find_sub_task` 支持状态 / 时间范围 / limit，migration 0.0.6 删除 `create_message_id` / `update_message_id`。其余 worker 队列 / Deployment / 状态回报 / 长文档与技能约定仍以本 note 为准。

1. **镜像与迁移**：五份主容器清单（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-bridge`）一起从 `0.0.19` 换到 `0.0.20`；唯一引用迁移镜像的 `agent-worker-activities` init 从 `0.0.3` 换到 `0.0.4`。仍然只有 activities 带 `migrate` init。
2. **删除 sub-task-demo**：移除 `namespaces/faary/agent-worker-sub-task-demo-deployment.yaml` 与 `kustomization.yaml` 的 resources 条目。`apply.sh` 不带 `--prune`，所以集群里的 `Deployment/agent-worker-sub-task-demo` 不会自动消失；发布后由人确认执行 `kubectl -n faary delete deploy agent-worker-sub-task-demo`。保留它反而有害：0.0.20 镜像里已经没有 `sub-task-demo` 命令，Pod 会 `CrashLoopBackOff`。
3. **新增 agent-worker-worker**：`namespaces/faary/agent-worker-worker-deployment.yaml`，`command: worker`，`replicas: 1`，共用 SA `agent-worker`，没有 init 容器。环境变量与 dispatcher `完全一致`：`TEMPORAL_SERVICE` / `S3_BUCKET` / `LOG_LEVEL`、`AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL=high`、`USE_FACILITIES=true`；资源值也沿用 dispatcher（requests 200m/256Mi、limits.memory 1Gi）。`terminationGracePeriodSeconds: 600` 与 dispatcher / guest 相同，因为 worker 同样有 agent 逻辑，收到 SIGTERM 后要收尾在跑的模型调用。
4. **activities 新增 agent-assets 依赖**：在 `TOOLS_SERVICE_TOKEN` 之后新增 `AGENT_ASSETS_SERVICE=agent-assets-headless:50050` 与 `AGENT_ASSETS_SERVICE_TOKEN`（`secrets/grpcTokenAgentAssets`）。用 headless Service 与 `round_robin`，与 message / account / tools 一致；`faary/agent-assets-networkpolicy.yaml` 已放行同命名空间 `faary` → 50050，不需要改策略。dispatcher 自己不需要这对变量：Markdown activity 注册在 activities，dispatcher 只通过 Temporal 调用。
5. **worker 的 facilities 覆盖**：`USE_FACILITIES=true` 打开 `override:worker-instructions`（基础指令）与 `override:worker-think`（workflow 级思考深度）；worker 有 skills provider，`override:skill-*`（含 `post-writing`）也在 worker 侧生效。Redis 地址仍然只在 activities（`FACILITIES_REDIS_HOST`）。facilities site `0.0.10` 早已入库这两个 worker 键，此前因 worker 0.0.19 不含 `WorkerWorkflow` 而不生效，本次升级后开始生效。
6. **在途 workflow**：0.0.20 没有改既有 `DispatcherWorkflow` / `GuestWorkflow` 的 activity 命令序列（dispatcher 只多注册 context provider 与工具定义；工具调用仍是模型在 activity 里发起的命令），在途 `dispatch-{uid}` / `guest-{identity_id}` 不需要 drain。旧 `sub_task_demo` 队列里若有在途 run，删除 Deployment 后不再有消费者，需要时 terminate。
7. **发布顺序**：apply 后先确认 activities 的 init 迁移 0.0.4 成功、activities Ready，再让 worker 接任务；worker 的 trigger 查询依赖 `worker` 枚举。检查命令见 README 的「应用与排障」。

## 上游 0.0.20 的行为边界

- **dispatcher 派发**：`task_management__create_sub_task(task_type="worker")` 先落库再以 signal-with-start 启动 `subtask-{uid}-{task_id}`；`task_management__dispatch_message_to_worker(task_id, message_id, message_content)` 转发用户后续回复。worker 不能创建 / 取消子任务，只能 `task_management__report_status`。
- **状态同步**：worker 的 `report_status` 写一条 `target=dispatcher` 的 `trigger_message`（`event_type: task_management.sub_task_status`）并 signal `dispatch-{uid}`；`finished` / `error` 同时写 `finish_at` / `response_text`，`waiting_confirmation` 保持 running。用户可见的最终结果由 worker 自己发，dispatcher 不重复通知。
- **结束兜底**：`run_agent()` 返回 `False` 且本轮没有成功上报时，worker 记 error 日志，补写一条 `error` 状态事件，并把任务标记 finished。
- **长文档 assets**：dispatcher（`uid>0`）可用 `assets__save_markdown(name, content, business_type, expire_at?)` / `assets__read_markdown(key)` / `assets__list_markdown(...)`；0.0.60 起保存返回的 `url` 取服务 `markdown_address`（`https://faary.ai/s/<key>`），读取只收 `key`（模型从 Markdown 链接提取，不再接收 `url`），见 [0.0.60 note](2026-12-22-upgrade-faary-agent-worker-0.0.60.md)；`save_markdown` 使用 `maximum_attempts=1`（无幂等键，避免重试生成重复文档）。游客 `uid=0` 不注入这些工具。
- **post-writing 技能**：源码把技能文案交给运营维护；本仓库 facilities site 的对应覆盖键（`override:skill-post-writing-description` / `-instructions`）从本次升级起可被读取。
- **删除 demo**：`SubTaskType` 只剩 `worker`，`SubTaskActivities` 查询显式限定 `task_type = 'worker'`；DB enum 的历史 `demo` 值保留但不创建、不查询。

## Alternatives considered

**保留 `agent-worker-sub-task-demo`，只换镜像**——0.0.20 已删除 `sub-task-demo` CLI（`pyproject.toml` 的 entry point 改成 `worker`），旧 Deployment 用 `command: sub-task-demo` 会在容器启动时找不到命令，进入 `CrashLoopBackOff`。落选，必须同轮删清单。

**把新 Deployment 命名为 `agent-worker-sub-task`**——语义上更贴近「子任务」，但本目录的命名约定是 `agent-worker-<command>`（activities / dispatcher / guest），用户也明确要「新增 worker」，`agent-worker-worker` 与 `command: worker` 一一对应，排障时最容易从 Deployment 名反推入口。落选。

**只给 worker 注入 `AI_*`，不注入 `THINK_LEVEL` / `USE_FACILITIES`**——用户要求「参数与 dispatcher 完全一致」；而且 worker 的基础指令与 think 覆盖键是 `override:worker-*`，不开 `USE_FACILITIES` 就只能用镜像内置内容，站点上的覆盖键永远不生效。落选。

**继续用 message / account / tools 的方式，由 dispatcher 直接调 agent-assets**——activity 注册在 activities 队列，dispatcher 里没有 gRPC channel；把新 activity 复制到 dispatcher 需要改上游进程边界，与本次「只改清单」的范围不符。落选。

**先发 0.0.20、稍后再补 `AGENT_ASSETS_SERVICE`**——这个选项在 CLI 里是 `required=True`，缺变量时 activities 直接退出，整个 activities 队列（database / tools / facilities 等）都不可用，不是「长文档工具降级」。落选，必须同轮补。

**等所有在途 `dispatch-{uid}` 结束再发**——本次没有改变既有 workflow 的 activity 命令序列，正常在途 run 重放不会报错；只有旧的 `sub_task_demo` run 会失去消费者，统一 terminate 即可，不必阻塞发布。落选。

**把 `AGENT_ASSETS_SERVICE` 写成普通 Service `agent-assets:50050`**——headless Service 能按 Pod 返回地址，配合客户端已有的 `round_robin`；当前 1 副本两者等价，但扩副本后 headless 才有分摊收益，与 message / account / tools 的写法保持一致。落选普通 Service。

## Consequences

- `agent-worker-worker` 没有独立的 Service / 探针；健康检查靠 Temporal poller 日志与 Pod 状态，与其余四个进程一致。
- worker 是新的独立扩容点：dispatcher 把任务扔进 `worker` 队列后会由 `report_status` 的 trigger 唤醒，worker 停摆时子任务只排队不执行，用户侧表现为长时间无结果，排障先看 `kubectl -n faary logs deploy/agent-worker-worker`。
- activities 现在多一个启动硬依赖 `AGENT_ASSETS_SERVICE` 与一个可选 token：地址缺失 → 启动退出；token 缺失 / 不匹配 → Markdown activity 报错；agent-assets 不可达 → 工具返回错误，不影响其它 activity。
- 长文档工具上线后，dispatcher 每轮多三条 tool 定义与一段 instructions；`save_markdown` 失败由模型告知用户，不伪造链接。
- facilities 的 `override:worker-*` 从本次升级起是线上 prompt：误写会影响所有 worker 子任务，站点编辑要谨慎。
- 集群里的旧 `agent-worker-sub-task-demo` 不会自动删除；`apply.sh --list-prune` 会把它列为候选，必须由人执行删除。旧 `sub_task_demo` 队列的 workflow 留在 Temporal 里，需要时 terminate。
- 未在线上 apply：`faary` 不是 `development` 单元；本仓库只做只读校验，发布由人确认后执行 `./namespaces/faary/apply.sh`。

## Testing

- `kubectl kustomize namespaces/faary`：五处主容器都是 `faary/agent-worker:0.0.20`，init `migrate` 是 `faary/agent-worker-migration:0.0.4`；渲染结果里已没有 `agent-worker-sub-task-demo`，新增 `agent-worker-worker`。
- 用 `kubectl create --dry-run=client -f` 处理渲染结果，通过；再把 JSON 解析成 Deployment 对比：`agent-worker-worker` 的 env 与 `agent-worker-dispatcher` 的 env 名称、值 / `secretKeyRef` 完全一致，`command` 为 `worker`，`terminationGracePeriodSeconds` 为 600；`agent-worker-activities` 有 `AGENT_ASSETS_SERVICE=agent-assets-headless:50050` 与 `AGENT_ASSETS_SERVICE_TOKEN`（`secrets/grpcTokenAgentAssets`）。
- 未跑 `kubectl apply --dry-run=server`：本机没有 `faary` 命名空间，且 `faary` 是线上单元；只做 client dry-run。
- 无法从本机确认 ECR 里已有 `0.0.20` / `0.0.4`：本机 AWS 身份没有 `783037964060` 账号的 `ecr:DescribeImages` 权限（同 0.0.18 / 0.0.19 note）。源码仓库两个 tag 都存在且指向同一提交 `1c55895`，`docker_build.sh` 只在 push 成功后才建 tag，按此推断镜像已推送。
- 未在集群验证 worker 子任务端到端链路（需要 dispatcher 实际创建子任务、worker 调模型与 message、`report_status` 唤醒 dispatcher），也未验证 agent-assets 的真实 gRPC 调用；发布后看 worker / activities / dispatcher 日志与 Temporal workflow history。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.19](2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md)
- [agent-worker 0.0.36（子任务与消息 id 解绑）](2026-12-17-upgrade-faary-agent-worker-0.0.36.md)
- [agent-assets 服务与 caller 约定](2026-12-08-add-faary-agent-assets.md)
- [facilities 运维站点的 worker 覆盖键](2026-12-02-add-facilities-site.md)
- [agent-worker 的 Pod Identity 身份](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)
- 应用侧设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/architecture/2026-12-08-worker-sub-task-agent.md`、`…/feature/2026-12-08-assets-harness-tools.md` 与 `…/feature/2026-12-08-post-writing-skill.md`（跨仓库，无法用相对链接）。
