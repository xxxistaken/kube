# xxx.kube

微服务的 Kubernetes 配置集中管理仓库。

集群里的所有声明式资源——命名空间、工作负载、Service、Ingress、ConfigMap、RBAC——都以纯 YAML 维护在这里，按目录组织、用 [Kustomize](https://kustomize.io/) 组合渲染。仓库只承载配置，不含应用代码、镜像构建与流水线定义。

## 目录

```
namespaces/<namespace>/    # 一个命名空间及其资源，如 Namespace、工作负载、Service、ResourceQuota
```

`namespaces/faary/` 是业务主命名空间，名字取自品牌 `faary`：业务应用及其资源都归属这里。`namespaces/development/` 是给开发者本地环境用的便捷工程——承载本地开发/调试所需的共享依赖（当前为 PostgreSQL、Valkey 与 Temporal；Temporal 以 Helm release 管理，见下文），只在本机或本地集群应用，**不部署到任何生产环境**，也不属于业务负载。

## 应用

每个目录自成一份 Kustomization，可独立渲染、diff 与 apply：

```bash
kubectl diff -k namespaces/faary -n faary
kubectl apply -k namespaces/faary -n faary
```

`-n` 必须给出：清单里不写 `metadata.namespace`（见下节约定），归属由应用方决定；漏掉它，单元里新增的工作负载会落进 kubectl 的默认命名空间。仅本地开发用的 `development` 单元里的 PostgreSQL 与 Valkey 都需要同命名空间中预先存在的 Secret `secrets`（键分别为 `dbPassword` 与 `vkPassword`），它不由本仓库创建或回收；Valkey 通过 `valkey:6379` 的 ClusterIP 在集群内提供并要求密码认证。

渲染出的每个资源都带 `managed-by: <ns>` 标签，值等于所在目录的命名空间名，因此可以按标签找出“已从仓库删除、但集群里还在”的对象：

```bash
kubectl apply -k namespaces/faary -n faary            # 只 apply，不删除任何对象
./namespaces/faary/apply.sh --list-prune              # 只列出候选，不删除
```

按目录批量同步时，用各单元自带的脚本：

```bash
for d in namespaces/*/; do
  "$d/apply.sh" --yes
done
```

这条循环会把 `development` 一并应用，因此只适用于开发者本地集群；生产环境只应用业务单元（当前为 `namespaces/faary/`），绝不能包含 `development`。它只覆盖 kustomize 清单：`development` 里由 Helm 管理的 Temporal 不在其中，见下文。

**`apply.sh` 不会删除任何对象。** 历史上脚本带 `kubectl apply --prune`，会把“配置里已经没有、但集群里仍带 `managed-by=<ns>` 标签”的对象直接删掉——对线上资源和手工创建的资源都过于激进，现已移除；直接透传 `--prune` / `--prune-allowlist` 会被脚本拒绝。

需要确认哪些对象已经不在配置里时，用 `--list-prune`：按 `managed-by=<ns>` 标签、且类型限于脚本里的 `prune_allowlist`，列出“集群里有、本次渲染结果里没有”的对象，**只列出、不修改**。删不删、删哪个由人确认后手工 `kubectl delete`。

标签值带命名空间名不只是可读性：`Namespace` 这类集群级对象是按选择器**全局**列举的，把值写死成别的命名空间（或所有目录共用一个值），应用 A 目录时可能匹配到 B 命名空间的 Namespace 对象并把它删掉——连同其下全部资源。

`prune_allowlist` 里含 `core/v1/Namespace`：如果 Namespace 对象从单元里被删掉，`--list-prune` 会把它报成候选。注意删除 Namespace 会级联清掉其中所有资源，所以看到这类候选要格外确认。整个目录被删除后，该单元的 `apply.sh` 也随之消失，`--list-prune` 不会再为它执行；下线一个单元要按同一标签选择器显式删除命名空间（如 `kubectl delete namespace -l managed-by=<ns>`）。

### `development` 里的 Temporal（Helm）

`development` 里还跑一个 Temporal 工作流引擎，用于本地开发。它是本仓库“只用声明式 YAML、只用 kubectl 自带 Kustomize”的**唯一有意例外**：以 Helm release `temporal` 部署（chart `temporal` 1.8.0，appVersion 1.32.2），持久化复用同命名空间的 PostgreSQL（库 `temporal` / `temporal_visibility`，密码取 `secrets/dbPassword`）。它不在 `kustomization.yaml` 里，`apply.sh` 不创建也不回收它，生命周期由 Helm 负责；配置固定在 [`namespaces/development/temporal-values.yaml`](namespaces/development/temporal-values.yaml)，理由与取舍见 [note](.agents/notes/implemented/feature/2026-11-24-add-development-temporal.md)。

```bash
# 前提：development 里已有 secrets（dbPassword）与 postgres，由 apply.sh 创建
./namespaces/development/apply.sh --yes
helm upgrade --install temporal temporal \
  --repo https://go.temporal.io/helm-charts --version 1.8.0 \
  -n development -f namespaces/development/temporal-values.yaml
```

集群内按服务名访问：`temporal-frontend:7233`（gRPC）与 `temporal-web:8080`（UI）。本机（OrbStack）能直接解析 `*.svc.cluster.local`，浏览器打开 `http://temporal-web.development.svc.cluster.local:8080` 即可，不需要 port-forward；不在集群网络内的机器再退回 `kubectl -n development port-forward svc/temporal-web 8080:8080`。卸载用 `helm uninstall temporal -n development`：这些对象不带 `managed-by` 标签，`apply.sh` 既不管理也不删除它们。

### 线上 `faary` 的 Temporal（EKS，**已安装**）

线上业务（`xxxistaken-agent`）的 Python worker 也要连 Temporal。它的 values 同样入库、同样不经 kustomize：[`namespaces/faary/temporal-values.yaml`](namespaces/faary/temporal-values.yaml)，chart `temporal` 1.8.0（appVersion 1.32.2），T1 规格（50 并发用户 × 1 条/分 × 单轮 20s）。**内部测试阶段全部 1 副本**（frontend / history / matching / worker / web），PDB `maxUnavailable: 1` 已配好、扩副本后生效；对外测试前按 note 扩回 3 / 3 / 2，扩容只改 `replicas`、不重建已有 Pod。**2026-11-30 已按这份 values 安装**：release `temporal`（revision 1，chart 1.8.0 / appVersion 1.32.2），6 个 Pod 全部 Running，`temporal operator cluster health` 为 `SERVING`，namespace `default` 保留期 72h。Aurora 集群 writer endpoint 已直接写进 values，库密码取同命名空间 Secret `secrets`。

线上环境的事实（用户提供，依据与验收记录见 [note](.agents/notes/implemented/feature/2026-11-29-add-faary-temporal.md)）：

- **集群**：AWS EKS，region `us-east-1`（口述常写作 `us-east1`，不是合法的 AWS region 名）。
- **数据库**：Aurora Serverless v2 PostgreSQL，端口 5432，不挂 RDS Proxy。库 `temporal`（default store）与 `temporal_visibility`（visibility store）都已存在，且**必须是两个库**——两库的 schema 版本号不同，共用一个库会互相覆盖 `schema_version` 行，升级时校验失败。业务库则按服务拆成 `agent_worker` / `faary_account` / `faary_message` / `faary_tools`（Temporal 都不碰；2026-11-30 之前的单一应用库 `faary` 已不再被任何清单引用）。用户当前 min/max ACU = 1/8，建议调到 **2/8**（连接数上来、scanner 跑起来时 1 ACU 内存很紧）。
- **连接信息**：Aurora 的**集群 writer endpoint** `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com:5432` 已直接写进 [`namespaces/faary/temporal-values.yaml`](namespaces/faary/temporal-values.yaml) 的两个 `connectAddr`（按用户要求明文入库，取代此前“endpoint 不入仓库”的做法）。注意不要用实例 endpoint（`prod-1-instance-1.…`）：它固定在单台实例上，故障切换后可能变成 reader，写入会失败；集群 writer endpoint 会跟随切换。`faary` 命名空间 Secret `secrets` 的数据库键（`rdsTemporalPassword`，以及按服务拆开的 `rdsAgentWorker*` 与 `rdsFaary*Uri`）见下文「`faary` 的 Secret `secrets` 与业务容器」一节。
- **Temporal 侧**：namespace `default`（Python worker 硬编码）、保留期 72h、`numHistoryShards: 512`（装完不可改）、frontend **不开 TLS**（worker 侧 `Client.connect` 不带 TLS；内部通信可以另行开启）、不需要 PVC（数据全在 Aurora）。
- **Secret 注意**：`secrets` 里的值不能带结尾换行（`echo ... | base64` 会带上），否则 Temporal 会报 `password authentication failed`；用 `printf` / `kubectl create secret --from-literal` 写入。
- **网络**：节点在 `eks-private-*` 私有子网（1b/1c/1d/1f），**没有公网 IP**，出网经单个 NAT Gateway（AZ 1b）；Aurora 安全组放行节点 SG 与 `172.31.100.0/22` 到 5432。以后面向公众的服务走 Auto Mode 的 ALB（public 子网已打 `role/elb` 标签），节点不接收公网入站。详见 [生产网络 note](.agents/notes/implemented/architecture/2026-11-30-production-network-private-nodes.md)。
- **访问**：前端 `temporal-frontend.faary.svc.cluster.local:7233`（gRPC），UI 走同 release 的 `temporal-web`（ClusterIP）。UI 的对外域名是 `temporal.faary.ai`，由下面的 `cloudflare` 单元与 Cloudflare Access 提供入口。

安装/升级（chart 版本与 values 都要固定；writer endpoint 已在 values 里，不需要再传 `--set`）：

```bash
helm upgrade --install temporal temporal \
  --repo https://go.temporal.io/helm-charts --version 1.8.0 \
  -n faary -f namespaces/faary/temporal-values.yaml
```

chart 的 schema Job 是 `pre-install` hook，会先建表再起 server；等 Job `Completed` 后 server Pod 才会就绪。卸载用 `helm uninstall temporal -n faary`：这些对象不带 `managed-by` 标签，`apply.sh` 既不管理也不删除它们。

### `faary` 的 Secret `secrets` 与业务容器

`faary` 命名空间的凭据都来自同命名空间里**由人在集群侧维护**的 Secret `secrets`：数据库凭据（Temporal 的 `rdsTemporalPassword`，以及按服务拆开的 `rdsAgentWorker*` 与 `rdsFaary*Uri` 五个键，见下表）、业务 worker 调模型用的 OpenAI 兼容 API（`ai*` 键）、三个 gRPC 认证 token（`grpcTokenFaary*`）、`account` 的验证码哈希密钥（`faaryAccountCodeHashKey`），以及第三方集成渠道的 16 个键（`sendBlue*` / `whatsApp*` / `tiktok*` / `instagram*`）。它不经 kustomize，不由 `apply.sh` 创建或回收，也不在 `prune_allowlist` 里。业务 worker 的 Deployment 就在本目录（见下一节「`faary` 的业务 worker」），按本节约定用 `secretKeyRef` 引用这些键；本仓库不保存任何键的值。目前已知的键共 29 个，先列数据库、模型接入、gRPC token 与哈希密钥，第三方集成见本节后半。

| 键 | 内容 | 使用方 |
| --- | --- | --- |
| `rdsTemporalPassword` | PostgreSQL 用户 `temporal` 的密码（对 `temporal` / `temporal_visibility` 两库有全部权限） | Temporal server |
| `rdsAgentWorkerPassword` | 用户 `agent_worker` 的密码（库 `agent_worker`） | `agent-worker-activities` 的 `DB_PASSWORD` |
| `rdsAgentWorkerUri` | 完整连接串 `postgres://agent_worker:<password>@<writer-endpoint>:5432/agent_worker`（含账号密码，可能带 `sslmode` 等查询参数） | `agent-worker-activities` 的 init 迁移 |
| `rdsFaaryAccountUri` | 完整连接串，用户与库都是 `faary_account` | `account`（init 迁移与主容器） |
| `rdsFaaryMessageUri` | 完整连接串，用户与库都是 `faary_message` | `message`（init 迁移与主容器） |
| `rdsFaaryToolsUri` | 完整连接串，用户与库都是 `faary_tools` | `tools`（init 迁移与主容器） |
| `aiBase` | OpenAI 兼容 API 的 base URL（原样传给 OpenAI SDK 的 `base_url`，按 provider 文档写全，通常含 `/v1` 版本段） | 业务 worker `dispatcher` |
| `aiKey` | 上述 API 的密钥 | 业务 worker `dispatcher` |
| `aiModel` | 要使用的模型名 | 业务 worker `dispatcher` |
| `grpcTokenFaaryAccount` | `account` 服务端校验入站 gRPC 的 token；调用方用同一个值 | `account` 的 `GRPC_AUTH_TOKEN`、`message` 的 `GRPC_CLIENT_TOKEN` |
| `grpcTokenFaaryMessage` | `message` 服务端校验入站 gRPC 的 token；调用方用同一个值 | `message` 的 `GRPC_AUTH_TOKEN`、`agent-worker-activities` / `agent-bridge` 的 `MESSAGE_SERVICE_TOKEN` |
| `grpcTokenFaaryTools` | `tools` 服务端校验入站 gRPC 的 token；调用方用同一个值 | `tools` 的 `GRPC_AUTH_TOKEN`、`agent-worker-activities` 的 `TOOLS_SERVICE_TOKEN` |
| `faaryAccountCodeHashKey` | `account` 计算验证码等凭据哈希用的密钥（`APP_ENV=production` 下必填） | `account` 的 `CODE_HASH_KEY` |

每个服务连自己的库时**直接用对应服务的 URI 键**，不用再拿 host + 密码拼（以 `account` 为例）：

```yaml
env:
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: secrets
        key: rdsFaaryAccountUri   # message → rdsFaaryMessageUri，tools → rdsFaaryToolsUri
```

`agent-worker-activities` 的应用侧仍读拆开的 `DB_*` 变量，因此 `DB_HOST` 写成明文 writer endpoint、`DB_USER` / `DB_NAME` 为 `agent_worker`、`DB_PASSWORD` 取自 `rdsAgentWorkerPassword`，init 迁移用 `rdsAgentWorkerUri`（见下一节）。

环境变量名由应用决定（示例为 `DATABASE_URL`），这里只约定键名。注意：

- **必须是集群 writer endpoint**（`prod-1.cluster-…`），不是实例 endpoint `prod-1-instance-1.…`：故障切换后实例 endpoint 会变成 reader，写入失败。与 Temporal 的两个 `connectAddr` 同一规则。
- 密码含 `@` / `:` / `/` / `#` / `?` 等字符时要百分号编码，否则驱动会在错误的字符处截断 URI。
- `rdsAgentWorkerUri` 内嵌的密码与 `rdsAgentWorkerPassword` 是同一密码的两种表示，轮换时必须一起更新；四个业务 URI 各自独立轮换。
- Secret 的值不能带结尾换行（`echo | base64` 会带上），用 `printf` / `--from-literal` 写入。
- 环境变量不会热更新：改 Secret 之后要重启（或滚动更新）使用它的工作负载。
- 四个 URI 都含明文凭据，**不要**复制进仓库、文档、日志或 Issue；本仓库只记录键名与形状。
- 每个服务一个库、一个登录用户：三个 Go 服务的迁移不再共用 `schema_migrations`，权限与轮换也互相独立。

业务 worker 的模型接入走同一 Secret 的三个 `ai*` 键，注入 worker 读取的 `AI_BASE` / `AI_KEY` / `AI_MODEL`：

```yaml
env:
  - name: AI_BASE
    valueFrom:
      secretKeyRef:
        name: secrets
        key: aiBase
  - name: AI_KEY
    valueFrom:
      secretKeyRef:
        name: secrets
        key: aiKey
  - name: AI_MODEL
    valueFrom:
      secretKeyRef:
        name: secrets
        key: aiModel
```

- `aiBase` 原样传给 OpenAI SDK 的 `base_url`（`AsyncOpenAI(base_url=…)`）：按 provider 文档写完整的 base（通常以 `/v1` 结尾），客户端不会自动补版本段。
- `aiKey` 是明文密钥，保护级别与数据库密码相同：**不要**复制进仓库、文档、日志或 Issue。
- 三个键都通过环境变量注入，改 Secret 后要重启（或滚动更新）worker 才生效；换模型只改 `aiModel`。
- 细节与取舍见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-ai-credentials.md)。

#### gRPC 认证 token（`GRPC_AUTH_TOKEN` / `MESSAGE_SERVICE_TOKEN`）

业务服务与 worker 之间的 gRPC 认证用同一 Secret 的 3 个 `grpcTokenFaary*` 键，**按被调服务各一份**：

```yaml
env:
  - name: GRPC_AUTH_TOKEN          # message 里此变量的值即 grpcTokenFaaryMessage
    valueFrom:
      secretKeyRef:
        name: secrets
        key: grpcTokenFaaryAccount
  - name: MESSAGE_SERVICE_TOKEN    # agent-worker-activities / agent-bridge 调 message 时用
    valueFrom:
      secretKeyRef:
        name: secrets
        key: grpcTokenFaaryMessage
```

- `account` / `message` / `tools` 的主容器各注入自己的 `GRPC_AUTH_TOKEN`；`migrate` init 容器不注入（只连数据库）。
- 调用 `message-headless:50050` 的两个 worker 进程额外注入 `MESSAGE_SERVICE_TOKEN`，与 message 服务端 `GRPC_AUTH_TOKEN` 引用**同一个键** `grpcTokenFaaryMessage`，轮换时两端不会错位。
- 三个 token 各管一个服务：轮换 `grpcTokenFaaryMessage` 会同时影响 message 与其两个调用方，需一起重启三个 Deployment。
- token 是凭据：**不要**复制进清单、文档、日志或 Issue；本仓库只记录键名与形状。改 Secret 后要重启相关工作负载才生效。
- 细节与取舍见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-grpc-auth-token.md)。

#### 第三方集成凭据（SendBlue / WhatsApp / TikTok / Instagram）

2026-11-30 登记 Secret 中第三方集成相关的 16 个键（`tiktokRedirectUri` 是首批 14 个之后同日补充的；`instagramAppId` 线上早已存在，同日补登）。本仓库只登记键名与用途、**不做连通性/取值校验**；用途按键名与各平台公开 API 约定推断，以应用实际读取方式为准：

| 键 | 内容 | 是否凭据 |
| --- | --- | --- |
| `sendBlueApiKeyId` | SendBlue 的 API key ID，与下面的 secret 成对 | 否（标识） |
| `sendBlueApiKeySecret` | SendBlue 的 API key secret，调其 HTTP API 用 | 是 |
| `sendBlueFromNumber` | 发信用的 SendBlue 号码，E.164 格式 | 否 |
| `sendBlueSigningSecret` | SendBlue webhook 的签名密钥，校验回调来源 | 是 |
| `whatsAppToken` | WhatsApp Cloud API 的访问 token，调 Graph API 用 | 是 |
| `whatsAppPhoneNumberId` | WhatsApp Cloud API 的 phone number ID，发消息的路径参数 | 否 |
| `whatsAppAppSecret` | Meta App Secret，校验 webhook 的 `X-Hub-Signature-256` | 是 |
| `whatsAppVerifyToken` | webhook 回调 URL 验证 token，与 `hub.verify_token` 比对 | 是 |
| `tiktokClientKey` | TikTok 开放平台的 client key | 否（标识） |
| `tiktokClientSecret` | TikTok 开放平台的 client secret | 是 |
| `tiktokCredentialEncryptionKey` | 加密存储 TikTok 用户凭据（refresh token 等）用的密钥 | 是 |
| `tiktokRedirectUri` | TikTok OAuth 回调地址，必须与开发者后台登记的完全一致 | 否 |
| `instagramAppId` | Meta App ID（Instagram 登录/嵌入用的 App），与 App Secret 成对 | 否（标识） |
| `instagramAppSecret` | Meta/Instagram App Secret，校验 webhook 签名 | 是 |
| `instagramConfigId` | Instagram 登录/嵌入的配置 ID（OAuth `config_id`） | 否 |
| `instagramRedirectUri` | OAuth 回调地址，必须与平台后台登记的完全一致 | 否 |

- **键名是 `instagram*`**：`instagramAppSecret` / `instagramConfigId` / `instagramRedirectUri` 线上最初录入时少打了一个 `a`（`instgram*`），2026-11-30 已在 Secret 里修正；`instagramAppId` 拼写一直正确。代码与清单按 `instagram*` 读取；旧文档或旧日志里的 `instgram*` 只是历史残留，不要照抄。
- 同一平台的键一起轮换、一起核对。`whatsAppToken`、`whatsAppAppSecret`、`whatsAppVerifyToken`、`instagramAppSecret`、`sendBlueSigningSecret` 以及 `whatsAppPhoneNumberId` / `instagramAppId` / `instagramConfigId` / `instagramRedirectUri` / `tiktokRedirectUri` 都必须与平台后台登记的完全一致（两个回调地址差一个斜杠或大小写也会被拒），否则回调验证或签名校验失败、消息进不来。
- 2026-11-30 新增的 `account` / `message` / `tools` 三个服务开始用 `secretKeyRef` 引用这些键（见下一节）；其余清单仍不引用。不要把值复制进清单。
- 这些值同样只在 Secret 里：能读 Secret、或能 `kubectl exec` 进挂了它的 Pod 的人就能拿到；仓库、文档、日志、Issue 都不得出现值。
- 未做校验，拼错号码、token 过期、密钥不一致只在运行时暴露（401/403、签名失败）；排查先核对 Secret 与平台后台，不要打印值。改 Secret 后要重启消费它的工作负载才生效（环境变量不热更新）。
- 完整键表、键名变化与取舍见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-third-party-integration-credentials.md)。

### `faary` 的三个业务服务（account / message / tools）

2026-11-30 新增三个业务服务，每个一个 Deployment（`replicas: 1`，内部测试阶段）+ 一个 ClusterIP Service，清单分别为 [`account.yaml`](namespaces/faary/account.yaml) / [`message.yaml`](namespaces/faary/message.yaml) / [`tools.yaml`](namespaces/faary/tools.yaml)：

| 服务 | 镜像 | Service 端口 |
| --- | --- | --- |
| `account` | `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/account:0.0.2` | `http` `8000`、`grpc` `50050` |
| `message` | `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/message:0.0.1` | 同上 |
| `tools` | `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/tools:0.0.1` | 同上 |

- **入口**：三个镜像都自带 ENTRYPOINT（`account-server` / `message-server` / `tools-server`），主容器不覆盖 `command`。Service 直接暴露容器监听的两个端口：`http` `8000`（`HTTP_ADDR=:8000`）与 `grpc` `50050`（`GRPC_ADDR=:50050`）。`agent-bridge` / `agent-worker-activities` 的 `MESSAGE_SERVICE` 自 2026-12-01 起改指 headless 的 `message-headless:50050`，这三个常规 Service 保留给 Cloudflare 入口与 `message` 调 `account` 等调用方。
- **init 迁移**：三个 Pod 都有 `migrate` init 容器，**用各自的应用镜像**，`command` 覆盖镜像 ENTRYPOINT：`/usr/local/bin/migrate -direction up`（迁移目录用镜像内 `MIGRATIONS_DIR=/app/migrations`）；init 只注入 `DATABASE_URL`（各自服务的 URI 键：`rdsFaaryAccountUri` / `rdsFaaryMessageUri` / `rdsFaaryToolsUri`）。
- **公共环境变量**（三个服务都注入）：`DATABASE_URL`（分别 `rdsFaaryAccountUri` / `rdsFaaryMessageUri` / `rdsFaaryToolsUri`）、`HTTP_ADDR=:8000`、`GRPC_ADDR=:50050`、`APP_ENV=production`，以及 SendBlue 的 `SENDBLUE_API_KEY_ID` / `SENDBLUE_API_SECRET_KEY` / `SENDBLUE_FROM_NUMBER` / `SENDBLUE_SIGNING_SECRET`、WhatsApp 的 `WHATSAPP_TOKEN` / `WHATSAPP_PHONE_NUMBER_ID` / `WHATSAPP_APP_SECRET` / `WHATSAPP_VERIFY_TOKEN`（均 `secretKeyRef`，键名见上一节）。
- **`tools` 额外的 8 项**：`TIKTOK_CLIENT_KEY` / `TIKTOK_CLIENT_SECRET` / `TIKTOK_REDIRECT_URI` / `CREDENTIAL_ENCRYPTION_KEY`、`INSTAGRAM_APP_ID` / `INSTAGRAM_APP_SECRET` / `INSTAGRAM_REDIRECT_URI` / `INSTAGRAM_CONFIG_ID`，分别引用 `secrets/tiktokClientKey` / `tiktokClientSecret` / `tiktokRedirectUri` / `tiktokCredentialEncryptionKey` / `instagramAppId` / `instagramAppSecret` / `instagramRedirectUri` / `instagramConfigId`。
- **gRPC 认证**：主容器注入 `GRPC_AUTH_TOKEN`，分别引用 `secrets/grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools`（init 迁移容器不注入）；调用 message 的 `agent-worker-activities` / `agent-bridge` 用 `MESSAGE_SERVICE_TOKEN` 引用同一个 `grpcTokenFaaryMessage` 键，调用 tools 的 `agent-worker-activities` 用 `TOOLS_SERVICE_TOKEN` 引用同一个 `grpcTokenFaaryTools` 键；`message` 调 account 时用 `GRPC_CLIENT_TOKEN` 引用 `grpcTokenFaaryAccount`（account 服务端校验的就是这个键）。见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-grpc-auth-token.md)。
- **`account` 额外的 `CODE_HASH_KEY`**：引用 `secrets/faaryAccountCodeHashKey`（production 必填的哈希密钥；init 迁移容器不注入）。
- **`message` 调 account**：`ACCOUNT_GRPC_ADDR=account:50050`（固定值，同命名空间服务名 + 显式端口）与 `GRPC_CLIENT_TOKEN` ← `secrets/grpcTokenFaaryAccount`。
- **`message` 的 `WEBSITE_URL`**：固定值 `https://faary.ai`（production 必填；2026-12-01 由占位域名 `https://example.com` 改为品牌正式域名）。
- **探针**：三个服务都提供 `GET /healthz` 与 `GET /readyz`，主容器配 liveness / readiness 探针（`http` 端口，`/readyz` 会查库）。
- **NetworkPolicy**：[`services-networkpolicy.yaml`](namespaces/faary/services-networkpolicy.yaml) 选中这三个 Pod，只放行 `cloudflare` 命名空间到 `8000`、同命名空间 `faary` 到 `8000` / `50050`；其他入站默认拒绝。与 `temporal-web-networkpolicy.yaml` 同款前提：VPC CNI 开启 network policy 后才生效，节点流量（kubelet 探针、port-forward）不受影响。
- **headless Service**：三个服务各另有一个 headless Service（`account-headless` / `message-headless` / `tools-headless`，同一份清单 [`headless-services.yaml`](namespaces/faary/headless-services.yaml)，`clusterIP: None`），DNS 直接返回每个 Ready Pod 的地址，供 gRPC 客户端做客户端负载均衡（客户端要配负载策略，例如 gRPC-go 的 `round_robin`；默认 `pick_first` 仍只连一个 Pod）；常规 ClusterIP Service 的名称与端口不变（Cloudflare 入口与 `message` 的 `ACCOUNT_GRPC_ADDR=account:50050` 仍用它），`agent-worker-activities` / `agent-bridge` 的 `MESSAGE_SERVICE` 已改为 `message-headless:50050`。细节见 [note](.agents/notes/implemented/architecture/2026-12-01-add-faary-headless-services.md)。
- **apply 前先看 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-account-message-tools-services.md) 的「已知限制」**：`APP_ENV=production` 的应用必填变量已全部注入（2026-11-30：三个服务的 `GRPC_AUTH_TOKEN`、`account` 的 `CODE_HASH_KEY`、`message` 的 `GRPC_CLIENT_TOKEN` 与 `WEBSITE_URL`），但 `account` 仍没有 production SMS adapter（`SMS_STUB_ENABLED=false` 会走硬错误），预计仍起不来，需要应用侧解决。三个服务现在各用独立库（`faary_account` / `faary_message` / `faary_tools`），不再共用 `schema_migrations`。

### `faary` 的业务 worker（agent-worker 四件套）

业务负载是 `xxxistaken-agent`（AI agent 运行时）的四个进程：同一镜像、不同入口的 Temporal worker 与消息接入。清单都在本目录，统一用 ServiceAccount `agent-worker`（集群侧维护，不在清单里）：

| Deployment | `command` | 作用 | 专属环境变量 |
| --- | --- | --- | --- |
| `agent-worker-activities` | `activities` | `activities` 任务队列（misc / user / database / storage / subtask activity） | `DB_HOST` / `DB_USER` / `DB_PASSWORD` / `DB_NAME`、`MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN`、`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` |
| `agent-worker-dispatcher` | `dispatcher` | `dispatcher` 任务队列（`DispatcherWorkflow` + 模型调用） | `AI_BASE` / `AI_KEY` / `AI_MODEL` |
| `agent-worker-sub-task-demo` | `sub-task-demo` | `sub_task_demo` 任务队列（`SubTaskDemo`） | 无 |
| `agent-bridge` | `bridge` | 消息接入：claim 消息、调用 activities 写 dispatch 历史、以 signal-with-start 启动 workflow | `MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN` |

- **镜像**：`783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker:0.0.4`（2026-11-30 由 0.0.1 升到 0.0.2，2026-12-01 依次升到 0.0.3、0.0.4），由 `xxxistaken-agent` 的 `worker.dockerfile` 构建，**有意不设 ENTRYPOINT**；因此每个 Deployment 用 `command` 指定入口（不要改成 `args`）。
- **副本**：全部 `replicas: 1`（内部测试阶段），扩容只改这一行。
- **公共环境变量**：`TEMPORAL_SERVICE=temporal-frontend:7233`、`S3_BUCKET=agent-backup-783037964060-us-east-1-an`。
- **init 迁移（仅 activities）**：只有 `agent-worker-activities` 直接连数据库（database activity 都注册在它上面），另外三个进程不落库，因此只有它的 Pod 有 init 容器 `migrate`：镜像 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker-migration:0.0.1`（golang-migrate v4.20.1，ENTRYPOINT 为 `migrate -path /migrations`），args 是 `-database $(RDS_AGENT_WORKER_URI) up`，URI 取自 `secrets/rdsAgentWorkerUri`（用户与库都是 `agent_worker`）。activities 扩到多副本时并发启动由 PostgreSQL advisory lock 串行，迁移已是最新时是 no-op。
- **数据库参数（仅 activities）**：`DB_USER=agent_worker`、`DB_NAME=agent_worker`、`DB_PASSWORD` 取自 `secrets/rdsAgentWorkerPassword`；`DB_HOST` 直接用明文 writer endpoint `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com`（Secret 已没有单独的 host 键）。init 迁移用的 URI 是 `rdsAgentWorkerUri`。**`DB_SSL_MODE` 已于 2026-12-01 从主容器移除**（原值 `disable`），SSL 行为回到应用侧默认；init 迁移的 URI 自带 `sslmode` 查询参数，与本变量无关。
- **无 Service / Ingress / 探针**：四个进程都只做出站连接（Temporal、Aurora、S3、消息服务），镜像也没有 HTTP 健康端口。
- **拉取权限**：ECR 是私有仓库，靠节点角色（EKS Auto Mode）拉取，清单里没有 `imagePullSecrets`。重新 push 同一 tag 后 `IfNotPresent` 不会重拉，需要 `kubectl -n faary rollout restart deploy/<name>`。
- **`TOOLS_SERVICE=tools-headless:50050`**：2026-12-01 起随 `TOOLS_SERVICE_TOKEN`（`secrets/grpcTokenFaaryTools`，与 tools 服务端 `GRPC_AUTH_TOKEN` 同键）一起注入 `agent-worker-activities`，指向 tools 的 headless Service，形状与下面的 `MESSAGE_SERVICE` 一致。
- **`MESSAGE_SERVICE=message-headless:50050`**：2026-12-01 起指向 message 的 headless Service（DNS 返回每个 Ready 的 message Pod，而不是 kube-proxy 的虚拟 IP），仍是「同命名空间服务名 + 显式端口」形式，只在 `faary` 命名空间内解析；消息服务在别的命名空间时要改成 FQDN（`<svc>.<ns>.svc.cluster.local:50050`）。引用它的 `agent-bridge` 与 `agent-worker-activities` 两个 Deployment 都显式带端口，并各带一个 `MESSAGE_SERVICE_TOKEN`（`secrets/grpcTokenFaaryMessage`，与 message 服务端 `GRPC_AUTH_TOKEN` 同键）。要让请求真的摊到多个 message Pod，应用侧还要配 gRPC 的 `round_robin`（默认 `pick_first` 仍只连一个 Pod）。

应用与排障（**线上单元，只由人确认后执行**）：

```bash
kubectl diff -k namespaces/faary -n faary                          # 只读
./namespaces/faary/apply.sh                                        # 预演 → 确认 → apply
kubectl -n faary get pods -l app.kubernetes.io/part-of=agent-worker
kubectl -n faary logs deploy/agent-worker-activities -c migrate    # 迁移日志
kubectl -n faary logs deploy/agent-worker-activities -c activities
```

细节、把迁移只挂在 activities 的 init 容器上的理由与备选方案见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-agent-worker-deployments.md)。

### `cloudflare` 单元：Temporal UI 的对外入口（Cloudflare Tunnel）

`namespaces/cloudflare/` 是独立单元（`managed-by: cloudflare`、独立 `apply.sh`），只放 Cloudflare Tunnel 的 connector：`cloudflared` Deployment 2 副本（ServiceAccount 不挂 token、PDB `minAvailable: 1`、尽量跨 AZ），出站连到 Cloudflare 边缘，把 `https://temporal.faary.ai` 转发到 `temporal-web.faary.svc.cluster.local:8080`。集群侧不需要 Ingress Controller、不需要公网 IP、不开入站安全组；TLS 与登录（Cloudflare Access）都在 Cloudflare。2026-11-30 已部署并验证：2 个 connector Running、tunnel 注册 4 条 QUIC 连接，`temporal.faary.ai` 经 Access 一次性验证码登录后能正常打开 UI。

- **token**：本单元引用同命名空间 Secret **`secrets`** 的 **`cfTunnelToken`** 键（Kubernetes 的 Secret 名只能是 DNS-1123 小写形式，所以 token 放在 key 里；`cloudflare/secrets` 与 `faary/secrets` 是两个命名空间里各自独立的 Secret）。它由人在集群侧创建，不由本单元创建或回收，也不在 `prune_allowlist` 里（`--list-prune` 不会报告它）：

  ```bash
  kubectl create namespace cloudflare   # 或先跑 ./namespaces/cloudflare/apply.sh
  kubectl -n cloudflare create secret generic secrets --from-literal=cfTunnelToken='<tunnel token>'
  ```

- **Cloudflare 侧**（控制台，以后可换 Terraform）：Zero Trust → Networks → Tunnels 建 tunnel → Public Hostname `temporal.faary.ai` → `HTTP http://temporal-web.faary.svc.cluster.local:8080` → Access 建 Self-hosted 应用 + Allow 策略（2~5 个开发者邮箱）+ 登录方式启用 One-time PIN。
- **访问链**：浏览器 → Cloudflare（Access 登录）→ cloudflared（出站隧道）→ ClusterIP。`temporal-web` 自身不配 auth、不开 `web.ingress`；`faary` 里的 [NetworkPolicy](namespaces/faary/temporal-web-networkpolicy.yaml) 只允许 `cloudflare` 命名空间访问 8080 端口。
- **代价/前提**：`faary.ai` 的 zone 必须已托管在 Cloudflare；节点要能出网（NAT Gateway，TCP/UDP 7844、TCP 443 回退）；流量在 Cloudflare 边缘解密，UI 里的 workflow history（含会话内容）会经过第三方；Cloudflare 故障时 UI 不可达。

细节、验证记录与取舍见 [note](.agents/notes/implemented/feature/2026-11-29-add-cloudflare-tunnel.md)。

### 每个命名空间自带的 `apply.sh`

`namespaces/<ns>/apply.sh` 把上面那条命令固化下来：只 apply、不删除，并把“先预演、再确认”设为默认：

```bash
./namespaces/faary/apply.sh                # server dry-run 预演 → 确认 → apply
./namespaces/faary/apply.sh --dry-run      # 只预演
./namespaces/faary/apply.sh --list-prune   # 只列出“配置里已没有”的对象，不修改
./namespaces/faary/apply.sh --yes          # 跳过确认（脚本 / CI 用）
```

命名空间名由脚本所在目录决定，不需要参数，也没有 `-n` 覆盖入口。执行前它会校验 `kustomization.yaml` 的 `managed-by` 值等于目录名，再以 `-n <ns>` 应用：否则单元里的工作负载会落到 kubectl 的默认命名空间，`--list-prune` 也会在错误的命名空间里列举对象。`--` 之后的参数原样透传给 `kubectl apply`，但 `--prune` / `--prune-allowlist` 会被拒绝。

`--list-prune` 的判定：集群里带 `managed-by=<ns>` 标签、类型属于脚本里的 `prune_allowlist`、且不出现在本次 `kubectl kustomize` 渲染结果里的对象。它只按标签匹配，不区分对象是否由 apply 创建；输出后需要人确认，再手工 `kubectl delete`。

`prune_allowlist` 只是“看哪些类型”的范围（起步为 `core/v1/Namespace`；`development` 另有 `core/v1/Service`、`apps/v1/StatefulSet`，`faary` 另有 `networking.k8s.io/v1/NetworkPolicy` 与 `apps/v1/Deployment`，`cloudflare` 另有 `core/v1/ServiceAccount`、`apps/v1/Deployment`、`policy/v1/PodDisruptionBudget`）。漏列只会少报候选；新增资源类型时记得补一行。

## 应用边界（非 `development` 不自动 apply）

**只有 `development` 单元可以在自动流程 / 无人值守的情况下 apply。** 涉及任何非 `development` 命名空间（当前 `faary`、`cloudflare`）的对象都不得自动 apply：

- 它们依赖线上环境与集群外的东西（Aurora、两个命名空间各自的 Secret `secrets`、Cloudflare tunnel、域名与证书），依赖没就绪时 apply 只会把半成品写进线上；
- agent / CI / 脚本都不执行 `kubectl apply -k namespaces/<ns>` 或 `apply.sh --yes`，只由人在明确要求后确认执行；`faary` 与 `cloudflare` 的 `apply.sh` 运行时会打印这条提示；
- 只读校验不受限制：`kubectl diff -k`、`apply.sh --dry-run`、`apply.sh --list-prune`、`helm template` 可以随时跑；
- `faary` 的 Temporal 由 Helm 管理，`helm upgrade --install` 同属线上操作，按同一规则只给命令、等人工执行。

`development` 例外是因为它的依赖（PostgreSQL、Valkey、Temporal）全在同一单元内，不依赖任何线上环境。决策记录：[note](.agents/notes/implemented/process/2026-11-29-no-auto-apply-non-development.md)。

## 约定

- 只用声明式 YAML，`apiVersion` / `kind` 显式书写，缩进 2 空格。
- 上述约定的唯一例外是 Temporal：`development` 与 `faary` 各有一份入库的 Helm values（两份都已安装：`development` 是本地集群，`faary` 是线上），由 Helm release `temporal` 管理，不进 `kustomization.yaml`，`apply.sh` 既不创建也不删除它们；新增类似例外要单独决策并写 note。
- 目录名与其中对象的 `metadata.name` 一致，统一 kebab-case。
- 一个目录 = 一个可独立 apply 的单元，目录内用 `kustomization.yaml` 的 `resources` 显式列出资源，不依赖隐式加载。
- 命名空间级对象不写 `metadata.namespace`，由应用方（`-n`、overlay 或 CD 控制器）决定。
- 每个 `kustomization.yaml`——当前是 `namespaces/<ns>/`，将来的顶层目录同样——都带 `labels` 转换器注入 `managed-by: <ns>`（`includeSelectors: false`），值等于该目录的命名空间名；目录内**所有**资源，包括日后新增的 YAML，自动带上该标签。这是该标签的唯一来源：不要在单个 YAML 里重复手写，也不要写成别的值。
- 目录名、对象名、`managed-by` 值三者一致。值写错成别的命名空间，`--list-prune` 就匹配不到这些对象，候选列表会为空。
- 一个目录里的资源只属于该命名空间，不跨目录放置：标签表达的是“由哪个命名空间单元管理”，放错目录的对象带错标签，`--list-prune` 同样看不见它。
- 每个 `namespaces/<ns>/` 自带 `apply.sh`：命名空间名取自目录名，`prune_allowlist` 声明 `--list-prune` 检查的类型；新增类型时只改对应单元的脚本。
- `development` 是开发者本地环境的便捷工程，只在开发者本机/本地集群应用；生产环境只应用业务单元（`faary`），任何自动化流程都不应把 `development` 纳入生产发布。
- 非命名空间目录（如将来的 `cluster/`，存放 ClusterRole 等）没有对应的命名空间名可用，取值需届时单独决定并写 note，脚本也要另写。
- 只依赖 `kubectl` 自带的 Kustomize（v1.27+），不引入额外渲染工具。

## 新增一个命名空间

复制 `namespaces/faary/`，把目录名、`namespace.yaml` 的 `metadata.name` 与 `app.kubernetes.io/name`、以及 `kustomization.yaml` 里的 `managed-by` 值，全部改成新命名空间名。四处漏改一处，标签与候选范围就会落错位。目录里的 `apply.sh` 不用改——命名空间名取自目录名，要改的只是它那份 `prune_allowlist`：按新单元实际会创建的类型补足。

## 变更与决策

结构性决策、被否决的方案记录在 [`.agents/notes/`](.agents/notes/README.md)：实现前写 `proposed/`，落地后转 `implemented/`。改动行为、布局、流程或配置格式时，同一变更内必须附带对应 note。
