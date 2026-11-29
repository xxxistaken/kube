# Agent Note: faary 线上 Temporal 的 Helm values

Status: proposed

## Problem

线上业务（`xxxistaken-agent`，Python 3.13）的 worker 需要一个 Temporal：`bridge` 把用户消息投递给 Temporal，`dispatcher` / `activities` / `sub-task-demo` 三个 worker 各自消费 task queue。线上集群是 **AWS EKS**，业务命名空间 `faary`，数据库是 **Aurora Serverless v2 PostgreSQL**——和 `development` 单元里那套本地 PostgreSQL、本地 Temporal（见 [development Temporal note](../../implemented/feature/2026-11-24-add-development-temporal.md)）在连接方式、容量和归属上都不同。

本仓库负责线上这套部署的声明式配置，但 `namespaces/faary/` 目前只有 Namespace 对象，没有任何 Temporal 配置。用户要求：**只初始化 values，不要安装**（`helm install` 前再确认一次），也不能动 `development` 里已有的 release。

输入是 `xxxistaken-agent` 项目按它自己的 development 集群实测 + 容量模型产出的线上部署调研（未入库）；本 note 把结论落到本仓库，并记录取舍。

## Proposal

在 `namespaces/faary/` 新增 `temporal-values.yaml`，按 chart `temporal` **1.8.0**（appVersion **1.32.2**，`https://go.temporal.io/helm-charts`）固化 T1 规格。它**不加进 `kustomization.yaml`**，因此 `apply.sh` 既不创建也不回收它；这与 `development` 的处理一致（Temporal 的生命周期归 Helm）。本次**不执行 `helm install/upgrade`**。

固化进 values 的内容：

- **副本与资源**：内部测试阶段 `server.replicaCount: 1`（frontend / matching 用它）、`server.history.replicaCount: 1`、`server.worker.replicaCount: 1`；对外测试前扩回 3 / 3 / 2（纯扩容，不改 Pod 模板，不会重启已有 Pod）。server 容器默认 requests 250m/512Mi、内存上限 1Gi，**history 单独覆盖**为 500m/1Gi 请求、2Gi 上限（`server.history.resources` 是整体替换，cpu/memory 必须写全）。**所有服务都不设 CPU limit**：Temporal 是延迟敏感的 Go 服务，CFS 节流会放大 p99。
- **PDB**：frontend / matching / history / worker 各配 `podDisruptionBudget.maxUnavailable: 1`（chart 的 per-service 字段），扩到多副本后节点 drain 或集群维护时最多同时少一个副本（1 副本阶段没有实际保护作用，但保留它，扩副本后立即生效）；用 `maxUnavailable` 而不是 `minAvailable`——某个副本已经异常时 `minAvailable` 会让 drain 一直卡住。单副本的 `web` / `admintools` 不配（1 副本 + PDB 等于禁止驱逐）。
- **优雅退出**：`server.terminationGracePeriodSeconds: 60`。SDK 的 poll 是长轮询（最长 60s），默认 30s 会在滚动更新时把正在轮询的 worker 切断。
- **服务端配置**：namespace `default` + 保留期 72h（Python worker 把 Temporal namespace 硬编码成 `default`，不能改名；history 只用于排障，会话本身在 S3，保留期直接决定 Aurora 存储量）；`numHistoryShards: 512`（chart 默认值，装完不可改；T1 只需 128，按 T3/T4 预留）。
- **两个 datastore、两个库**：default → `temporal`、visibility → `temporal_visibility`，都是 `pluginName: postgres12`、`createDatabase: false`（库已存在）+ `manageSchema: true`（schema Job 只建/升级表）。**不能合并成一个库**：PostgreSQL 的 `schema_version` 表以 `(version_partition, db_name)` 为键，而 chart 1.8.0 / Temporal 1.32.2 的主库与 visibility schema 版本号不同（`1.19` / `1.14`），共用一库会互相覆盖版本行，升级时 `VerifyVersion` 失败。
- **连接池**：default `maxConns: 15` / `maxIdleConns: 5`，visibility `10` / `4`，`maxConnLifetime: "30m"`。池是每个 server Pod 各建一份；1 副本阶段 4 个 server Pod 的上界约 100 条（扩回 3/3/3/2 后约 275），稳态远低于此。`maxIdleConns` 刻意小于 `maxConns`：两者相等时连接只增不减，Aurora 缩到 min ACU 时容易内存吃紧。`maxConnLifetime` 比默认 1h 短，故障切换后更快换新连接。
- **数据库 TLS**：两个 datastore 都 `tls.enabled: true` + `enableHostVerification: false`，等价于 `sslmode=require`（加密但不对 writer endpoint 做主机名校验；verify-full 需要把 RDS CA 挂进 Pod）。
- **密码与主机**：密码用 `existingSecret` / `secretKey: rdsTemporalPassword`，chart 只渲染成 `secretKeyRef`（`TEMPORAL_DEFAULT_STORE_PASSWORD` / `TEMPORAL_VISIBILITY_STORE_PASSWORD`），ConfigMap 里是 `{{ env ... }}` 占位，密码明文不入库。`existingSecret` 指向同命名空间的 Secret `secrets`（名字已确认）。两个 `connectAddr` 直接写 Aurora **集群 writer endpoint** `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com:5432`——最初用 `<AURORA_WRITER_ENDPOINT>` 占位符、安装时 `--set` 从 `rdsHost` 注入，2026-11-29 用户明确要求改为明文入库。**必须用集群 writer endpoint，不能用实例 endpoint**（`prod-1-instance-1.…`）：后者固定在单台实例上，故障切换后会变成 reader，写入失败；见下方「更新」。
- **frontend 不开 TLS**：Python worker 侧 `Client.connect(...)` 没有 TLS 参数，frontend 一旦启用 mTLS/TLS 就连不上（需要改代码）。server 内部通信（`server.tls.internode`）可以另行开启，不影响 worker。
- **UI**：`web.replicaCount: 1`，`web.image.tag: "2.58.1"`（沿用 development 的 pin：chart 默认的 2.56.1 在 Chrome 158+ 因 CSP 整页白屏，理由见 [development Temporal note](../../implemented/feature/2026-11-24-add-development-temporal.md)）。**不带** development 的 `TEMPORAL_CSRF_COOKIE_INSECURE=true`——那是无 TLS 本地开发的降级。
- **UI 的对外访问**：不在 chart 里开 `web.ingress`，也不设 `TEMPORAL_AUTH_*`；`temporal.faary.ai` 由 `namespaces/cloudflare/` 的 cloudflared 隧道 + Cloudflare Access 提供（见 [cloudflare tunnel note](2026-11-29-add-cloudflare-tunnel.md)）。Access 只保护浏览器入口，frontend 的 gRPC 仍然匿名。
- **排障**：`admintools.enabled: true`，再用 `kubectl -n faary exec deploy/temporal-admintools -- temporal ...`。
- **跨 AZ**：frontend / history / matching 各配一条 `topologySpreadConstraints`（`topology.kubernetes.io/zone`、`maxSkew: 1`、`whenUnsatisfiable: ScheduleAnyway`，selector 匹配自带 Pod 标签）。用软约束：不知道线上节点组跨几个 AZ，硬约束可能在节点不足时让 Pod 一直 Pending。

安装步骤（**待用户确认后执行**）：

```bash
helm upgrade --install temporal temporal \
  --repo https://go.temporal.io/helm-charts --version 1.8.0 \
  -n faary -f namespaces/faary/temporal-values.yaml
```

## 更新 2026-11-29：Aurora writer endpoint 明文入库

用户要求把线上数据库地址明文写进仓库。第一版把用户给的 `prod-1-instance-1.c8vco6cua2nf.us-east-1.rds.amazonaws.com` 写进了 values；随后用 `aws rds describe-db-clusters` 核对发现它是**实例 endpoint**，集群的 writer endpoint 是 `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com`。实例 endpoint 固定在单台实例上，故障切换后会变成 reader，Temporal 的 schema/写入会失败，因此已改为集群 writer endpoint：

- `namespaces/faary/temporal-values.yaml` 的两个 `connectAddr` 从
  `<AURORA_WRITER_ENDPOINT>:5432` 改为集群 writer endpoint 的 `:5432`；安装命令不再需要
  `rdsHost` + `--set` 注入。
- README、PROJECT_STRUCTURE、values 注释同步改为集群 writer endpoint，并写明不要用实例 endpoint。
- Secret `secrets` 的 `rdsHost` 仍保留（应用侧读取），其值也应是集群 writer endpoint；密码键不变。
- 这推翻了本 note 原先“endpoint 只从 Secret 注入”的取舍：endpoint 是基础设施信息，
  不是凭据；代价是换集群时要改 git 里的文件，且主机名对仓库读者可见。安全边界仍由
  Aurora 安全组与 `rdsTemporalPassword` 决定。
- 本更新不改变“未安装”状态与其它规格。

## 线上环境事实与容量模型

用户提供的预设（调研据此展开）：

| 项 | 值 |
|---|---|
| 集群 | AWS EKS；region `us-east-1`（用户口述写作 `us-east1`，不是合法 region 名） |
| 数据库 | Aurora Serverless v2 PostgreSQL，端口 5432，**不**挂 RDS Proxy |
| 库 | `temporal`（default store）、`temporal_visibility`（visibility store）、`faary`（应用库，Temporal 不用）；三库都已存在 |
| Secret | 命名空间 `faary` 的 Secret `secrets`，键 `rdsHost`（writer endpoint，不含端口）、`rdsTemporalPassword`（用户 `temporal`，对前两库有全部权限）、`rdsFaaryPassword`（应用库 `faary`） |
| 负载 | workflow id `dispatch-{uid}`，**一批消息一个 run、处理完就 close**；每条消息约 12~16 个 action、约 40 个 history event；每轮 1~2 次模型调用（activity `start_to_close` 5min、`heartbeat_timeout` 10s），每轮把整段会话作为 activity 结果写进 history |
| T1 量级 | 50 并发用户 × 1 条/分（峰值 50 条/分 ≈ 0.83 条/秒）× 单轮 20s；调研折算 **约 0.6 round/s**、4 WFT/s、约 10 actions/s、history 约 3 GB/天（原始）、并发模型调用约 13 |
| 数据库容量 | 用户当前 min/max ACU = 1/8；建议 **min 2 / max 8**（1 ACU = 2 GiB，min 1 在连接多、scanner 跑起来时内存很紧），预估约 $140~190/月 |

扩容路径（调研给出，T1 → T4）：T2 200 用户 × 2/分（24 WFT/s，资源 ×1.5，DB min 4）→ T3 1000 × 1/分（81 WFT/s，资源 ×2，DB min 8）→ T4 2000 × 2/分（260 WFT/s，history 6 副本，DB 16~24 ACU）。优先动 `server.<svc>.resources`（history 内存最先撞）、`server.<svc>.replicaCount`（shard 被分摊，单 Pod 内存反而下降）、Aurora ACU；`numHistoryShards` 不能动，所以一开始就用 512。

## Alternatives considered

- **复用 `development` 的 `temporal-values.yaml`**——连的是集群内 PostgreSQL，库要现建，单副本、无 TLS、带 CSRF 降级；线上要的是 Aurora、多副本、DB TLS。抄一份再改等于两份漂移的配置，落选。
- **把 Temporal 渲染成 YAML 由 kustomize / `apply.sh` 应用**——与仓库“只用声明式 YAML”更一致，但 chart 的 schema Job 是 `pre-install` hook、namespace Job 是 `post-install` hook；`kubectl apply` 不认 hook，多资源 apply 又按 Kind 排序（Deployment 先于 Job），server Pod 会在建表前启动。要让顺序正确就得自己实现一遍 hook 编排，落选（同 development 的结论）。
- **主库与 visibility 共用一个 PostgreSQL 库**——少建一个库，但两个 schema 版本号不同、`schema_version` 的键包含 `db_name`，会互相覆盖版本行导致升级 `VerifyVersion` 失败，落选。
- **用 RDS Provisioned / 集群内 Postgres 代替 Aurora Serverless v2**——用户的数据库已经是 Aurora Serverless v2，换引擎不在本次范围；Provisioned 还会改变连接与成本模型，落选。
- **给 history 之外的服务也个别覆盖资源**——chart 的 `server.resources` 已是四个服务的默认值，只有 history 需要单独放大；重复声明只会增加漂移面，落选。
- **给 CPU 加 limit**——能防节点被吃满，但 CFS 节流的停顿会直接放大 p99，与 Temporal 的延迟目标冲突，落选。
- **打开 frontend TLS（mTLS）**——更安全的集群内通信，但 worker 侧 `Client.connect` 不带 TLS，需要先改 Python 代码；本次不引入，落选（internode 加密保留为后续可选项）。
- **改 Temporal namespace（如 `faary`）**——语义更清楚，但 worker 里 namespace 是硬编码的 `default`，改了就连不上，落选。
- **加 HPA**——chart 1.8.0 不提供 HPA，副本数是静态的；按 T1 也不需要，落选。
- **只靠 `--set` 传配置、values 不入库**——下次升级没人知道当时怎么配的，与仓库“声明式、可复现”的定位冲突，落选。
- **把 `connectAddr` 的 host 写死在 values 里**——最初落选：会把 Aurora writer endpoint 提交进 git（仍是基础设施信息，且换库要改文件），当时选择 `--set` 从 Secret 注入。2026-11-29 用户明确要求改成明文，这一方案现已采纳，见上方「更新」。

## Acceptance criteria

满足以下条件即视为这次提案完成：

- `helm template temporal temporal --repo https://go.temporal.io/helm-charts --version 1.8.0 -n faary -f namespaces/faary/temporal-values.yaml` 能直接渲染（endpoint 已就位），且渲染结果符合本 note 的规格：frontend / history / matching / worker 各 1 副本（内部测试阶段）、history 内存上限 2Gi、`terminationGracePeriodSeconds: 60`、ConfigMap 里两个 datastore 都是 `postgres12` + 各自的库名 + `tls.enabled: true`。
- `helm install`（用户确认后）后：schema Job 与 namespace Job `Completed`；`temporal operator namespace describe default` 显示保留期 72h；6 个 Deployment 全部 Ready；`temporal operator cluster health` 返回 `SERVING`。
- `kubectl -n faary exec deploy/temporal-admintools -- temporal workflow list` 能读到 worker 启动的 workflow；worker 侧连接 `temporal-frontend.faary.svc.cluster.local:7233` 成功。
- Aurora 侧 `DatabaseConnections` 稳态远低于推导上界（1 副本阶段约 100），`ServerlessDatabaseCapacity` 长期低于 70%。
- `kubectl diff -k namespaces/faary -n faary` 无输出：这份 values 不改变 kustomize 管理的对象。

## Risks

- **endpoint 明文**：Aurora 集群 writer endpoint 现在提交在 git 里（用户要求），任何能读仓库的人都能得知数据库主机名；它不含凭据，真正的访问控制仍靠安全组与密码。集群 writer endpoint 会跟随 Aurora 故障切换，实例级切换不需要改 values；但更换/重建集群时要同步改 values 与 Secret `secrets` 的 `rdsHost`。如果误写成实例 endpoint，故障切换后 Pod 会连到 reader 并写入失败。`Secret secrets` 若不存在，Pod 会因为 `secretKeyRef` 缺对象而起不来。
- **Schema Job 的 DDL 权限**：visibility schema 要 `CREATE EXTENSION btree_gin` 与 `CREATE FUNCTION convert_ts(...)`。`temporal` 用户对两库有全部权限时应能过；失败时让 DBA 用 `rds_superuser` 手工执行 `CREATE EXTENSION IF NOT EXISTS btree_gin;` 后重跑升级。
- **Aurora 容量**：min ACU 仍是 1 时，连接数上来、scanner 跑起来会有内存压力；建议先调到 min 2。ACU 与成本强相关（调研估算约 $140~190/月），调大前先看监控。
- **当前全部单副本（内部测试）**：任一角色 Pod 重启、OOM 或节点 drain 都会让该角色短暂不可用（worker 会收到连接错误并自动重连，workflow 不丢）；对外测试前先扩回 3 副本再放人进来。扩副本只改 `replicas`，不重建 Pod，history shard 会在新 Pod 间重新分摊，只有秒级抖动。
- **只有软反亲和、没有硬约束**：跨 AZ 用的是 `whenUnsatisfiable: ScheduleAnyway`，PDB 也只保证“最多同时少 1 个”，不能保证扩到 3 副本后三个 history 落在不同节点/AZ。节点不足时仍可能两个副本同节点，需要时再补硬 `topologySpreadConstraints` 或 `affinity`。
- **`numHistoryShards` 不可改**：512 是按 T3/T4 预留的，若后来要更多分片或更少，只能重建。空闲开销很小，接受这个代价。
- **history 内存上限 2Gi 是估算**：history 内存随活跃 workflow 与 history 体量增长；上线后要看 `container_memory_working_set_bytes`，撞上限前调大（扩 history 副本也能降低单 Pod 内存，因为 shard 被分摊）。
- **UI 版本 pin**：`web.image.tag` 固定在 2.58.1，升级 chart 不会自动跟进；每次 chart 升级要复核这个 pin 能否删掉（理由见 [development Temporal note](../../implemented/feature/2026-11-24-add-development-temporal.md)）。
- **Temporal 不在 `managed-by=faary` 回收边界内**：删掉 values 文件不会让集群里的 release 消失，必须 `helm uninstall temporal -n faary`；反过来 `apply.sh --prune` 也不会误删它。
- **调研数值未在线上复测**：T1 的负载特征与容量模型来自 development 集群实测与推算，线上首批真实流量可能偏离（尤其模型调用的并发与 history 体积）。上线后按 Aurora 与 Temporal 的监控复核。
