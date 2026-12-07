# Agent Note: faary 的 agent-worker 业务 Deployment

Status: implemented

## Problem

`faary` 里已经有 Temporal（Helm release）、Secret `secrets`，以及由人在集群侧维护的 ServiceAccount `agent-worker`（见 [SA note](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)），但业务侧还没有任何工作负载清单。`xxxistaken-agent` 的四个进程（`bridge`、`dispatcher`、`activities`、`sub-task-demo`）需要以同一镜像、不同入口跑在集群里，共用 S3 读写身份，启动前还要把 `xxxistaken-agent` 仓库里的 `migrations/` 应用到 Aurora 的 `agent_worker` 库（2026-11-30 起业务库按服务拆开，见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)）。

如果这些 Deployment 不入库，它们与 README 已约定的 Secret 键名、Temporal 地址、S3 bucket、SA 名就会在另一处维护，换环境或轮换凭据时容易只改一半；四个进程的公共配置（镜像、init 迁移、SA、bucket）也会各写一份、慢慢漂移。

## Decision

`namespaces/faary/` 最初新增四个 Deployment，2026-12-04 起为五个（新增 `agent-worker-guest`，见 [guest note](2026-12-04-add-faary-agent-worker-guest.md)），并列入同目录 `kustomization.yaml` 的 `resources`：

| Deployment | `command` | 额外环境变量 |
| --- | --- | --- |
| `agent-worker-activities` | `activities` | `DB_HOST` / `DB_USER` / `DB_PASSWORD` / `DB_NAME`、`MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN`、`ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN`、`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`、`FACILITIES_REDIS_HOST` |
| `agent-worker-dispatcher` | `dispatcher` | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL`、`USE_FACILITIES` |
| `agent-worker-guest` | `guest` | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL`、`USE_FACILITIES` |
| `agent-worker-sub-task-demo` | `sub-task-demo` | 无 |
| `agent-bridge` | `bridge` | `MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN`、`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`（0.0.14 起，OAuth 完成事件轮询） |

只有 `agent-worker-activities` 带迁移 init 容器；dispatcher / guest / sub-task-demo / bridge 不直接访问数据库，清单里没有 init 容器（理由见下一节）。

四条共同的约定：

1. **镜像与入口**：应用镜像统一为 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker:0.0.18`（2026-11-30 由 0.0.1 升到 0.0.2，见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)；2026-12-01 依次升到 0.0.3、0.0.4、0.0.5、0.0.6，2026-12-02 升到 0.0.7、0.0.8，每次所有 worker 一起改：0.0.5 用于更新 `dispatcher` 的 system prompt，0.0.6 用于 facilities 动态配置 `dispatcher` 的 system prompt（facilities 地址只注入 activities），0.0.7 支持 `conversation_id` / `related_inbound_message_id`（`dispatcher` 的最终回复与工具消息把回复路由到用户最近使用的会话、并带上对应入站消息 id，`bridge` 把 `AgentDispatch` / `ChatMessage` 的 `conversation_id` 投给 dispatcher；无新增环境变量、`agent_worker` schema 不变），0.0.8 实现外部工具确认的零信任执行（写工具返回 `wait_confirmation` 时由运行时把挑战与 canonical 参数冻结进 session state，模型只拿 `pending_id` / 摘要 / 过期时间；用户确认后由内置控制工具用当前入站消息 id 执行，`confirmation_id` 与 `confirmed_by_message_id` 不再经过模型；无新增环境变量、`agent_worker` schema 不变，`dispatcher` 与 `activities` 必须同版本——本仓库所有 worker 清单同一镜像，一起升），0.0.9 完成 facilities 覆盖对接：dispatcher 新增 `AI_CLIENT`（Secret 键 `aiClient`，`openai` / `gemini`）与固定值 `USE_FACILITIES=true`，facilities 地址仍只在 activities、无 schema 变更（见 [facilities / AI_CLIENT note](2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md)），0.0.10 支持 guest 类型消息：`bridge` 对 `uid=0` 的入站消息按 `identity_id` 路由到 `guest-{identity_id}` 与 `guest` 任务队列，新增 `agent-worker-guest` Deployment 承载 `GuestWorkflow`；`activities` 新增 account gRPC 客户端（`ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN`，channel identity 等 account activity）；`agent_worker` schema 由 migration 0.0.2 更新（见 [guest note](2026-12-04-add-faary-agent-worker-guest.md)），0.0.3 / 0.0.4 的原因见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 的更新历史），0.0.11 增加 think level：`dispatcher` / `guest` 新增固定值 `THINK_LEVEL=high`，并在 `USE_FACILITIES` 打开时读取 facilities 的 `override:dispatcher-think` / `override:guest-think` 覆盖（workflow 级、不查 developer），五份清单一起升；0.0.12 把该覆盖的解析改成 `validate_json`，与 facilities site 存 JSON 字符串的约定对齐；0.0.13 修复 `create_chat_options` activity 未声明 async 的 bug（见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)），0.0.14 增加 trigger 唤醒：workflow 读取 `trigger_message` 并只在模型消费后标记已读，bridge 轮询 tools 的 OAuth 完成事件并以 `trigger` 信号唤醒 `dispatch-{uid}`，migration 0.0.3 提供 `trigger_message`（见 [trigger note](2026-12-06-add-faary-agent-worker-trigger-oauth.md)），0.0.15 把 bridge 的事件轮询换成 `ToolEventService`，0.0.16 放开出站消息类型（image / document / WhatsApp template，见 [outbound note](2026-12-07-add-faary-agent-worker-outbound-message-types.md)），0.0.17 取消 facilities 内容覆盖的 developer 门控（`USE_FACILITIES` 成为唯一开关，`config:developer-list` 只剩 run 链接用途，见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)），0.0.18 增加 guest onboarding handoff：游客注册/绑定成功后 guest workflow 静默生成交接摘要、写 `target=dispatcher` 的 trigger 并 signal `dispatch-{uid}`，随后把 guest session 的 S3 对象改名备份（无新环境变量、无 migration；通用桶 rename 需要的 SA `s3:DeleteObject` 已于 2026-12-07 连同 `s3:DeleteObjectVersion` 补齐，在途 guest workflow 只有停在收尾边界的少数会重放失败，见 [handoff note](2026-12-07-add-faary-agent-worker-guest-handoff.md)）。`worker.dockerfile` 有意不设 ENTRYPOINT（同一镜像给多个进程用），因此每个 Deployment 用 `command` 指定入口（Kubernetes 的 `command` 覆盖镜像 ENTRYPOINT），不写 `args`。
2. **身份**：统一 `serviceAccountName: agent-worker`。S3 权限来自它的 EKS Pod Identity 关联，SA 与 IAM 关联都由人维护、不在本清单里（[SA note](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)）。没有把 `automountServiceAccountToken` 关掉：Pod Identity 的 projected token 不依赖默认挂载，但保留默认值避免给以后的凭据链用法埋坑。
3. **副本**：全部 `replicas: 1`（内部测试阶段）；扩容只改这一行。
4. **公共环境变量**：`TEMPORAL_SERVICE=temporal-frontend:7233`、`S3_BUCKET=agent-backup-783037964060-us-east-1-an`、`LOG_LEVEL=INFO`（2026-12-02 起五个主容器统一为 INFO；golang-migrate 的 init 迁移容器不读它，所以不注入）。服务专属变量沿用 [`SECRETS.md`](../../../../SECRETS.md) 的约定：activities 用 `rdsAgentWorkerPassword`（`DB_PASSWORD`）与 `rdsAgentWorkerUri`（init 迁移），dispatcher 与 guest 用 `aiClient` / `aiBase` / `aiKey` / `aiModel`；`MESSAGE_SERVICE` 固定为 `message-headless:50050`（2026-12-01 起指向 message 的 headless Service，见 [headless note](../architecture/2026-12-01-add-faary-headless-services.md)；裸服务名 + 显式端口，不依赖应用缺省端口），引用它的 activities 与 bridge 同时注入 `MESSAGE_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryMessage`，与 message 服务端 `GRPC_AUTH_TOKEN` 同一个键，见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)）。2026-12-01 起 activities 另注入 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryTools`，与 tools 服务端 `GRPC_AUTH_TOKEN` 同一个键），形状与 `MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN` 一致，供 activities 里调 `tools` 的 gRPC 使用。0.0.14 起 `agent-bridge` 也注入同一对 `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`，供它轮询 OAuth 完成事件（`ClaimOAuthCompletionEvent`）。0.0.10 起 activities 另注入 `ACCOUNT_SERVICE=account-headless:50050` 与 `ACCOUNT_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryAccount`，与 account 服务端 `GRPC_AUTH_TOKEN` 同一个键），供 channel identity 等 account activity 使用。dispatcher 与 guest 还各注入固定值 `THINK_LEVEL=high`（0.0.11 起，等价于 `--think-level`，按 `aiClient` 映射成 provider 专用参数）；guest 的 `uid=0` 不是 developer，0.0.10 时不注入 `USE_FACILITIES`，0.0.11 起注入并读取不查 developer 的 `override:guest-think`；0.0.17 起同一开关也放行 `override:guest-instructions`（内容覆盖取消 developer 门控），`config:developer-list` 只剩 run 链接用途（见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md) 与 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)）。activities 的 `DB_USER` / `DB_NAME` 都是 `agent_worker`，`DB_HOST` 用明文 writer endpoint（Secret 没有单独的 host 键），见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)。2026-12-01 按用户要求删掉 activities 的 `DB_SSL_MODE`（原值 `disable`）：应用不再收到这个变量，SSL 行为回到应用侧默认；其余 `DB_*` 不变。2026-12-01 按用户要求给 activities 再加固定值 `FACILITIES_REDIS_HOST=valkey.facilities`，指向 [facilities 单元](2026-12-01-add-facilities-valkey.md)里 Valkey 的 ClusterIP Service——这是 `faary` 清单里唯一一处跨命名空间的地址：写成 `<Service>.<Namespace>`，靠 Pod 的 `svc.cluster.local` DNS 搜索域解析成 `valkey.facilities.svc.cluster.local`；清单里只给 host（端口 6379 在应用侧配置），该实例无密码，所以没有配套的密码变量；连通性上不需要改策略——`faary` 现有 NetworkPolicy 只限制入站，`facilities` 唯一的 NetworkPolicy 只选中 `site` 并放行 `cloudflare` → 3000，不涉及 Valkey。`FACILITIES_REDIS_HOST` 仍只注入 `agent-worker-activities`：0.0.6 起 facilities 里还存放 `dispatcher` 的 system prompt 动态配置，0.0.9 起 dispatcher 另注入固定值 `USE_FACILITIES=true` 打开这些覆盖（local activity `read_env` 读取；0.0.17 起内容覆盖对所有会话生效、不再查 `config:developer-list`），但 Redis 地址仍只在 activities，`dispatcher` / `guest` / `sub-task-demo` / `bridge` 都不注入地址。

## 数据库迁移

只有 `agent-worker-activities` 有 init 容器 `migrate`：

- DB 访问集中在 activities 的 database / subtask activity：`psycopg` 只被 `schedule/activities/database_activities.py`、`schedule/activities/subtask_activities.py` 与 `worker/activities.py` 引用；dispatcher / guest / sub-task-demo 的 DB 读写走 Temporal activity，bridge 用 `client.execute_activity(..., task_queue="activities")`，这四个进程的 Pod 里都没有数据库连接。
- 镜像 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker-migration:0.0.3`，由 `migration.dockerfile` 从 `migrate/migrate:v4.20.1` 构建，ENTRYPOINT 是 `migrate -path /migrations`，SQL 已 COPY 进镜像；
- 这里只补 `-database $(RDS_AGENT_WORKER_URI) up`，URI 由 `secretKeyRef secrets/rdsAgentWorkerUri` 注入到同容器环境变量 `RDS_AGENT_WORKER_URI`（Kubernetes 在 `args` 里展开 `$(VAR)`）；URI 指向 `agent_worker` 库与用户；
- schema 在 activities 的 Pod 启动前就绪；其余四个进程的 DB 调用都经 Temporal 到达 activities，不会先于它触达表。
- activities 扩到多副本时，多 Pod 同时启动由 golang-migrate 的 PostgreSQL advisory lock（默认 `-lock-timeout` 15s）串行，已是最新版本时是 no-op。
- 前提：`migrations/` 的文件名必须符合 golang-migrate 的 `<version>_<name>.{up,down}.sql` 格式（早期是 `00001_init.{up,down}.sql`；0.0.2 起包含 guest 会话所需的 `00002_*` 迁移；0.0.3 起包含 OAuth trigger 的 `00004_*` 与登录用户 dispatch history uid 唯一索引的 `00005_*`）。

## 优雅关闭（dispatcher 与 guest）

`agent-worker-dispatcher` 与 `agent-worker-guest` 的 Pod 模板各设 `terminationGracePeriodSeconds: 600`（10 分钟；Kubernetes 不设时默认 30s）。这两个进程内部都有 agent 逻辑，Pod 收到 SIGTERM 后还要把手上正在执行的任务收尾，默认 30s 不足以覆盖一次模型调用链路，会在收尾途中被 SIGKILL。

- 这个字段只延长 kubelet 等容器退出的上限，**不保证任务一定完成**：应用侧仍要监听 SIGTERM、停止领取新任务并在 600s 内退出；超时后仍会 SIGKILL。
- 设置范围：dispatcher 与 guest（两者都有 agent 逻辑）；activities / sub-task-demo / bridge 保持默认 30s。
- 代价：滚动更新、`kubectl delete pod`、节点 drain 遇到在跑的任务时最多多等 10 分钟；`replicas: 1` 时默认 RollingUpdate（`maxSurge` 1 / `maxUnavailable` 0）会先起新 Pod 再停旧 Pod，服务不中断但发布完成时间会变长。要立刻删 Pod 只能用 `--force --grace-period=0`，代价是打断任务。

## 其它取舍

- **没有 Service / Ingress / 探针**：五个进程都是 Temporal worker 或消息接入（`bridge`），只做出站连接；镜像也没有 HTTP 健康端口，探针没有可指向的东西。健康检查靠 Temporal worker 的 poller 日志与 `kubectl get pods`。
- **资源**：起步值是 `requests.cpu 50m~200m` / `requests.memory 64Mi~256Mi`、`limits.memory 128Mi~1Gi`，具体值在各 YAML 里；activities 的 migrate init 是 `100m` / `64Mi`、`limits.memory 128Mi`；sub-task-demo 是演示进程、给得最小，也是唯一设了 `limits.cpu` 的。数值按实际用量调整，不影响其它约定。
- **不写 `metadata.namespace`**：目录级约定，由 `-n faary` 决定。
- **`apps/v1/Deployment` 进 `apply.sh` 的 `prune_allowlist`**：删掉某个 Deployment 后 `--list-prune` 能把它列为候选（仍只列不删）。
- **仍然不由 agent 自动 apply**：`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只由人执行 `./namespaces/faary/apply.sh`。

## Verification

2026-11-30：

- `kubectl kustomize namespaces/faary` 渲染出 Namespace、NetworkPolicy 与四个 Deployment；
- `kubectl create --dry-run=client -f <渲染结果>` 与 `kubectl apply --dry-run=server -n default -f <渲染结果>` 都通过（本地 OrbStack 集群没有 `faary` 命名空间，因此 server dry-run 落在 `default`，只校验 API schema，未创建任何对象）；
- `bash -n namespaces/faary/apply.sh` 通过；
- 移除 dispatcher / sub-task-demo / bridge 的 init 容器后重新渲染、client 与 server dry-run 再次通过（2026-11-30）；
- 把 `agent-bridge` 与 `agent-worker-activities` 的 `MESSAGE_SERVICE` 从 `message` 改成 `message:50050` 后重新渲染，`kubectl kustomize namespaces/faary` 中两处值均为 `message:50050`，client 与 server dry-run 再次通过（2026-11-30）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.1` 升到 `0.0.2`，并给 activities 与 bridge 在 `MESSAGE_SERVICE` 之后加 `MESSAGE_SERVICE_TOKEN`（`secrets/grpcTokenFaaryMessage`）后重新渲染，client 与 server dry-run 通过（2026-11-30，见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)）；
- 把 activities 的 `DB_*` 与 init 迁移切到 `agent_worker` 的键（`rdsAgentWorkerPassword` / `rdsAgentWorkerUri`、`DB_USER` / `DB_NAME=agent_worker`、`DB_HOST` 用明文 writer endpoint）后重新渲染，client dry-run 通过（2026-11-30，见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)）；
- 把 `agent-bridge` 与 `agent-worker-activities` 的 `MESSAGE_SERVICE` 从 `message:50050` 改为 `message-headless:50050` 后重新渲染，client 与 server dry-run 通过（2026-12-01，见 [headless note](../architecture/2026-12-01-add-faary-headless-services.md)）；
- 删掉 `agent-worker-activities` 主容器的 `DB_SSL_MODE=disable` 后重新渲染，`kubectl kustomize namespaces/faary` 里 activities 的 `DB_*` 只剩 `DB_HOST` / `DB_USER` / `DB_PASSWORD` / `DB_NAME`、不再出现 `DB_SSL_MODE`，client 与 server dry-run 通过（2026-12-01）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.2` 升到 `0.0.3` 后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.3`、migration init 仍为 `agent-worker-migration:0.0.1`，client 与 server dry-run 通过（2026-12-01）；
- 把四个 Deployment 的镜像再升到 `agent-worker:0.0.4` 后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.4`、migration init 仍为 `agent-worker-migration:0.0.1`，client 与 server dry-run 通过（2026-12-01）；
- 给 activities 在 `MESSAGE_SERVICE_TOKEN` 之后加 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryTools`）后重新渲染，`kubectl kustomize namespaces/faary` 中两处值符合预期，client dry-run 通过（2026-12-01）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.4` 升到 `0.0.5`（更新 `dispatcher` 的 system prompt）后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.5`、migration init 仍为 `agent-worker-migration:0.0.1`，client `--dry-run=client` 通过（2026-12-01）；
- 把四个主容器（`bridge` / `activities` / `dispatcher` / `sub-task-demo`）的 `LOG_LEVEL` 从 `DEBUG` 改成 `INFO` 后重新渲染：`kubectl kustomize namespaces/faary` 中恰好四处 `name: LOG_LEVEL` / `value: INFO`，activities 的 init 容器 `migrate` 仍只有 `RDS_AGENT_WORKER_URI`，`kubectl apply --dry-run=client -f` 通过（2026-12-02）；
- 给 activities 主容器在 `TOOLS_SERVICE_TOKEN` 之后加固定值 `FACILITIES_REDIS_HOST=valkey.facilities` 后重新渲染：`kubectl kustomize namespaces/faary` 中该变量恰好一处（`deployment.apps/agent-worker-activities`）、值为 `valkey.facilities`，`migrate` init 容器仍只有 `RDS_AGENT_WORKER_URI`；渲染结果 `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过（2026-12-01）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.5` 升到 `0.0.6`（facilities 动态配置 `dispatcher` 的 system prompt）后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.6`、migration init 仍为 `agent-worker-migration:0.0.1`，client 与 server dry-run 通过（2026-12-01）；
- 撤回 `agent-worker-dispatcher` 的 `FACILITIES_REDIS_HOST`（facilities 地址只属于 activities）后重新渲染：`kubectl kustomize namespaces/faary` 中该变量恰好一处（`deployment.apps/agent-worker-activities`）、值为 `valkey.facilities`，`migrate` init 容器仍只有 `RDS_AGENT_WORKER_URI`；渲染结果 `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过（2026-12-01）；
- 给 `agent-worker-dispatcher` 的 Pod 模板加 `terminationGracePeriodSeconds: 600` 后重新渲染：`kubectl kustomize namespaces/faary` 中该字段恰好一处（`deployment.apps/agent-worker-dispatcher`），其余三个 worker 不出现；client 与 server dry-run 通过（2026-12-01）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.6` 升到 `0.0.7`（支持 `conversation_id` / `related_inbound_message_id`）后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.7`、migration init 仍为 `agent-worker-migration:0.0.1`，client 与 server dry-run 通过（2026-12-02）；
- 把四个 Deployment 的镜像从 `agent-worker:0.0.7` 升到 `0.0.8`（外部工具确认的零信任执行）后重新渲染，`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.8`、migration init 仍为 `agent-worker-migration:0.0.1`，client 与 server dry-run 通过（2026-12-02）；
- 给 dispatcher 加 `AI_CLIENT`（`secretKeyRef secrets/aiClient`）与固定值 `USE_FACILITIES=true`，并把四个 Deployment 从 `agent-worker:0.0.8` 升到 `0.0.9` 后重新渲染：`kubectl kustomize namespaces/faary` 中四处的镜像均为 `agent-worker:0.0.9`、migration init 仍为 `agent-worker-migration:0.0.1`；`AI_CLIENT` / `USE_FACILITIES` 各一处且都在 `agent-worker-dispatcher`，`FACILITIES_REDIS_HOST` 仍恰好一处（`agent-worker-activities`，值 `valkey.facilities`）；渲染结果 `kubectl apply --dry-run=client -f -` 与 `kubectl apply --dry-run=server -n default -f -` 都通过（2026-12-03）；
- 2026-12-04：把四个既有 worker 与新增的 `agent-worker-guest` 统一到 `agent-worker:0.0.10`（支持 guest 类型消息），把 migration init 从 `agent-worker-migration:0.0.1` 升到 `0.0.2`（更新 `agent_worker` schema），并给 activities 在 `MESSAGE_SERVICE_TOKEN` 之后加 `ACCOUNT_SERVICE=account-headless:50050` 与 `ACCOUNT_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryAccount`）后重新渲染：`kubectl kustomize namespaces/faary` 中五处 `agent-worker:0.0.10`、init 为 `agent-worker-migration:0.0.2`；guest Deployment 的 `command` 为 `guest`、`AI_*` 四键各一处（与 dispatcher 相同）、`terminationGracePeriodSeconds: 600`；`ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN` 只在 activities；渲染结果 `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过；
- 2026-12-04（think level）：五份清单从 `agent-worker:0.0.10` 升到 `0.0.11`，并给 dispatcher / guest 各加固定值 `THINK_LEVEL=high`、给 guest 加 `USE_FACILITIES=true` 后重新渲染：`kubectl kustomize namespaces/faary` 中五处 `agent-worker:0.0.11`、migration init 仍为 `0.0.2`；`THINK_LEVEL` 与 `USE_FACILITIES` 各恰好两处（`deployment.apps/agent-worker-dispatcher`、`deployment.apps/agent-worker-guest`），activities / sub-task-demo / bridge 都没有；渲染结果 `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过，`bash -n namespaces/faary/apply.sh` 通过（细节见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)）；
- 2026-12-04（0.0.12）：应用修正 think 覆盖的 JSON 解析后，五处 `agent-worker` 只换 tag 到 `0.0.12` 再渲染，`THINK_LEVEL` / `USE_FACILITIES` 分布不变，client 与 server dry-run 通过；
- 2026-12-04（0.0.13）：应用把 `create_chat_options` 改为 `async def` 后，五处 `agent-worker` 只换 tag 到 `0.0.13` 再渲染，环境变量与 migration 不变，client 与 server dry-run 通过；
- 2026-12-06（0.0.14 / migration 0.0.3）：五处 `agent-worker` 换到 `0.0.14`、init 换到 `agent-worker-migration:0.0.3`，并给 `agent-bridge` 在 `MESSAGE_SERVICE_TOKEN` 之后加 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryTools`）后重新渲染：`kubectl kustomize namespaces/faary` 中五处 `agent-worker:0.0.14`、init 为 `agent-worker-migration:0.0.3`，`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` 各恰好两处（activities 与 bridge）；渲染结果 `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过；
- **未在线上 apply**：镜像拉取、init 迁移、worker 连 Temporal / Aurora / S3 / 消息服务都需要人工应用后验证。连消息服务的端口（`50050`）同样只在应用后由 bridge / activities 的日志暴露。首次应用建议先看 init 容器日志（`kubectl -n faary logs deploy/agent-worker-activities -c migrate`）再确认 worker 就绪。

## Alternatives considered

**每个进程一份独立 kustomization / 独立目录**——所有 worker Deployment 属于同一命名空间、同一镜像与 SA，拆目录只会多几份 `managed-by` 标签与 `apply.sh`；落选。

**把公共环境变量放进 ConfigMap，用 `envFrom` 注入**——能少写两行，但引入一个额外对象与一层间接，Secret 仍然要逐项 `secretKeyRef`；公共值只有两个，重复成本低于多一个资源。落选。

**用 Kustomize component 或 patches 去重 init 容器与公共 env**——能减少重复，但渲染结果不再是一眼可读的完整 Deployment，review 与排障都要先跑 `kustomize build`；本仓库约定显式清单，每个 worker 文件各写一份更直接；guest 加入后仍是这个选择。落选。

**一个 Deployment 里放多个容器**——这些进程的扩缩容、故障与重启边界不同（`bridge` 是消息接入，其余是 Temporal worker），同 Pod 会把它们的生命周期绑死，也无法独立扩副本。落选。

**迁移用独立 Job / Helm hook，只跑一次**——Job 不重复执行，但需要额外保证“Job 完成后再滚动 Deployment”，否则 worker 可能先于迁移启动；init 容器提供强顺序，PostgreSQL advisory lock 解决并发重复。落选。

**把入口写成 `args`（依赖镜像 ENTRYPOINT）**——镜像是被有意做成无 ENTRYPOINT 的，`args` 没有可追加的入口；`command` 才是唯一正确的覆盖点。落选。

**每个 Deployment 都挂迁移 init 容器**——最初四个都挂，靠 advisory lock 处理并发；但 DB 访问只发生在 activities，其余三个 Pod 的迁移不会被用到，滚动更新还多等一次锁。现在只在 activities 上挂，schema 由它的 init 保证。落选。

**`FACILITIES_REDIS_HOST` 用 FQDN `valkey.facilities.svc.cluster.local`**——更不依赖 DNS 搜索域，但用户指定固定值 `valkey.facilities`，且 Pod 的搜索域里本就有 `svc.cluster.local`、短名同解析，短名还更容易看出「Service + 命名空间」这层结构。落选。

**把 `FACILITIES_REDIS_HOST` 也注入 `dispatcher` / `guest` / `sub-task-demo` / `bridge`**——本次由用户确认这个地址只属于 activities：`dispatcher` 的 system prompt 虽然用 facilities 做动态配置，但地址留在 activities 一处；0.0.9 给 dispatcher 加的只是 `USE_FACILITIES` 开关，不是地址。guest 的 `uid=0` 本来就不是 developer，打开指令 / skill 覆盖不会生效（0.0.11 起为了不查 developer 的 `override:guest-think` 才给 guest 注入开关，但地址仍不注入）；另外两个进程也没有确认读这个变量，清单保持最小、避免给出误导性的依赖声明。落选。

**把 `valkey.facilities` 的地址放进 Secret 或 ConfigMap**——它无密码、不是凭据，也不按环境变化；固定值直接写在清单里可读性最好。落选。

**所有 worker 都设 `terminationGracePeriodSeconds: 600`**——activities / sub-task-demo / bridge 的任务通常较短，统一拉长会让滚动更新与节点维护无谓多等 10 分钟；只给有 agent 逻辑的 dispatcher 与 guest。落选。

**用 `preStop` 的 `sleep` 拖时间**——`preStop` 只是把 SIGTERM 推迟，并不会等任务收尾，还白占 grace 时间；`terminationGracePeriodSeconds` 才是 kubelet 等待容器退出的边界。落选。

## Consequences

- 五个 Deployment 文件重复公共环境变量；换镜像 tag、bucket 或 SA 名要改五处；迁移镜像只在 activities 一处引用。
- activities 每次 Pod 启动（重启、扩容、滚动更新）都会跑一次迁移；扩到多副本时后到的实例最多等 15s 锁，仍拿不到就失败、由 kubelet 重启 init 容器重试；迁移失败会让 activities 停在 `Init`，依赖它的 DB activity 全部不可用。
- `agent-worker:0.0.14` 与 `agent-worker-migration:0.0.3` 是可变 tag：重新 push 同一 tag 后 `IfNotPresent` 不会重拉，需要 `kubectl -n faary rollout restart deploy/<name>` 或换 tag。
- ECR 私有仓库的拉取权限在节点侧（EKS Auto Mode 节点角色）；仓库里没有 `imagePullSecrets`，拉取失败先查节点 IAM，而不是往清单里塞凭据。
- `MESSAGE_SERVICE=message-headless:50050`（2026-12-01 起指向 message 的 headless Service，见 [headless note](../architecture/2026-12-01-add-faary-headless-services.md)）用裸服务名加端口，只在 `faary` 命名空间内解析；消息服务若不在同一命名空间，需要改成 FQDN（并确认 NetworkPolicy）。端口与 `MESSAGE_SERVICE_TOKEN` 的 Secret 键名写死在清单里（`agent-bridge` 与 `agent-worker-activities` 各一处），消息服务换端口或轮换 token 要同步改这两处，并重启这两个 Deployment。`TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN` 写死在 activities 与 bridge 两处（bridge 自 0.0.14 起），tools 换端口或轮换 `grpcTokenFaaryTools` 要改这两处并重启 activities 与 bridge。
- `agent-worker:0.0.7` 起 `dispatcher` / `bridge` 会向消息服务发送 `conversation_id` 与 `related_inbound_message_id`，清单侧不需要新增环境变量（两个字段在 `faary.message.v1` 的 `SendMessageRequest` 里已有各自序号）。回复能否真的路由到用户最近使用的会话、以及两个字段来自不同会话的组合是否被服务端接受，取决于 message 侧实现且尚未与服务端确认；排障时看 dispatcher 日志与消息服务的投递记录，不要只看 Pod 是否就绪。
- `agent-worker:0.0.8` 起外部工具写操作的确认是零信任的：pending 记录存在 session state 的 `custom.pending_tool_confirmations`（最多 8 条，过期在 `before_run` 清理），`confirmation_id` 与冻结的 canonical 参数不进入模型上下文，`confirmed_by_message_id` 取当前 inbound 批次最后一条消息。`dispatcher` 与 `activities` 必须同版本：滚动更新期间新旧容器短暂混跑时确认重试会失败，普通工具调用不受影响；排障看 dispatcher 日志与 session state，而不是只看 Pod 是否就绪。
- `agent-worker:0.0.9` 起 dispatcher（0.0.10 起还有 guest）需要 `secrets/aiClient`（值只能是 `openai` 或 `gemini`）：缺键会让 Pod 停在 `CreateContainerConfigError`，值非法会让容器启动即退出。`USE_FACILITIES=true` 是 facilities 覆盖的唯一开关：0.0.17 起内容覆盖（dispatcher 指令 / 技能正文 / guest 指令）对所有会话生效，不再要求 `config:developer-list`（该名单只剩 run 链接用途）；0.0.11 起同一个开关还是 `override:dispatcher-think` / `override:guest-think` 的门控，该覆盖是 workflow 级。facilities 不可达时按未配置 / `THINK_LEVEL` 回退。
- `agent-worker:0.0.10` 起 guest 类型消息由新增的 `agent-worker-guest` 消费：bridge 把 `uid=0` 的入站消息按 `identity_id` 投到 `guest` 队列，缺 `identity_id` 的消息被丢弃并释放 lease；没有这个 Deployment 时游客 workflow 只排队不执行。该版本依赖 migration 0.0.2 的 `identity_id` 等 schema 变更（0.0.2 只执行 `up`，没有回滚路径），且 `DispatchInitParam.identity_id` 变为必填——应用侧确认线上没有在途 dispatcher；若集群里仍有旧 workflow，滚动更新后 replay 会失败。游客工具与系统指令仍在应用侧施工，部署就绪不代表游客对话端到端可用，排障看 `kubectl -n faary logs deploy/agent-worker-guest` 与 workflow history。
- `agent-worker:0.0.14` 起 OAuth 完成事件经 bridge → `trigger_message` → `trigger` 信号唤醒 `dispatch-{uid}`。清单侧只有 bridge 多了 `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`；tools 侧没有 `ConnectionService.ClaimOAuthCompletionEvent`（例如当前 `faary/tools:0.0.4` 早于该 RPC）时，bridge 每秒记一条 warning 且不会产生 trigger，普通消息链路不受影响。worker 0.0.14 用的是 pull 队列契约（faary-tools `da80078`..`44d53b8`）；tools HEAD（`e027e43`）已改名为 `ToolEventService.ClaimToolEvent`，直接升到那一版会让 bridge 永远 UNIMPLEMENTED，必须与 worker 同轮改造。见 [trigger note](2026-12-06-add-faary-agent-worker-trigger-oauth.md)。
- migration 0.0.3 的 `00005_*` 是 `(uid, message_id) where uid > 0` 的 partial unique index：生产库若已有重复的登录用户 dispatch history 行，`migrate up` 会失败、activities 停在 `Init`。应用前先只读核对；`migrate` 只 `up`，回退 worker 不会回退 schema。
- 五个 worker 共用一个 SA 与 S3 桶，CloudTrail 只能区分到角色，不能区分到进程。
- `agent-worker-activities` 从 2026-12-01 起有一个跨单元运行时依赖：`FACILITIES_REDIS_HOST` 指向的 Valkey 在 `facilities` 单元，`faary` 的 apply 不会创建它。`facilities` 不存在时 Pod 照常启动（变量只是地址字符串），但用到这个键值空间的逻辑会在连接时报错；排障先看 `kubectl -n facilities get deploy valkey` 与 `valkey.facilities` 能否解析。该实例无密码、无持久化，不能放业务数据或凭据；0.0.6 起 facilities 里还存放 `dispatcher` 的 system prompt 动态配置（地址仍只注入 activities），0.0.9 起 dispatcher 用固定值 `USE_FACILITIES=true` 启用这些覆盖，0.0.17 起对所有会话生效（不再查 `config:developer-list`）；0.0.11 起 guest 也开同一开关读取 `override:guest-think`，0.0.17 起还包括 `override:guest-instructions`。Valkey 重建或滚动后会清空，需要重新写入，读不到时按未配置回退内置内容。
- dispatcher 的 `terminationGracePeriodSeconds: 600` 只影响删除 Pod 的路径（滚动更新、节点 drain、`kubectl delete pod`）：有任务在跑时最多等 10 分钟。应用侧不处理 SIGTERM 时，这 10 分钟只是延迟 SIGKILL，任务照样会断。
- 仍未 apply：在人工执行前，集群里没有这五个 Deployment；`--list-prune` 新增 Deployment 只会改变候选范围，不改变“从不自动删除”的行为。
