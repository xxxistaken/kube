# xxx.kube

微服务的 Kubernetes 配置集中管理仓库。

集群里的所有声明式资源——命名空间、工作负载、Service、Ingress、ConfigMap、RBAC——都以纯 YAML 维护在这里，按目录组织、用 [Kustomize](https://kustomize.io/) 组合渲染。仓库只承载配置，不含应用代码、镜像构建与流水线定义。

镜像与版本 pin 的当前值与更新历史见 [IMAGE_TAG_HISTORY.md](IMAGE_TAG_HISTORY.md)；Secret 的键名、含义与维护归属见 [SECRETS.md](SECRETS.md)。

## 目录

```
namespaces/<namespace>/    # 一个命名空间及其资源，如 Namespace、工作负载、Service、ResourceQuota
cluster/                   # 集群级对象（如默认 StorageClass），不属于任何命名空间，手动 apply
```

`namespaces/faary/` 是业务主命名空间，名字取自品牌 `faary`：业务应用及其资源都归属这里。`namespaces/development/` 是给开发者本地环境用的便捷工程——承载本地开发/调试所需的共享依赖（当前为 PostgreSQL、Valkey 与 Temporal；Temporal 以 Helm release 管理，见下文），只在本机或本地集群应用，**不部署到任何生产环境**，也不属于业务负载。`namespaces/facilities/` 是开发期工具单元：一个无密码、持久化（AOF + 1Gi PVC）的 Valkey StatefulSet `stateful-valkey`，对外仍用 Service `valkey:6379`，用来保存调试配置与临时数据；外加一个给内部开发人员改 Valkey 配置的运维站点，以及无状态文档渲染服务 `gotenberg`；它不是 `development` 单元，按下面的应用边界同样不自动 apply。另有顶层 `cluster/` 存放集群级对象（当前是 EKS 集群的默认 StorageClass），不属于任何命名空间，由人手动 apply。

## 应用

每个目录自成一份 Kustomization，可独立渲染、diff 与 apply：

```bash
kubectl diff -k namespaces/faary -n faary
kubectl apply -k namespaces/faary -n faary
```

`-n` 必须给出：清单里不写 `metadata.namespace`（见下节约定），归属由应用方决定；漏掉它，单元里新增的工作负载会落进 kubectl 的默认命名空间。仅本地开发用的 `development` 单元里的 PostgreSQL 与 Valkey 都需要同命名空间中预先存在的 Secret `secrets`（键见 [SECRETS.md](SECRETS.md)），它不由本仓库创建或回收；Valkey 通过 `valkey:6379` 的 ClusterIP 在集群内提供并要求密码认证。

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

这条循环会把 `development`、`facilities` 与 `cloudflare` 一并应用，因此只适用于开发者本地集群；生产环境只应用业务单元（当前为 `namespaces/faary/`），绝不能包含 `development`，也不要把 `facilities`（调试工具）接进生产发布流程。它只覆盖 kustomize 清单：`development` 里由 Helm 管理的 Temporal 不在其中，见下文。顶层 `cluster/` 也不在 `namespaces/*/` 循环里——它没有 `apply.sh`，由人手动 `kubectl apply -k cluster`。

**`apply.sh` 不会删除任何对象。** 历史上脚本带 `kubectl apply --prune`，会把“配置里已经没有、但集群里仍带 `managed-by=<ns>` 标签”的对象直接删掉——对线上资源和手工创建的资源都过于激进，现已移除；直接透传 `--prune` / `--prune-allowlist` 会被脚本拒绝。

需要确认哪些对象已经不在配置里时，用 `--list-prune`：按 `managed-by=<ns>` 标签、且类型限于脚本里的 `prune_allowlist`，列出“集群里有、本次渲染结果里没有”的对象，**只列出、不修改**。删不删、删哪个由人确认后手工 `kubectl delete`。

标签值带命名空间名不只是可读性：`Namespace` 这类集群级对象是按选择器**全局**列举的，把值写死成别的命名空间（或所有目录共用一个值），应用 A 目录时可能匹配到 B 命名空间的 Namespace 对象并把它删掉——连同其下全部资源。

`prune_allowlist` 里含 `core/v1/Namespace`：如果 Namespace 对象从单元里被删掉，`--list-prune` 会把它报成候选。注意删除 Namespace 会级联清掉其中所有资源，所以看到这类候选要格外确认。整个目录被删除后，该单元的 `apply.sh` 也随之消失，`--list-prune` 不会再为它执行；下线一个单元要按同一标签选择器显式删除命名空间（如 `kubectl delete namespace -l managed-by=<ns>`）。

### `development` 里的 Temporal（Helm）

`development` 里还跑一个 Temporal 工作流引擎，用于本地开发。它是本仓库“只用声明式 YAML、只用 kubectl 自带 Kustomize”的**唯一有意例外**：以 Helm release `temporal` 部署（chart `temporal` 1.8.0，appVersion 1.32.2），持久化复用同命名空间的 PostgreSQL（库 `temporal` / `temporal_visibility`，密码取 `secrets/dbPassword`）。它不在 `kustomization.yaml` 里，`apply.sh` 不创建也不回收它，生命周期由 Helm 负责；配置固定在 [`namespaces/development/temporal-values.yaml`](namespaces/development/temporal-values.yaml)，理由与取舍见 [note](.agents/notes/implemented/feature/2026-11-24-add-development-temporal.md)。

```bash
# 前提：development 里已有 Secret secrets（dbPassword，集群侧维护）与 postgres（由 apply.sh 创建）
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
- **数据库**：Aurora Serverless v2 PostgreSQL，端口 5432，不挂 RDS Proxy。库 `temporal`（default store）与 `temporal_visibility`（visibility store）都已存在，且**必须是两个库**——两库的 schema 版本号不同，共用一个库会互相覆盖 `schema_version` 行，升级时校验失败。业务库则按服务拆成 `agent_worker` / `faary_account` / `faary_message` / `faary_tools` / `faary_shortlink` / `agent_assets`（Temporal 都不碰；2026-11-30 之前的单一应用库 `faary` 已不再被任何清单引用）。用户当前 min/max ACU = 1/8，建议调到 **2/8**（连接数上来、scanner 跑起来时 1 ACU 内存很紧）。
- **连接信息**：Aurora 的**集群 writer endpoint** `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com:5432` 已直接写进 [`namespaces/faary/temporal-values.yaml`](namespaces/faary/temporal-values.yaml) 的两个 `connectAddr`（按用户要求明文入库，取代此前“endpoint 不入仓库”的做法）。注意不要用实例 endpoint（`prod-1-instance-1.…`）：它固定在单台实例上，故障切换后可能变成 reader，写入会失败；集群 writer endpoint 会跟随切换。`faary` 命名空间 Secret `secrets` 的数据库键见 [`SECRETS.md`](SECRETS.md) 与下文「`faary` 的 Secret `secrets` 与业务容器」一节。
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

`faary` 命名空间的凭据都来自同命名空间里**由人在集群侧维护**的 Secret `secrets`（52 个键：数据库 9、模型接入 4、gRPC 认证 5、`account` 哈希密钥 1、第三方集成 33）。它不经 kustomize，不由 `apply.sh` 创建或回收，也不在 `prune_allowlist` 里；本仓库不保存任何键的值。**键名、含义、消费方（哪个工作负载注入成哪个环境变量）、轮换方式与变更历史统一记在 [`SECRETS.md`](SECRETS.md)**；本节只保留清单侧的通用约定。

- **每个服务连自己的库时直接用对应的 URI 键**，不要再拿 host + 密码拼；`agent-worker-activities` 的应用侧仍读拆开的 `DB_*` 变量（`DB_HOST` 用明文 writer endpoint、`DB_PASSWORD` 取 `rdsAgentWorkerPassword`），init 迁移用 `rdsAgentWorkerUri`。逐键映射见 [`SECRETS.md`](SECRETS.md)。
- **URI 的 host 必须是集群 writer endpoint**（`prod-1.cluster-…`），不是实例 endpoint `prod-1-instance-1.…`：故障切换后实例 endpoint 会变成 reader，写入失败。与 Temporal 的两个 `connectAddr` 同一规则。
- 密码含 `@` / `:` / `/` / `#` / `?` 等字符时要百分号编码，否则驱动会在错误的字符处截断 URI。
- `rdsAgentWorkerUri` 内嵌的密码与 `rdsAgentWorkerPassword` 是同一密码的两种表示，轮换时必须一起更新；各业务 URI 各自独立轮换。
- Secret 的值不能带结尾换行（`echo | base64` 会带上），用 `printf` / `--from-literal` 写入。
- 环境变量不会热更新：改 Secret 之后要重启（或滚动更新）使用它的工作负载。
- 值不得复制进清单、文档、日志或 Issue；本仓库只记录键名与形状。

### `faary` 的三个业务服务（account / message / tools）

2026-11-30 新增三个业务服务，每个一个 Deployment（`replicas: 1`，内部测试阶段）+ 一个 ClusterIP Service，清单分别为 [`account.yaml`](namespaces/faary/account.yaml) / [`message.yaml`](namespaces/faary/message.yaml) / [`tools.yaml`](namespaces/faary/tools.yaml)：

| 服务 | Service 端口 |
| --- | --- |
| `account` | `http` `8000`、`grpc` `50050` |
| `message` | 同上 |
| `tools` | 同上 |

三个服务的镜像、当前 tag 与升级记录见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)。

- **入口**：三个镜像都自带 ENTRYPOINT（`account-server` / `message-server` / `tools-server`），主容器不覆盖 `command`。Service 直接暴露容器监听的两个端口：`http` `8000`（`HTTP_ADDR=:8000`）与 `grpc` `50050`（`GRPC_ADDR=:50050`）。`agent-bridge` / `agent-worker-activities` 的 `MESSAGE_SERVICE` 自 2026-12-01 起改指 headless 的 `message-headless:50050`，这三个常规 Service 保留给 Cloudflare 入口等调用方（`message` 调 account 自同日 0.0.5 起也改用 headless）。
- **init 迁移**：三个 Pod 都有 `migrate` init 容器，**用各自的应用镜像**，`command` 覆盖镜像 ENTRYPOINT：`/usr/local/bin/migrate -direction up`（迁移目录用镜像内 `MIGRATIONS_DIR=/app/migrations`）；init 只注入 `DATABASE_URL`（各自服务的 URI 键，见 [`SECRETS.md`](SECRETS.md)）。
- **公共环境变量**（三个服务都注入）：`DATABASE_URL`（各服务取自己的 URI 键）、`HTTP_ADDR=:8000`、`GRPC_ADDR=:50050`、`APP_ENV=production`，以及 SendBlue 的 4 个 `SENDBLUE_*` 与 WhatsApp 的 4 个 `WHATSAPP_*`（均 `secretKeyRef`；键名、含义与逐键映射见 [`SECRETS.md`](SECRETS.md)）。
- **`tools` 额外的 8 项**：`TIKTOK_CLIENT_KEY` / `TIKTOK_CLIENT_SECRET` / `TIKTOK_REDIRECT_URI` / `CREDENTIAL_ENCRYPTION_KEY`、`INSTAGRAM_APP_ID` / `INSTAGRAM_APP_SECRET` / `INSTAGRAM_REDIRECT_URI` / `INSTAGRAM_CONFIG_ID`，均 `secretKeyRef`，键映射见 [`SECRETS.md`](SECRETS.md)。
- **`tools` 的 FastMoss 接入（2026-12-04 起）**：`FASTMOSS_API_KEY` ← `secrets/fastmossApiKey`（FastMoss 开放平台，TikTok 电商数据）；`FASTMOSS_CACHE_TTL=1m` 是清单固定值，表示接口结果的进程内缓存时长，调低会增加对 FastMoss 的请求量。
- **`tools` 的其他第三方接入**：TikTok Shop Video / Creator（`TIKTOK_SHOP_VIDEO_APP_KEY` / `TIKTOK_SHOP_VIDEO_APP_SECRET` ← `secrets/tiktokShopVideoAppSecret`、`TIKTOK_SHOP_CREATOR_APP_KEY` / `TIKTOK_SHOP_CREATOR_APP_SECRET` ← `secrets/tiktokShopCreatorAppSecret`、`TIKTOK_SHOP_REDIRECT_URI`）、TikTok Business（`TIKTOK_BUSINESS_CLIENT_ID` / `TIKTOK_BUSINESS_CLIENT_SECRET` ← `secrets/tiktokBusinessClientSecret` / `TIKTOK_BUSINESS_REDIRECT_URI`）、邮件（`RESEND_API_KEY` ← `secrets/resendApiKeyTools`、SMTP 配置与 `SMTP_PASSWORD` ← `secrets/smtpPassword`）、agent-assets 的 Cloudflare R2（`S3_BUCKET=faary-assets`、`AWS_*` 取 `secrets/agentAssetsR2*`，2026-12-14 起替代旧的 `R2_*`）、`OAUTH_STATE_SIGNING_SECRET` ← `secrets/oauthStateSigningSecret`、`SHORTLINK_GRPC_TOKEN` ← `secrets/grpcTokenFaaryShortlink` 与 Linkup（`LINKUP_API_KEY` ← `secrets/linkupApiKey`、`LINKUP_ZDR_CONFIRMED=true`）；键映射见 [`SECRETS.md`](SECRETS.md)。
- **gRPC 认证**：主容器注入 `GRPC_AUTH_TOKEN`（各服务端校验用，init 迁移容器不注入）；调用方 `MESSAGE_SERVICE_TOKEN` / `TOOLS_SERVICE_TOKEN` / `GRPC_CLIENT_TOKEN` 与服务端引用同一个 Secret 键，轮换时两端一起重启即可，映射见 [`SECRETS.md`](SECRETS.md)。见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-grpc-auth-token.md)。
- **`account` 额外的 `CODE_HASH_KEY`**：引用 `secrets` 里的哈希密钥键 `faaryAccountCodeHashKey`（production 必填；init 迁移容器不注入）。
- **`message` 调 account**：`ACCOUNT_GRPC_ADDR=dns:///account-headless:50050`（显式 `dns:///` 选 resolver，走 headless Service 让客户端按 `round_robin` 分摊到各 Pod；2026-12-01 由 `account:50050` 改来）与 `GRPC_CLIENT_TOKEN`（键见 [`SECRETS.md`](SECRETS.md)）；另设 `ACCOUNT_STUB_ENABLED=false` 关掉 `message` 内置的 account stub。
- **`message` 的 `WEBSITE_URL`**：固定值 `https://faary.ai`（production 必填；2026-12-01 由占位域名 `https://example.com` 改为品牌正式域名）。
- **`message` 的 `DEV_RESET_COMMAND_ENABLED=true`（2026-12-04 起）**：打开 message 的开发用 reset 命令；`faary` 是 production 单元，生产也开启是 2026-12-04 由人确认的决定。关掉后该命令不可用；它不是凭据，因此不进 Secret。
- **`message` 的飞书与 R2 配置**：飞书渠道 `FEISHU_ENABLED=true`、`FEISHU_APP_ID=cli_ab9576884e799d03` 为明文，`FEISHU_APP_SECRET` / `FEISHU_VERIFICATION_TOKEN` / `FEISHU_ENCRYPT_KEY` 取 `secrets/feishu*`；R2 走 agent-assets 的 `S3_BUCKET=faary-assets` 与 `AWS_*`（取 `secrets/agentAssetsR2*`）。键映射见 [`SECRETS.md`](SECRETS.md)。
- **探针**：三个服务都提供 `GET /healthz` 与 `GET /readyz`，主容器配 liveness / readiness 探针（`http` 端口，`/readyz` 会查库）。
- **NetworkPolicy**：本单元不再有 NetworkPolicy。2026-12-08 按用户要求把仓库里的策略全部移除（原因与影响见 [note](.agents/notes/implemented/simplification/2026-12-08-remove-networkpolicies.md)）；以后有具体的权限配置需求时再按服务补。
- **headless Service**：三个服务各另有一个 headless Service（`account-headless` / `message-headless` / `tools-headless`，同一份清单 [`headless-services.yaml`](namespaces/faary/headless-services.yaml)，`clusterIP: None`），DNS 直接返回每个 Ready Pod 的地址，供 gRPC 客户端做客户端负载均衡（客户端要配负载策略，例如 gRPC-go 的 `round_robin`；默认 `pick_first` 仍只连一个 Pod）；常规 ClusterIP Service 的名称与端口不变（Cloudflare 入口仍走 `account:8000` 等常规地址；`message` 调 account 已改指 headless），`agent-worker-activities` / `agent-bridge` 的 `MESSAGE_SERVICE` 已改为 `message-headless:50050`。细节见 [note](.agents/notes/implemented/architecture/2026-12-01-add-faary-headless-services.md)。
- **apply 前先看 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-account-message-tools-services.md) 的「已知限制」**：`APP_ENV=production` 的应用必填变量已全部注入（2026-11-30：三个服务的 `GRPC_AUTH_TOKEN`、`account` 的 `CODE_HASH_KEY`、`message` 的 `GRPC_CLIENT_TOKEN` 与 `WEBSITE_URL`），但 `account` 仍没有 production SMS adapter（`SMS_STUB_ENABLED=false` 会走硬错误），预计仍起不来，需要应用侧解决。三个服务现在各用独立库（`faary_account` / `faary_message` / `faary_tools`），不再共用 `schema_migrations`。

### `faary` 的 website（渠道绑定页 / OAuth 回调）

2026-12-01 新增第四个业务服务 `website`（面向公网，经 Cloudflare Tunnel 暴露）：清单 [`website.yaml`](namespaces/faary/website.yaml)（`Deployment` + `ClusterIP Service`），`replicas: 1`，镜像与当前 tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)。它承载渠道绑定页与 OAuth 回调转发；资产短链渲染依赖 `brain`，待 `brain` 上线后启用。**2026-12-11 起官网页面与 `/s/<key>` 分享页由 `gateway-site` 承载**（见下一节），本服务只保留上述接口。这些路径的具体清单只存在于网站代码里、不在本仓库登记；把 `faary.ai` 整域改指 `gateway-site` 之前要先拿到这份清单（见下节的入口前置条件）。

- **无状态**：只监听 `http 8000`（`HTTP_ADDR=:8000`），没有数据库，因此也没有 `migrate` init 容器；探针是 `GET /healthz`。镜像自带 ENTRYPOINT，主容器不覆盖 `command`。
- **后端寻址**：`ACCOUNT_GRPC_ADDR=dns:///account-headless:50050` + `ACCOUNT_GRPC_TOKEN`（`secrets/grpcTokenFaaryAccount`）、`MESSAGE_GRPC_ADDR=dns:///message-headless:50050` + `MESSAGE_GRPC_TOKEN`（`secrets/grpcTokenFaaryMessage`），两个都走 headless Service；回调转发走内部 HTTP `TOOLS_HTTP_ADDR=http://tools:8000`。键映射见 [`SECRETS.md`](SECRETS.md)。
- **`brain` 尚未上线**：`BRAIN_GRPC_ADDR` / `BRAIN_GRPC_TOKEN` 有意不注入（留空即关闭资产短链与 Skill 管理），清单里也不引用 `grpcTokenFaaryBrain` 与 `brain-headless`；`brain` 上线后要在同一份清单里补回这两个变量、补登 Secret 键并更新 [`SECRETS.md`](SECRETS.md)。分享报告页的 `/s/<key>` 已由 `gateway-site` 直接从 R2 读取并渲染，不再依赖本服务的短链渲染。
- **入口**：仍由 Cloudflare Tunnel 的 Public Hostname 转发到 `website.faary.svc.cluster.local:8000`（远端管理，不在本仓库）。
- **apply**：`faary` 是线上单元，只由人确认后执行 `./namespaces/faary/apply.sh`。细节、备选方案与验证记录见 [note](.agents/notes/implemented/feature/2026-12-01-add-faary-website-service.md)；2026-12-11 起官网与 `/s/<key>` 已迁出，见 [gateway-site note](.agents/notes/implemented/feature/2026-12-11-move-faary-gateway-to-eks.md)。

### `faary` 的 gateway-site（官网与分享报告页，2026-12-11 迁到 EKS）

2026-12-11 起官网从 Cloudflare Worker（`faary-gateway`）迁到本单元：应用仓库是 `xxx.gateway`（vinext / Next.js），清单 [`gateway-site.yaml`](namespaces/faary/gateway-site.yaml)（`Deployment` + `ClusterIP Service`），`replicas: 1`，镜像与当前 tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)。它承载 `faary.ai` 的营销页与分享链接 `/s/<key>`（读 R2 的 `markdown/<key>` 渲染报告）。

- **无状态**：只监听 `http 3000`（`PORT=3000`、`HOST=0.0.0.0`，镜像 nonroot），没有数据库，因此没有 `migrate` init 容器；镜像没有专门的健康端点，探针用 TCP。
- **R2 读取**：`S3_BUCKET=faary-assets` + 可选 `S3_PREFIX`，凭据 / region / endpoint 走 AWS SDK 默认链——`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_ENDPOINT_URL_S3` 取 `secrets` 的 `agentAssetsR2KeyId` / `agentAssetsR2AccessKey` / `agentAssetsR2Endpoint`（与 `agent-assets` 共用同一套凭据；应用只调用 `GetObject`，但凭据本身与 `agent-assets` 一样是可写的，不是只读 token），`AWS_REGION=auto`。**不要**把 R2 凭据写进明文；键的说明见 [`SECRETS.md`](SECRETS.md)。
- **gRPC（预留，当前未消费）**：`AGENT_ASSETS_SERVICE=agent-assets-headless:50050` 与 `AGENT_ASSETS_GRPC_TOKEN`（`secrets/grpcTokenAgentAssets`）。镜像里没有任何页面/路由 import `lib/grpc`（只有 `scripts/grpc-smoke.mts` 用它做冒烟），分享页只读 R2；保留这两个变量是为了后续用 `ReadMarkdown` 补元数据时不用再改清单（Node 运行时没有 Workers 的出站 gRPC 限制）。它们没有行为副作用，轮换该 token 也不影响线上站点。
- **入口**：仍是 Cloudflare Tunnel，Public Hostname `faary.ai` → `http://gateway-site.faary:3000`。切换由人操作，顺序是：① 先列出 `website` 当前对外暴露的路径（渠道绑定页、OAuth 回调转发）——清单只在网站代码里，本仓库没有登记；② 核对 `secrets` 里 `tiktokRedirectUri` / `instagramRedirectUri` 的实际值（不在仓库、不要打印），如果它们落在 `faary.ai` 上，整域切给 `gateway-site` 会打断 OAuth，需要在 Tunnel 里把这些路径单独指向 `website.faary:8000`，或同步改平台后台与 Secret；③ 摘掉 `faary.ai` 上原来的 Worker 路由 / 自定义域（同一主机名不能同时指向 Worker 与 Tunnel），再加 Public Hostname；④ 切换前先用 `kubectl -n faary port-forward svc/gateway-site 8080:3000` 验证 `/en`、`/es` 与一个真实 `/s/<key>`。没有路径清单时不要把整域只交给一个来源。
- **apply**：`faary` 是线上单元，只由人确认后执行 `./namespaces/faary/apply.sh`。决策、被移除的 Cloudflare 资源、切换前置条件（`website` 路径清单与 OAuth 回调地址核对）与验证记录见 [note](.agents/notes/implemented/feature/2026-12-11-move-faary-gateway-to-eks.md)。

### `faary` 的 agent-assets（agent 资产服务）

2026-12-08 新增 `agent-assets`：`faary.ai/agent-assets` 的 Go gRPC 服务，管理 agent 的 Markdown（及外部链接）资产。清单 [`agent-assets.yaml`](namespaces/faary/agent-assets.yaml)（`Deployment` + `ClusterIP Service`），`replicas: 1`，镜像与当前 tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)。

- **端口与探针**：只监听 `grpc 50050`（`AGENT_ASSETS_GRPC_ADDR=:50050`），没有 HTTP 端口，Service 也只暴露 `grpc 50050`。服务注册了标准 `grpc.health.v1.Health`（空 service 名与 `agent_assets.v1.AgentAssetsService`，不校验 token），主容器用 gRPC 探针（要求 Kubernetes >= 1.27）。
- **ServiceAccount**：不指定，Pod 使用命名空间的 `default`；服务不需要集群 IAM / Pod Identity，R2 凭据由 Secret 显式注入。
- **数据库与迁移**：库 `agent_assets`，主容器注入 `AGENT_ASSETS_DATABASE_URL` ← `secrets/rdsAgentAssetsUri`。init 容器 `migrate` 用 `faary/agent-assets-migration`（golang-migrate v4.20.1，ENTRYPOINT `migrate -path /migrations`），args 是 `-database $(RDS_AGENT_ASSETS_URI) up`，展开同一个 Secret 键；迁移在服务启动前应用，扩多副本时由 advisory lock 串行。迁移镜像当前是 `0.0.5`，依次应用 `1_init` → `2_markdown_s3_only` → `3_short_asset_key`：`2_markdown_s3_only` 在存量 Markdown 行 `content` 非空时直接失败、init 不通过（不会静默丢正文）；`3_short_asset_key` 把 `assets.key` 从 `uuid` 改成 `text` 并加 `ck_assets_key_format`（`^[0-9A-Za-z]{12}$`），**要求 `assets` 表为空**，有任何存量行时校验失败。失败会留下 `dirty` 版本：2 失败时先 `migrate force 1`、3 失败时先 `migrate force 2`，修完数据再重试。发布前先确认这两项前提，见「apply 前提」。
- **对象存储（Cloudflare R2）**：`S3_BUCKET=faary-assets`、`AWS_DEFAULT_REGION=auto`，`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_ENDPOINT_URL_S3` 分别取 `agentAssetsR2KeyId` / `agentAssetsR2AccessKey` / `agentAssetsR2Endpoint`。0.0.4 起 Markdown 正文一律存 R2（对象 key `markdown/<资产 key>`，再叠加环境级 `S3_PREFIX`），Postgres 只存元数据；`assets.content` 只存外部链接 URL。外部链接 URL 上限由 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES`（应用默认 4096 字节，清单未设置）控制，旧的 `AGENT_ASSETS_INLINE_CONTENT_LIMIT` 只作为 deprecated 回退被读取。键映射见 [`SECRETS.md`](SECRETS.md)。
- **读取地址、前缀与 meta_only**：资产地址带 `address.key`、`address.cdn_address`（`AGENT_ASSETS_CDN_PREFIX` + key，原始内容地址）与 0.0.10 起新增的 `address.markdown_address`（`AGENT_ASSETS_MARKDOWN_PREFIX` + key，网页渲染地址）；0.0.7 起 `address.key` 是 12 位 base62 文本（0.0.6 及以前是 22 位 base64url 编码的 UUID）。清单把 `AGENT_ASSETS_CDN_PREFIX` 设为 `https://assets.faary.ai/`、`AGENT_ASSETS_MARKDOWN_PREFIX` 设为 `https://faary.ai/s/`（末尾斜杠由应用归一化；2026-12-22 0.0.10 起拆分，此前只有 `AGENT_ASSETS_CDN_PREFIX=https://faary.ai/s/`，2026-12-09 前为 `https://gateway.faary.ai/s/`），返回的 `cdn_address` 形如 `https://assets.faary.ai/<资产 key>`、`markdown_address` 形如 `https://faary.ai/s/<资产 key>`。0.0.5 起 `ReadMarkdown` 在 `address.key` 为空时先按 `AGENT_ASSETS_CDN_PREFIX` 从 `cdn_address` 剥离得到 key，未匹配再按 `AGENT_ASSETS_MARKDOWN_PREFIX` 从 `markdown_address` 剥离（优先级 `key` > `cdn_address` > `markdown_address`；前缀为空或都不匹配仍返回 `address.key is required`，推导出的 key 走同一套校验），所以客户端传 `key`、`cdn_address` 或 `markdown_address` 任一个都能读回；旧的 `https://faary.ai/s/<key>` 链接按新的 `markdown_address` 前缀仍可读。`faary.ai/s/` 的路由不在本仓库：2026-12-11 起由 `gateway-site` 渲染——它把 `/s/<key>` 按 `Accept-Language` `307` 到 `/<locale>/s/<key>`，再由该页从 R2 读 Markdown（`200`）；此前由 `website` 承担；key 不存在或不是 12 位 base62 时 `404`，key 区分大小写。另外换前缀后以前存下的旧地址不再能作为回退输入、需改用 `key`。0.0.6 起 `ReadMarkdown` 支持 `meta_only`：请求带 `meta_only=true` 时只返回 `uid` / `name` / `business_type` / `create_at` / `expire_at`，跳过 R2 正文读取、`content` 为空，地址 / 类型 / 过期校验与错误码不变；默认 false，旧客户端行为不变。0.0.7 起 key 改为 12 位 base62：`assets.key` 由 `uuid` 改 `text`、key 由服务生成（外部链接也由服务显式插入，不再依赖数据库默认值），`ReadMarkdown` 只做格式校验（长度 12、字符集 `0-9A-Za-z`），22 位 base64 与 UUID 文本都返回 `InvalidArgument`；key 同时就是 R2 对象名后缀，CDN 侧可直接按 `markdown/<key>` 读对象，不解码、不查库、不调用服务。新旧代码与 schema 没有滚动兼容窗口，发布顺序见「apply 前提」。
- **gRPC 认证**：服务端校验 `AGENT_ASSETS_GRPC_TOKEN` ← `secrets/grpcTokenAgentAssets`（health 方法豁免）；`agent-worker-activities` 0.0.20 起用 `AGENT_ASSETS_SERVICE=agent-assets-headless:50050` + `AGENT_ASSETS_SERVICE_TOKEN`（同一个 Secret 键）调它，客户端已配 `round_robin`；其他调用方可用 `agent-assets:50050`，并带同一个 token。
- **资产写入（0.0.9 起）**：`PutAgentAsset` 只写 R2、不写数据库，也不分配 `assets.key`；请求的 `mime_type` 先经 `mime.ParseMediaType` 解析校验（空白或非法如缺少 `/` 返回 `InvalidArgument`），取其顶层类型（如 `image` / `video`，参数与大小写归一化）作为路径段，与内容 SHA-256 无填充 base64url 组成对象 key `agent-assets/<mime 大类>/<hash>`（再叠加 `S3_PREFIX`）；原始 `mime_type` 存为对象 `Content-Type`。响应 `address.key` 为完整逻辑路径 `agent-assets/<mime 大类>/<hash>`，`cdn_address = https://assets.faary.ai/<key>`（原始内容地址）、`markdown_address = https://faary.ai/s/<key>`（0.0.10 起返回，网页渲染地址）；相同内容且同大类重复上传覆盖同一对象（后写入的 `Content-Type` 生效）。0.0.8 的 `PutAgentImage` 方法名已移除（与 0.0.8 无滚动兼容）；`agent-worker` 0.0.59 起经 activities 的 `put_agent_asset` 调用 `PutAgentAsset`（入站消息媒体与视频关键帧转存），`gateway-site` 0.0.3 仍未调用；`gateway-site` 的 `/s/<key>` 只按 12 位 base62 读 `markdown/<key>`，所以资产的 `markdown_address`（`/s/agent-assets/<mime 大类>/<hash>`）暂不能经该页面渲染，原始内容直接走 `https://assets.faary.ai/`。
- **Gotenberg**：`GOTENBERG_URL=http://gotenberg.facilities:3000`（与 `tools` / `website` 同名），跨命名空间调 `facilities` 的渲染服务；当前镜像（0.0.9）还没有读取它，接入渲染时使用。
- **网络**：没有 NetworkPolicy；集群内任何 Pod 都能访问 `50050`，访问控制靠 `AGENT_ASSETS_GRPC_TOKEN`。
- **headless Service**：已有 `agent-assets-headless`（`clusterIP: None`，在 [`headless-services.yaml`](namespaces/faary/headless-services.yaml) 中，只暴露 `grpc 50050`），供需要按 Pod 粒度寻址的 gRPC 客户端用 `dns:///agent-assets-headless:50050` 并在应用侧配 `round_robin`；常规 `agent-assets:50050` 保留给 Cloudflare 等不需要 Pod 粒度寻址的调用方。当前仍 1 副本，扩多副本后 headless 才有实际分摊收益。
- **apply 前提**：Aurora 里要有 `agent_assets` 库与有权限的用户，且库里已 `CREATE EXTENSION IF NOT EXISTS "uuid-ossp"`（迁移只建表与索引，有意不建扩展）；R2 里要有 `faary-assets` bucket；集群侧 Secret `secrets` 要已含上述 5 个新键。升级到 0.0.4 / 迁移 0.0.3 前还必须确认没有内联 Markdown 存量：`select count(*) from assets where content_type = 'markdown'::asset_content_type and content is not null;` 必须为 0（0.0.3 写入的小正文是内联的；有存量时先把正文迁到 R2 并把 `content` 置 NULL，否则 `2_markdown_s3_only` 失败、init 容器不通过）。升级到 0.0.7 / 迁移 0.0.5 前还必须确认 `assets` 表为空：`select count(*) from assets;` 必须为 0（`3_short_asset_key` 在存在任何行时失败，不会静默改写 key；有存量时先清空或另做迁移）。0.0.7 与 0.0.6 及以前没有滚动兼容：旧代码按 `uuid` 查列、新代码在 `uuid` 列上也不能工作，所以先 `kubectl -n faary scale deploy/agent-assets --replicas=0` 停旧实例，再 `./namespaces/faary/apply.sh`（新 Pod 的 init 先跑迁移，就绪后才接流量）；回滚要先跑 `migrate ... down 1`（只有在库中 key 全是 UUID 文本时才能成功）。`faary` 是线上单元，只由人确认后执行 `./namespaces/faary/apply.sh`。细节与取舍见 [初装 note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md)、[0.0.4 升级 note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)、[0.0.5 升级 note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)、[CDN 前缀切换 note](.agents/notes/implemented/feature/2026-12-09-switch-faary-agent-assets-cdn-prefix.md)、[0.0.6 升级 note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-meta-only.md) 与 [0.0.7 升级 note](.agents/notes/implemented/feature/2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)、[0.0.8 升级 note](.agents/notes/implemented/feature/2026-12-22-upgrade-faary-agent-assets-put-agent-image.md)、[0.0.9 升级 note](.agents/notes/implemented/feature/2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md)、[0.0.10 升级 note](.agents/notes/implemented/feature/2026-12-22-upgrade-faary-agent-assets-split-address.md)。

### `faary` 的业务 worker（agent-worker 七件套）

业务负载是 `xxxistaken-agent`（AI agent 运行时）的七个进程：同一镜像、不同入口的 Temporal worker 与消息接入。清单都在本目录，统一用 ServiceAccount `agent-worker`（集群侧维护，不在清单里）：

| Deployment | `command` | 作用 | 专属环境变量 |
| --- | --- | --- | --- |
| `agent-worker-activities` | `activities` | `activities` 任务队列（misc / user / database / storage / subtask / tools / facilities / account / agent assets activity） | `DB_HOST` / `DB_USER` / `DB_PASSWORD` / `DB_NAME`、`MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN`、`ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN`、`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`、`AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_SERVICE_TOKEN`、`FACILITIES_REDIS_HOST` |
| `agent-worker-dispatcher` | `dispatcher` | `dispatcher` 任务队列（`DispatcherWorkflow` + 模型调用） | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL`、`USE_FACILITIES` |
| `agent-worker-guest` | `guest` | `guest` 任务队列（`GuestWorkflow`，游客消息，模型调用） | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL`、`USE_FACILITIES` |
| `agent-worker-worker` | `worker` | `worker` 任务队列（`WorkerWorkflow`，dispatcher 派发的子任务 agent；独立会话与模型调用，向 dispatcher 汇报状态） | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`THINK_LEVEL`、`USE_FACILITIES` |
| `agent-worker-crontab-dispatcher` | `crontab-dispatcher` | `crontab_dispatcher` 任务队列（`CrontabDispatcherWorkflow`：Temporal Schedule 到点后读取 `crontab` 行、写一条带 `conversation_id` 的 dispatcher `trigger_message` 并唤醒 `dispatch-{uid}`；随后检查 schedule 是否还有未来动作，没有（一次性任务触发完）就把任务 `schedule_id` 置空并删除已耗尽的 schedule；不调用模型，DB / trigger / signal / schedule activity 都在 activities 上） | `AGENT_BACKUP_BUCKET` / `VIDEO_ANALYSE_BUCKET`（CLI 必填；本进程不读写 S3），另有公共 `TEMPORAL_SERVICE` / `LOG_LEVEL` / `LOG_STREAM` |
| `agent-worker-video-analyse` | `video-analyse` | `video_analyse` 任务队列（`VideoAnalyseWorkflow`：视频分析全部在本进程 local activity 执行，独立桶 `video-analyse-783037964060-us-east-1-an`；无 DB / agent 指令） | `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`、`AGENT_BACKUP_BUCKET` / `VIDEO_ANALYSE_BUCKET`（CLI 必填；产物用 `video-analyse` 独立桶） |
| `agent-bridge` | `bridge` | 消息接入：claim 消息、调用 activities 写 dispatch 历史、以 signal-with-start 启动 workflow；另轮询 tools 的 OAuth 完成事件，写成 trigger 后以 `trigger` 信号唤醒 workflow | `MESSAGE_SERVICE` / `MESSAGE_SERVICE_TOKEN`、`TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` |

- **镜像**：`783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker`（当前 tag 与升级历史见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)），由 `xxxistaken-agent` 的 `worker.dockerfile` 构建，**有意不设 ENTRYPOINT**；因此每个 Deployment 用 `command` 指定入口（不要改成 `args`）。
- **副本**：全部 `replicas: 1`（内部测试阶段），扩容只改这一行。
- **优雅关闭（dispatcher / guest / worker / video-analyse）**：`agent-worker-dispatcher`、`agent-worker-guest`、`agent-worker-worker` 与 `agent-worker-video-analyse` 的 Pod 模板设 `terminationGracePeriodSeconds: 600`（10 分钟；Kubernetes 默认 30s）。这三个进程内部都有 agent 逻辑，收到 SIGTERM 后要把在跑的任务收尾，默认 30s 会在中途被 SIGKILL。这个值只延长 kubelet 等待的上限：应用侧仍要监听 SIGTERM、停止领新任务并在时限内退出，超时后照样 SIGKILL；滚动更新、`kubectl delete pod`、节点 drain 遇到在跑任务时最多多等 10 分钟。activities / bridge / crontab-dispatcher 仍是默认 30s。`agent-worker-video-analyse` 的长视频 local activity 可能跑数分钟，因此也设 600s。
- **公共环境变量**：`TEMPORAL_SERVICE=temporal-frontend:7233`、`LOG_LEVEL=INFO`（统一为 INFO、七个进程一致，只注入主容器；init 迁移容器 `migrate` 不读它）。0.0.50 起六个 Temporal worker（activities / dispatcher / guest / worker / crontab-dispatcher / video-analyse）都必填注入 `AGENT_BACKUP_BUCKET=agent-backup-783037964060-us-east-1-an`（会话与历史归档桶）与 `VIDEO_ANALYSE_BUCKET=video-analyse-783037964060-us-east-1-an`（视频分析独立桶），取代旧的 `S3_BUCKET`；`bridge` 不读桶参数、不注入；`LOG_STREAM=AgentLogs` 注入 dispatcher / activities / worker / guest / crontab-dispatcher / video-analyse 六个 Temporal worker（`bridge` 不写 Firehose、不注入）。
- **init 迁移（仅 activities）**：只有 `agent-worker-activities` 直接连数据库（database / agent assets activity 都注册在它上面），其余六个进程不落库，因此只有它的 Pod 有 init 容器 `migrate`（0.0.2 起随 guest 会话更新 `agent_worker` schema，0.0.3 起增加 `trigger_message` 与登录用户 dispatch history 的 uid 唯一索引，0.0.4 的 `00006_worker_sub_task` 给 `agent_sub_task_type` / `trigger_target` 加 `worker` 枚举值，0.0.5 的 `00007_crontab` 新增 `crontab` 表与 `trigger_message.conversation_id`，0.0.6 的 `00008_sub_task_conversation` 删除 `create_message_id` / `update_message_id`、新增 `conversation_id` 与 `(uid, finish_at)` 索引）：镜像 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker-migration`（tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)；golang-migrate v4.20.1，ENTRYPOINT 为 `migrate -path /migrations`），args 是 `-database $(RDS_AGENT_WORKER_URI) up`，URI 取自 `secrets/rdsAgentWorkerUri`（用户与库都是 `agent_worker`）。activities 扩到多副本时并发启动由 PostgreSQL advisory lock 串行，迁移已是最新时是 no-op。**0.0.4 的枚举必须先于 worker 接单**：新 `worker` workflow 每轮按 `target=worker` 查 trigger，枚举缺失时查询直接报错；0.0.5 的 `crontab` 表与 `trigger_message.conversation_id` 必须先于 dispatcher 的 crontab 工具和 crontab-dispatcher 触发使用；apply 后先看 `kubectl -n faary logs deploy/agent-worker-activities -c migrate` 成功、activities Ready，再验证 `agent-worker-worker` / `agent-worker-crontab-dispatcher` 能接任务。
- **数据库参数（仅 activities）**：`DB_USER=agent_worker`、`DB_NAME=agent_worker`、`DB_PASSWORD` 取自 `secrets/rdsAgentWorkerPassword`；`DB_HOST` 直接用明文 writer endpoint `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com`（Secret 已没有单独的 host 键）。init 迁移用的 URI 是 `rdsAgentWorkerUri`。**`DB_SSL_MODE` 已于 2026-12-01 从主容器移除**（原值 `disable`），SSL 行为回到应用侧默认；init 迁移的 URI 自带 `sslmode` 查询参数，与本变量无关。
- **无 Service / Ingress / 探针**：七个进程都只做出站连接（Temporal、Aurora、S3、message / account / tools / agent-assets 的 gRPC），镜像也没有 HTTP 健康端口。
- **拉取权限**：ECR 是私有仓库，靠节点角色（EKS Auto Mode）拉取，清单里没有 `imagePullSecrets`。重新 push 同一 tag 后 `IfNotPresent` 不会重拉，需要 `kubectl -n faary rollout restart deploy/<name>`。
- **`ACCOUNT_SERVICE=account-headless:50050`**（0.0.10 起）：随 `ACCOUNT_SERVICE_TOKEN`（键见 [`SECRETS.md`](SECRETS.md)，与 account 服务端 `GRPC_AUTH_TOKEN` 同键）一起注入 `agent-worker-activities`，供 channel identity 等 account activity 使用；地址同样是 headless Service + 显式端口，应用侧配 `round_robin`。
- **`TOOLS_SERVICE=tools-headless:50050`**：2026-12-01 起随 `TOOLS_SERVICE_TOKEN`（键见 [`SECRETS.md`](SECRETS.md)，与 tools 服务端 `GRPC_AUTH_TOKEN` 同键）一起注入 `agent-worker-activities`，指向 tools 的 headless Service，形状与下面的 `MESSAGE_SERVICE` 一致。
- **`MESSAGE_SERVICE=message-headless:50050`**：2026-12-01 起指向 message 的 headless Service（DNS 返回每个 Ready 的 message Pod，而不是 kube-proxy 的虚拟 IP），仍是「同命名空间服务名 + 显式端口」形式，只在 `faary` 命名空间内解析；消息服务在别的命名空间时要改成 FQDN（`<svc>.<ns>.svc.cluster.local:50050`）。引用它的 `agent-bridge` 与 `agent-worker-activities` 两个 Deployment 都显式带端口，并各带一个 `MESSAGE_SERVICE_TOKEN`（键见 [`SECRETS.md`](SECRETS.md)，与 message 服务端 `GRPC_AUTH_TOKEN` 同键）。要让请求真的摊到多个 message Pod，应用侧还要配 gRPC 的 `round_robin`（默认 `pick_first` 仍只连一个 Pod）。
- **`FACILITIES_REDIS_HOST=valkey.facilities`**（2026-12-01）：固定值，注入 `agent-worker-activities`，指向 [`facilities` 单元](namespaces/facilities/valkey-service.yaml)里 Valkey 的 ClusterIP Service（0.0.6 起 facilities 里还存放 `dispatcher` 的 system prompt 动态配置；地址只在 activities 这一处，2026-12-03 起 dispatcher 只注入 `USE_FACILITIES` 开关（见下一条），不注入地址）。这是 worker 侧唯一一处跨命名空间的地址（`faary` 的 `tools` / `website` 还通过 `http://gotenberg.facilities:3000` 访问 `facilities` 的 `gotenberg`，写法相同）：写成「Service.命名空间」，靠 Pod 里 `svc.cluster.local` 这个 DNS 搜索域解析成 `valkey.facilities.svc.cluster.local`（端口 6379）。清单里只有 host，端口由应用侧决定；该实例**无密码**（所以没有配套的密码变量）、**持久化**（StatefulSet + AOF + 1Gi PVC；2026-12-10 起取代原临时 Deployment，Service 名与消费方不变），Pod 重建后数据仍在；仍不要放凭据或用户真实数据。连通性上现在没有 NetworkPolicy 限制（2026-12-08 全部移除），`faary` 直接可达 `valkey.facilities:6379`。`facilities` 不是 `development` 单元，由人单独 apply，`faary` 的 apply 不会创建它。
- **guest 消息（2026-12-04 起，镜像 0.0.10）**：bridge 对 `uid=0` 的入站消息不再走 dispatcher，而是按消息服务给出的 `identity_id` 路由到 `guest-{identity_id}` 的 `GuestWorkflow`，任务落在 `guest` 队列，由 `agent-worker-guest` 消费；缺 `identity_id`（`<=0`）的游客消息会被 bridge 记 error 后丢弃并释放 lease，不会退化成所有游客共享的 `guest-0`。guest 与 dispatcher 共用 `AI_*` 四个 Secret 键但各自建模型客户端；0.0.17 起 facilities 的 `override:guest-instructions` 对游客（含 `uid=0`）生效，guest 没有 skills provider，`override:skill-*` 在 guest 侧不生效。0.0.11 起 guest 注入 `USE_FACILITIES=true`，打开 `override:guest-think`（workflow 级思考深度）与 0.0.17 起的 `override:guest-instructions`，见下面的 `USE_FACILITIES` 与 think level 两节。0.0.18 起注册/绑定成功后 guest 静默把对话摘要交给主对话（见下一条）。
- **trigger 与 OAuth 完成事件（2026-12-06 起，镜像 0.0.14；0.0.15 改用 `ToolEventService`）**：`bridge` 新增 tools 事件循环，空队列时约 1 秒后再试，轮询 `ToolEventService.ClaimToolEvent`（`event_types=["oauth.completed"]`，事件正文在 `payload_json`；0.0.14 用旧的 `ConnectionService.ClaimOAuthCompletionEvent`）：事件先经 activities 落一条 `trigger_message`（`uid` 取自事件、`identity_id=0`、`target=dispatcher`、正文为 agent 可见的事件摘要），再以 `trigger` 信号（signal-with-start，无参数）唤醒 `dispatch-{uid}`；派发成功才 `AckToolEvent`，失败 `FailToolEvent(retryable=true)`；agent 下一轮通过 `temporal__get_trigger` 读取，模型消费后才把行标记为已读，未读的下一轮继续注入。只有 bridge 需要新增 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN`（键见 [`SECRETS.md`](SECRETS.md)），activities / dispatcher / guest 的清单不变。该链路依赖 tools 侧提供该 RPC 并对事件入队；本仓库 pin 的 tools `0.0.5` 已包含 `ToolEventService` 与 `000005_tool_events` 迁移，tools 不可达时 bridge 只记 warning，不影响普通消息收发。细节与版本依赖见 [trigger note](.agents/notes/implemented/feature/2026-12-06-add-faary-agent-worker-trigger-oauth.md)。
- **出站消息类型（2026-12-07 起，镜像 0.0.16）**：`temporal__send_message` 与 `ActivitySendMessage` 支持 `text` / `image` / `document` / WhatsApp `template`，媒体与模板字段（`media_url` / `media_id` / `mime_type` / `filename` / `caption` / `template_name` / `template_language` / `template_parameters`）原样透传给消息服务，形状校验（媒体必填、URL 公网 http(s)、文档 filename 边界、`template_*` 仅 template 可用）在 activity 模型内完成，错误以工具结果返回；`message_type` 默认 `text`、`content` 默认空串，旧 workflow history 反序列化不变。`audio` / `video` / `location` / `button` / `interactive` 等类型会被消息服务在投递阶段判永久失败，客户端有意不暴露。**清单只换 tag**：无新环境变量、无新 Secret 键，migration 仍 `0.0.3`；`SendMessage` 返回的仍是 `pending`，窗口 / 模板 / 可达性失败发生在 message 的 delivery worker，结果要查 `delivery_state`。细节见 [outbound note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-outbound-message-types.md)。
- **facilities 内容覆盖对所有会话生效（2026-12-07 起，镜像 0.0.17）**：内容覆盖不再查 `config:developer-list`，`USE_FACILITIES` 是唯一开关——dispatcher 指令、技能 description / instructions、guest 指令对所有会话（含游客）生效；`config:developer-list` 只剩「是否追加 Temporal run 链接」一个用途。dispatcher 与 guest 都已注入 `USE_FACILITIES=true`，所以这些 override 键在生产即线上 prompt，误写会影响所有会话。**清单只换五处 tag**：无新环境变量 / Secret 键，migration 仍 `0.0.3`；但 0.0.17 改变了 workflow 的 activity 命令序列，在途 `dispatch-{uid}` / `guest-{identity_id}` 的旧 history 重放会报非确定性错误，发布前要先 drain / terminate 在途 workflow（或接受会话重建）。细节与命令见 [global override note](.agents/notes/implemented/architecture/2026-12-07-faary-facilities-content-override-global.md)。
- **guest onboarding handoff（2026-12-07 起，镜像 0.0.18）**：游客在 guest 会话里注册或绑定账号成功后，guest 不再给用户发确认，而是静默跑一轮内部 `(!handoff)` 生成交接摘要（模型必须先 `check_registration_status` 确认已注册），写一条 `target=dispatcher` 的 `trigger_message`（`event_type: guest.onboarding_handoff`，含 channel 与摘要），再以 signal-with-start 唤醒 `dispatch-{uid}`；主对话下一轮先读 trigger 再回复。交接后 `GuestWorkflow` 把 `session/{workflow_id}.json` 改名到 `.backup.<UTC 时间戳>`，避免用户注销后重新注册读回旧对话。**清单只换五处 tag**：无新环境变量 / Secret 键，migration 仍 `0.0.3`；但通用桶的 rename 是 copy + delete，SA `agent-worker` 的 IAM 策略含 `s3:DeleteObject`（2026-12-07 连同 `s3:DeleteObjectVersion` 补入；原记录只有 List / Get / Put），rename 可以正常完成。0.0.18 只在 `GuestWorkflow.run()` 的 `run_agent()` 返回后新增命令，正常在途 guest 对话重放不受影响，只有恰好停在收尾边界的 `guest-{identity_id}` 会报非确定性错误（terminate 后重来）；纯 `FAARY-...` 码由 message 服务直接核销，不触发 handoff。细节见 [handoff note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-guest-handoff.md)。
- **worker 子任务（2026-12-08 起，镜像 0.0.20）**：dispatcher 通过 `task_management__create_sub_task(task_type="worker")` 把耗时工作派发到 `worker` 任务队列（workflow id `subtask-{uid}-{task_id}`），新增 `agent-worker-worker` 消费；用户后续回复由 dispatcher 用 `task_management__dispatch_message_to_worker(task_id, message_id, message_content)` 转发；worker 自己给用户发结果，并用 `task_management__report_status` 写 `target=dispatcher` 的 `trigger_message` 同步 `waiting_confirmation` / `finished` / `error`。worker 的命令行参数与 dispatcher 完全一致，清单只把 `command` 换成 `worker`；没有这个 Deployment 时子任务只在队列里排队。**同轮删除 `agent-worker-sub-task-demo`**：源代码删掉了 `SubTaskDemo` workflow / CLI（`sub-task-demo` 命令不再存在），这个演示 Deployment 若保留会在新镜像上启动失败。migration 同轮升 `0.0.4`（`worker` 枚举），在途 `sub_task_demo` 队列的旧 workflow 不再有消费者，需要时 terminate。**activities 新增 agent assets 依赖**：0.0.20 把 Markdown 读写 activity 注册到 activities，`AGENT_ASSETS_SERVICE` 在 CLI 里是 `required=True`，清单已加 `AGENT_ASSETS_SERVICE=agent-assets-headless:50050` + `AGENT_ASSETS_SERVICE_TOKEN`（`secrets/grpcTokenAgentAssets`）；缺地址时 activities 启动即退出，缺 token 或服务不可用时工具报错。dispatcher 因此获得 `assets__save_markdown` / `read_markdown` / `list_markdown` 三个长文档工具（`uid=0` 不注入），并新增 `post-writing` 技能；worker 读取 facilities 的 `override:worker-instructions` / `override:worker-think`，站点 0.0.10 的这两个键开始生效。0.0.20 没有改 workflow 的既有命令序列，在途 `dispatch-{uid}` / `guest-{identity_id}` 不需要 drain；deploy 前先让 migration 0.0.4 成功。细节见 [0.0.20 note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)。
- **run 链接包成 `Trace: <链接> here`、断开连接 deadline 15s（2026-12-10 起，镜像 0.0.21）**：`temporal__send_message` 追加 Temporal run 链接时写成 `Trace: <链接> here`，媒体消息的 caption 因此不再可能是只有 URL 的文本（`config:developer-list` 命中的会话才有链接，规则不变；workflow 最终回复正文里的链接仍是纯 URL）。`ActivityDisconnectAccount` 的 gRPC 客户端 deadline 从 8s 提到 15s，覆盖 tools 服务断开前 best-effort 撤销上游 OAuth 授权的耗时，慢撤销不会再被当成断开失败；tools 侧若尚未包含撤销逻辑，只是 deadline 更宽，无副作用。`deps/proto` 同步 agent-assets 的 `ReadMarkdown.meta_only` 契约，worker 的 `assets__read_markdown` 不传该字段，行为不变。**清单只换五处 tag**：无新环境变量 / Secret 键，migration 仍 `0.0.4`；未新增 workflow 命令，在途 `dispatch-{uid}` / `guest-{identity_id}` 不需要 drain。细节见 [0.0.21 note](.agents/notes/implemented/feature/2026-12-10-upgrade-faary-agent-worker-0.0.21.md)。
- **`tiktok-live-shopping` 技能（2026-12-11 起，镜像 0.0.23）**：dispatcher 与 worker 的 skills provider 新增第 10 个内置技能 `tiktok-live-shopping`（美区 TikTok Shop 直播带货：播前准备与预热、整场排品与商品顺序、单品讲法与演示、开场 / 互动 / 换品 / 收尾；正文引用 TikTok 官方开播与联盟资格资料，门槛按当期政策核对）。`FacilitiesKey` 同时登记 `override:skill-tiktok-live-shopping-description` / `-instructions`，facilities site 0.0.11 起可编辑这两键（`USE_FACILITIES=true` 时生效）。**清单只换五处 tag**：无新环境变量 / Secret 键，migration 仍 `0.0.4`；技能内容属于 skills provider、不改变 workflow 命令序列，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 不需要 drain，但技能在 workflow 启动时构建一次，已有会话要到下次 continue-as-new 或新建才会看到该技能。细节见 [0.0.23 note](.agents/notes/implemented/feature/2026-12-11-upgrade-faary-agent-worker-0.0.23-and-site-0.0.11.md)。
- **跨 agent 短时排序门闩（semaphore，2026-12-11 起，镜像 0.0.24）**：`InboundWorkflow` 新增 `semaphore` 信号（载荷 `SemaphoreSignal(name, holder, op, ttl_seconds)`）与 activities 队列上的 `signal_semaphore` activity：一方可以在另一个 agent 的 workflow 上挂一个带 TTL 的 hold（`op=start`），目标在每轮开始前与轮次清空后等待 hold 释放（`op=finish`），用来纠正跨 workflow 的回复顺序。hold 的 TTL 默认 60s、上限 300s，由目标侧按 `workflow.now()` 换算成绝对时间；等待每次最多 60s，超时 fail-open（清掉 hold 继续回复），未过期的 hold 经 continue-as-new 带到下一次执行；`finish` 只释放 holder 匹配的 hold。当前唯一用法是 guest onboarding handoff：游客注册/绑定成功后 guest 先在 `dispatch-{uid}` 上挂 `guest_handoff` hold（目标空闲时用 signal-with-start 拉起 dispatcher 实例），`send_handoff` 严格按「写 `trigger_message` → `trigger` 信号 → 释放 hold」执行，保证释放后的第一轮就是带 `(!trigger)` 的 trigger 轮，dispatcher 不会在 handoff 就位前抢先回复。**清单只换五处 tag**：无新环境变量 / Secret 键（TTL 与等待上限是代码内固定值），migration 仍 `0.0.4`；但 `on_round_finish` 把每轮的 local `utc_now` activity 换成 `workflow.now()`，workflow 命令序列改变，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` 的旧 history 重放会报非确定性错误，发布前要先 drain / terminate；滚动窗口内旧 dispatcher 不认识 `semaphore` 信号（SDK 缓冲未知信号、不会让 workflow task 失败），只是这段时间没有排序保护（信号本身是 best-effort）。细节见 [0.0.24 note](.agents/notes/implemented/feature/2026-12-11-upgrade-faary-agent-worker-0.0.24.md)。
- **用户定时任务（crontab）与 `agent-worker-crontab-dispatcher`（2026-12-14 起，镜像 0.0.25 / migration 0.0.5）**：dispatcher 新增 `CrontabContext`（`crontab__find_jobs` / `create_job` / `update_job_schedule` / `update_job_conversation_id` / `cancel_job`），工具通过 activities 读写 `crontab` 表并管理 Temporal Schedule；Schedule 到点后以 `args=[job_id]` 启动 `crontab_dispatcher` 队列上的 `CrontabDispatcherWorkflow`，由新 Deployment `agent-worker-crontab-dispatcher`（`command: crontab-dispatcher`，env 仅 `TEMPORAL_SERVICE` / `LOG_LEVEL` / `LOG_STREAM`，无 S3 / DB / AI / init，使用 SA `agent-worker` 写 Firehose）消费，把 trigger 写进 `trigger_message`（带 `conversation_id`）并唤醒 `dispatch-{uid}`。migration 0.0.5 的 `00007_crontab` 新增 `crontab` 表与 `trigger_message.conversation_id`；MemoryCard 同时接入 account profile（每轮新 activity `get_user_profile`）并新增 `temporal__update_account_timezone`，dispatcher / worker 的在途 workflow 命令序列改变，发布前需 drain / terminate 在途 `dispatch-{uid}` / `subtask-*`。六份 Deployment 同一镜像、一起升（`0.0.24` → `0.0.25`），无新 Secret 键；0.0.27 起支持一次性任务与 schedule 的 `start_at` / `end_at` 时间窗口，触发后 `CrontabDispatcherWorkflow` 检查 schedule 是否还有未来动作，没有就把任务 `schedule_id` 置空并删除耗尽的 Temporal schedule；0.0.31 起一次性任务一律用带显式 `year` / `month` / `day_of_month` / `hour` / `minute` / `second` 的 calendar schedule（相对延迟先换算到用户时区），`interval` 与 `start_at` / `end_at` 只用于周期性任务；0.0.32 起 `CrontabDispatcherWorkflow` 先检查 schedule 是否还有未来动作，把 `is_last` 标记写进 trigger 正文，指令要求模型在最后一次触发时按需告知用户；0.0.33 起 activities 用可选 `DB_TIMEZONE`（默认 `UTC`）固定数据库会话时区，并把数据库查询返回的 naive `datetime` 标记为 UTC（返回给 workflow 的 ISO 8601 带 `+00:00`），Temporal worker 的 `graceful_shutdown_timeout` 设为 8 分钟；migration 仍 `0.0.5`，无新环境变量 / Secret 键，0.0.27 新增的命令当时追加在原命令序列之后，0.0.32 把 `schedule_has_next_action` 移到写 trigger 之前（仅影响短时运行的 `CrontabDispatcherWorkflow`；dispatcher / guest / worker / bridge 在途 workflow 无需 drain）；0.0.34 增加 MemoryCard 指令的 facilities 覆盖（`override:memory-card-instructions`，`MemoryCardContext` 在 dispatcher / worker 里每轮读取，非空覆盖内置文案、失败回退，并新增「保存 `profile.timezone` 且 `account.timezone` 为空时同步更新 account timezone」的指令引导），dispatcher / worker 的在途 workflow 每轮多一次 facilities 读取命令，发布前需 drain / terminate 在途 `dispatch-{uid}` / `subtask-*`；0.0.35 把账号平台白名单改为 `tiktok_shop_creator` / `tiktok_shop_video`（`tiktok_shop` 退役），`temporal__update_account_timezone` 改走 activity `report_user_timezone` 调 account 的 `ReportUserTimezone`（按返回 `updated` 如实回复），调用过时区工具的 dispatcher / worker 在途 workflow 需 drain / terminate，`source_system` 改为 `agent_worker`，migration 仍 `0.0.5`、无新环境变量 / Secret 键；0.0.36 解除子任务与消息 id 的绑定（`create_sub_task` 去 `message_id`、`description` 注入 worker 指令、无入站消息 kickoff 首轮、可重启已完成子任务、`find_sub_task` 状态/时间过滤与 limit），migration 同轮升 `0.0.6`（`00008_sub_task_conversation` 删 `create_message_id` / `update_message_id`、加 `conversation_id` 与 `(uid, finish_at)` 索引），在途 `dispatch-{uid}` / `subtask-*` 需 drain / terminate，无新环境变量 / Secret 键；0.0.37 把 S3 与 Firehose 客户端从同步 boto3 换成 aioboto3 异步客户端（`S3StorageDriver` 直接 await、日志写入由后台线程改为同事件循环的 asyncio task，流式分批 / 上限 / flush 语义不变），`run_worker()` 配置 `activity_executor` 线程池（`max_workers=100`，支持同步 activity，现有 activity 全为 async 行为不变），无新环境变量 / Secret / IAM，migration 仍 `0.0.6`，无 workflow 命令变化，在途 workflow 无需 drain。细节见 [0.0.25 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md) 与 [0.0.36 note](.agents/notes/implemented/feature/2026-12-17-upgrade-faary-agent-worker-0.0.36.md)。
- **`USE_FACILITIES=true`（dispatcher 2026-12-03 起，guest 2026-12-04 起，worker 0.0.20 起）**：固定值，打开 facilities 覆盖。0.0.50 起该变量由对应 worker CLI 的 `--use-facilities`（`envvar=USE_FACILITIES`）读入并写入启动时的 `MiscActivities.config`，workflow 经 local activity `read_config` 读取（取代原来的 `read_env`），所以仍必须注入 dispatcher / guest / worker，且修改后要重启进程才生效；但 facilities 的 Redis 地址只在 `agent-worker-activities`（`FACILITIES_REDIS_HOST`），三者都不直连 Redis——配置读写是 activities 任务队列上的 activity。facilities 不可达时按未配置回退。开关作用分两类：
  - dispatcher 指令、技能描述与正文、guest 指令、worker 指令：0.0.17 起只受这个开关控制、对**所有**会话生效（0.0.16 及以前还要求 `config:developer-list` 命中 uid，普通用户与游客用镜像内置内容）；guest 没有 skills provider，所以 `override:skill-*` 只在 dispatcher / worker 侧生效；
  - `override:dispatcher-think` / `override:guest-think` / `override:worker-think`：workflow 级思考深度，**不检查 developer**，只受这个开关控制。
  - `config:developer-list`（0.0.17 起）：不再门控内容，只决定是否在最终回复 / `temporal__send_message` 末尾追加 Temporal run 链接（`uid<=0` 仍然拿不到；0.0.21 起 `temporal__send_message` 侧写成 `Trace: <链接> here`）。
- **`THINK_LEVEL=high`（dispatcher / guest 0.0.11 起，worker 0.0.20 起）**：固定值，思考深度取 `off` / `low` / `medium` / `high` / `max`（`click.Choice`，非法值会让进程启动即退出）；按 `AI_CLIENT` 映射成 provider 专用参数——openai 用 `reasoning.effort`（`off` → `none`，其余同名），gemini 用 `thinking_config.thinking_level`（`off` / `low` → `LOW`，`max` → `HIGH`）。这是 worker 默认值，facilities 的 `override:dispatcher-think` / `override:guest-think` / `override:worker-think` 优先于它；`activities` / `bridge` 没有这个参数，不注入。facilities site 0.0.8 把 dispatcher / guest 的键保存成 JSON 字符串（如 `"high"`），0.0.10 的 `override:worker-think` 同样按 JSON 字符串校验；worker 0.0.12 起用 `validate_json` 解析，与站点格式一致（0.0.11 用 `validate_python` 读不到该格式、会静默回退）；0.0.13 修复 `create_chat_options` activity 未声明 async 后动态覆盖才真正可用（worker 子任务复用同一条 activity）。细节见 [think level note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-think-level.md)。
- **入站媒体与关键帧转存 agent-assets CDN（2026-12-22 起，镜像 0.0.59）**：`activities` 新增 `put_agent_asset`（外部 http(s) `url` 或 S3 `bucket` + `key` 二选一，URL 下载上限 20 MiB、30s 超时，S3 经 `StorageActivities` 读取，调用 agent-assets 的 `PutAgentAsset` 返回 `key` / `cdn_address` / `mime_type`）；`agent-bridge` 在 claim 后、`persist_message` 落库前先转存入站消息的非空 `media_url`，用 CDN 地址替换 `persist_message.uri` 与 `InboundMessage.url`，失败则不落库、不投递、不回退外部 URL（依赖消息服务 lease 重试）；`video_analyse__read_keyframe` 不再用 `storage_pre_sign`，改为经 `put_agent_asset` 转存关键帧并以 CDN 地址返回图片 `Content`。七份 Deployment 一起升，**无新环境变量 / Secret / IAM**，migration 仍 `0.0.8`；但**必须先有 agent-assets 0.0.9**（`PutAgentAsset` 在 0.0.8 及以前不存在），发布前确认集群 `agent-assets` 已升到 0.0.9 并 Ready，并让 `agent-worker-activities` 0.0.59 先就绪（注册 `put_agent_asset`）再切 bridge / dispatcher / worker；在途 `dispatch-{uid}` / `subtask-*` 若 history 中调用过 `video_analyse__read_keyframe`，发布前需 drain / terminate。`gateway-site` 0.0.3 的 `/s/<key>` 仍只支持 12 位 base62 的 `markdown/<key>`，`agent-assets/<mime 大类>/<hash>` 的 CDN 地址暂不能经该页面渲染。细节见 [0.0.59 note](.agents/notes/implemented/feature/2026-12-22-upgrade-faary-agent-worker-0.0.59.md)。
- **资产工具改用 markdown_address、读取只传 key（2026-12-22 起，镜像 0.0.60）**：上游单个提交 `a4e8678`（feat: adapt agent assets markdown address，`deps/proto` 升到 agent-assets 0.0.10 的 `8d4fb1b`）：`AssetAddress` 增加 `markdown_address` 映射，`assets__save_markdown` 返回给用户的 `url` 改为服务返回的 `markdown_address`（Markdown 报告页面链接，不再是原始内容 `cdn_address`）；`assets__read_markdown` 移除 `url` 参数、只接收资产 `key`（模型从用户发来的 `https://faary.ai/s/<key>` 或 `https://faary.ai/<lang>/s/<key>` 提取 key），`ActivityReadMarkdown` 不再传 `cdn_address`；指令同步说明链接形态。七份 Deployment 一起升，**无新环境变量 / Secret / IAM**，migration 仍 `0.0.8`；**必须先有 agent-assets 0.0.10**（`markdown_address` 0.0.10 起返回；0.0.9 下保存工具拿不到页面链接），发布前确认集群 `agent-assets` 已升到 0.0.10 并 Ready。**在途 workflow**：`dispatch-{uid}` / `subtask-*` 的 history 若已调用过旧的 `assets__read_markdown(url=...)`（或旧 `save_markdown` 结果），新代码重放可能因工具签名 / activity 输入变化报非确定性，发布前需 drain / terminate 这类 workflow；未用过资产工具的无需处理。细节见 [0.0.60 note](.agents/notes/implemented/feature/2026-12-22-upgrade-faary-agent-worker-0.0.60.md)。
- **新增 `video-analysis` 内置技能（2026-12-23 起，镜像 0.0.61）**：上游提交 `327e778`（feat: add video-analysis facility skill）在 `FACILITY_SKILLS` 末尾（`creator-analysis` 之后）新增第 12 个内置技能 `video-analysis`，把「视频内容拆解 + 作品数据 + 观众反馈」合并成五维分析流程，内置描述 116 字符、正文 6428 字符；`FacilitiesKey` 同步新增 `override:skill-video-analysis-description` / `override:skill-video-analysis-instructions`，`USE_FACILITIES` 开启且内容非空时覆盖内置文案（site 0.0.16 起可编辑这两个键）；读取方是 dispatcher / worker 的 skills provider，guest 没有 skills provider、不生效。七份 Deployment 一起升，**无新环境变量 / Secret / IAM**，migration 仍 `0.0.8`；技能在 workflow 启动时构建、不改变 workflow 命令序列，在途 workflow 无需 drain，已有会话要等 continue-as-new 或新建才看到新技能。同 tag 的另一个提交 `ebe4824` 只在 `xxx.agent` 仓库内新增开发用 `.agents/skills/gemini-api-dev` 与 `skills-lock.json`，不影响镜像运行时。细节见 [0.0.61 note](.agents/notes/implemented/feature/2026-12-23-upgrade-faary-agent-worker-0.0.61-and-site-0.0.16.md)。

应用与排障（**线上单元，只由人确认后执行**）：

```bash
kubectl diff -k namespaces/faary -n faary                          # 只读
./namespaces/faary/apply.sh                                        # 预演 → 确认 → apply
kubectl -n faary get pods -l app.kubernetes.io/part-of=agent-worker
kubectl -n faary logs deploy/agent-worker-activities -c migrate    # 迁移日志
kubectl -n faary logs deploy/agent-worker-activities -c activities
kubectl -n faary logs deploy/agent-worker-guest
kubectl -n faary logs deploy/agent-worker-worker
kubectl -n faary logs deploy/agent-worker-crontab-dispatcher
kubectl -n faary logs deploy/agent-worker-video-analyse
kubectl -n faary delete deploy agent-worker-sub-task-demo   # 0.0.20 起清单已移除，确认后手工删除
```

细节、把迁移只挂在 activities 的 init 容器上的理由与备选方案见 [worker note](.agents/notes/implemented/feature/2026-11-30-add-faary-agent-worker-deployments.md)，guest worker 与 0.0.10 升级见 [guest note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-guest.md)，think level 与 0.0.11–0.0.13 升级见 [think level note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-think-level.md)，trigger 与 OAuth 事件、0.0.14–0.0.15 / migration 0.0.3 升级见 [trigger note](.agents/notes/implemented/feature/2026-12-06-add-faary-agent-worker-trigger-oauth.md)，出站消息类型与 0.0.16 升级见 [outbound note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-outbound-message-types.md)，facilities 内容覆盖全局生效与 0.0.17 升级见 [global override note](.agents/notes/implemented/architecture/2026-12-07-faary-facilities-content-override-global.md)，guest onboarding handoff 与 0.0.18 升级见 [handoff note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-guest-handoff.md)，0.0.19 见 [TikTok Shop / run 链接 note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md)，0.0.20 与 worker 子任务见 [0.0.20 note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)，0.0.21（run 链接包裹、断开连接 deadline）见 [0.0.21 note](.agents/notes/implemented/feature/2026-12-10-upgrade-faary-agent-worker-0.0.21.md)，0.0.23（新增 `tiktok-live-shopping` 技能）见 [0.0.23 note](.agents/notes/implemented/feature/2026-12-11-upgrade-faary-agent-worker-0.0.23-and-site-0.0.11.md)，0.0.24（跨 agent semaphore、history key 改用 `workflow.now()`）见 [0.0.24 note](.agents/notes/implemented/feature/2026-12-11-upgrade-faary-agent-worker-0.0.24.md)，0.0.25（用户定时任务、`agent-worker-crontab-dispatcher`、migration 0.0.5、MemoryCard account profile）见 [0.0.25 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)，0.0.27（一次性定时任务与 schedule 时间窗口）见 [0.0.27 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.27.md)，0.0.30（修复 0.0.27 镜像 Dockerfile 缺少 `xxxistaken_agent` 包）见 [0.0.30 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.30.md)，0.0.31（一次性定时任务改用 calendar schedule）与 site 0.0.12 见 [0.0.31 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.31-and-site-0.0.12.md)，0.0.32（trigger 的 `is_last` 标记与最后一次提醒指令）见 [0.0.32 note](.agents/notes/implemented/feature/2026-12-14-upgrade-faary-agent-worker-0.0.32.md)，0.0.33（数据库会话时区 UTC 与 timestamp 标记、worker 优雅停机 8 分钟）见 [0.0.33 note](.agents/notes/implemented/feature/2026-12-15-upgrade-faary-agent-worker-0.0.33.md)，0.0.34（MemoryCard 指令 facilities 覆盖与 account timezone 引导）与 site 0.0.14 见 [0.0.34 note](.agents/notes/implemented/feature/2026-12-15-upgrade-faary-agent-worker-0.0.34-and-site-0.0.14.md)，0.0.35（TikTok Shop 平台改名、TikTok Shop Video 白名单与账号时区 `ReportUserTimezone`）见 [0.0.35 note](.agents/notes/implemented/feature/2026-12-15-upgrade-faary-agent-worker-0.0.35.md)，0.0.36（子任务解绑消息 id、重启已完成子任务、`find_sub_task` 查询过滤、migration 0.0.6）见 [0.0.36 note](.agents/notes/implemented/feature/2026-12-17-upgrade-faary-agent-worker-0.0.36.md)，0.0.37（S3 / Firehose 改用 aioboto3、`activity_executor`）见 [0.0.37 note](.agents/notes/implemented/feature/2026-12-17-upgrade-faary-agent-worker-0.0.37.md)。

### `cloudflare` 单元：Temporal UI 的对外入口（Cloudflare Tunnel）

`namespaces/cloudflare/` 是独立单元（`managed-by: cloudflare`、独立 `apply.sh`），只放 Cloudflare Tunnel 的 connector：`cloudflared` Deployment 2 副本（ServiceAccount 不挂 token、PDB `minAvailable: 1`、尽量跨 AZ），出站连到 Cloudflare 边缘，把 `https://temporal.faary.ai` 转发到 `temporal-web.faary.svc.cluster.local:8080`。集群侧不需要 Ingress Controller、不需要公网 IP、不开入站安全组；TLS 与登录（Cloudflare Access）都在 Cloudflare。2026-11-30 已部署并验证：2 个 connector Running、tunnel 注册 4 条 QUIC 连接，`temporal.faary.ai` 经 Access 一次性验证码登录后能正常打开 UI。

- **token**：本单元引用同命名空间 Secret **`secrets`** 的 **`cfTunnelToken`** 键（Kubernetes 的 Secret 名只能是 DNS-1123 小写形式，所以 token 放在 key 里；`cloudflare/secrets` 与 `faary/secrets` 是两个命名空间里各自独立的 Secret）。它由人在集群侧创建，不由本单元创建或回收，也不在 `prune_allowlist` 里（`--list-prune` 不会报告它）：

  ```bash
  kubectl create namespace cloudflare   # 首次 apply 前先建：apply.sh 的 server 预演要求命名空间已存在
  kubectl -n cloudflare create secret generic secrets --from-literal=cfTunnelToken='<tunnel token>'
  ```

- **Cloudflare 侧**（控制台，以后可换 Terraform）：Zero Trust → Networks → Tunnels 建 tunnel → Public Hostname `temporal.faary.ai` → `HTTP http://temporal-web.faary.svc.cluster.local:8080` → Access 建 Self-hosted 应用 + Allow 策略（2~5 个开发者邮箱）+ 登录方式启用 One-time PIN。
- **访问链**：浏览器 → Cloudflare（Access 登录）→ cloudflared（出站隧道）→ ClusterIP。`temporal-web` 自身不配 auth、不开 `web.ingress`；集群内没有 NetworkPolicy 限制。
- **第二个入口（2026-12-02）**：`facilities` 的内部运维站点也经同一批 connector 转发，目标是 `site.facilities.svc.cluster.local:3000`（HTTP），集群内不再有 NetworkPolicy 限制。Cloudflare 侧的 Public Hostname 与 Access 仍需手工添加，加之前外部访问不到。
- **代价/前提**：`faary.ai` 的 zone 必须已托管在 Cloudflare；节点要能出网（NAT Gateway，TCP/UDP 7844、TCP 443 回退）；流量在 Cloudflare 边缘解密，UI 里的 workflow history（含会话内容）会经过第三方；Cloudflare 故障时 UI 不可达。

细节、验证记录与取舍见 [note](.agents/notes/implemented/feature/2026-11-29-add-cloudflare-tunnel.md)。

### `facilities` 单元：持久化 Valkey、内部运维站点、文档渲染与监控

`namespaces/facilities/` 是开发期工具单元（`managed-by: facilities`、独立 `apply.sh`）：单副本 StatefulSet `stateful-valkey`（无密码、AOF + 1Gi PVC，governing Service `stateful-valkey-headless`）提供调试用键值空间，数据跨 Pod 重建保留，对外仍用 ClusterIP Service `valkey:6379`；2026-12-10 起它取代了原先无持久化的 Deployment；2026-12-02 起同目录还有内部开发人员用的运维站点 `site`（Deployment + ClusterIP Service `site:3000`），提供 Valkey 可编辑键的读写界面（0.0.16 起白名单为 33 个键，并对登记了 schema 的键做格式校验）；2026-12-08 起从 `faary` 迁来的无状态文档渲染服务 `gotenberg` 也属于这个单元（Deployment + ClusterIP Service `gotenberg:3000`），只供 `faary` 的 `tools` / `website` 调用；2026-12-15 起同目录还有 Helm 管理的集群监控栈 `kube-prometheus-stack`（见下文）。

- **为什么不用 `development` 的 Valkey**：那个实例是本地开发的共享依赖（PVC + AOF + 密码），调试却经常发生在线上集群，那里没有 `development` 单元；把调试数据写进共享实例也会污染它。
- **镜像**：`valkey/valkey:9-trixie`（与 `development` 同 tag），tag 记录见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)。
- **资源**：`requests` `cpu: 100m` / `memory: 64Mi`，`limits` `memory: 128Mi`（AOF 重写会 fork 子进程，留出 headroom；CPU 不设 limit）；`--maxmemory 48mb` 让数据面留在容器上限之下，写满时写入返回 OOM 错误，而不是把容器 OOMKill。
- **持久化、无密码**：单副本 StatefulSet `stateful-valkey`，AOF（`--appendfsync everysec`）写到 `/data` 的 1Gi PVC（`volumeClaimTemplates`）；不写 `storageClassName`，依赖集群默认 StorageClass——EKS 用顶层 `cluster/` 里手动 apply 的 `ebs-gp3`，本地 orbstack 用自带的 `local-path`。Pod 重建、滚动更新与节点漂移后数据仍在；删除 StatefulSet 不删 PVC，要清空数据须手工删 `data-stateful-valkey-0`。无密码，任何能访问该命名空间的 Pod 都能读写；2026-12-01 起它承载 `agent-worker-dispatcher` 的 system prompt 动态配置（0.0.9 起由 dispatcher 的 `USE_FACILITIES=true` 启用；0.0.17 起内容覆盖对**所有**会话生效、不再要求 developer，0.0.11 起还包括 dispatcher / guest 的 think level 覆盖），0.0.20 起 worker 子任务也读 `override:worker-*`——能写这些键就等于能改线上 prompt，不要放凭据或用户真实数据。
- **访问**：集群内 `valkey.facilities.svc.cluster.local:6379`（在 `facilities` 里可简写 `valkey:6379`）；本机 `kubectl -n facilities port-forward svc/valkey 6379:6379`。消费方在别的命名空间时要写成 `<Service>.<Namespace>`（如 `valkey.facilities`）或 FQDN；当前消费方是 `faary` 的 `agent-worker-activities`（`FACILITIES_REDIS_HOST=valkey.facilities`，见上文 worker 一节）；0.0.6 起 facilities 里还存放 `dispatcher` 的 system prompt 动态配置，0.0.9 起 dispatcher 用 `USE_FACILITIES=true` 启用这些覆盖（0.0.17 起内容覆盖对所有会话生效），0.0.11 起 guest 也开同一开关读取 `override:guest-think`（0.0.17 起还包括 `override:guest-instructions`）；Redis 地址仍然只注入 activities（dispatcher / guest 经 activities 读写）。
- **`stateful-valkey` 与访问入口（2026-12-10 起）**：StatefulSet `stateful-valkey` 的 governing headless Service 是 `stateful-valkey-headless`（稳定标识 `stateful-valkey-0.stateful-valkey-headless.facilities.svc.cluster.local`）；对外入口仍是 ClusterIP Service `valkey:6379`，它的 selector 指向 `stateful-valkey` 的 Pod。`faary` 的 `FACILITIES_REDIS_HOST=valkey.facilities` 与站点 `REDIS_URL=redis://valkey:6379` 都不需要改，自动落到持久化实例。原先无持久化的 Deployment `valkey` 与 Service `stateful-valkey` 已从清单删除；旧 Deployment 里的数据不会自动迁移，先按 [note](.agents/notes/implemented/feature/2026-12-10-add-facilities-stateful-valkey.md) 用 MIGRATE 复制，再删旧对象（`apply.sh --list-prune` 会把它们列出来）。本机 `kubectl -n facilities port-forward svc/valkey 6379:6379`。
- **`site`（内部运维站点）**：单副本 Deployment `site` + ClusterIP Service `site:3000`，镜像 `facilities/site`（vinext 打包的 Next.js 站点，tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)），容器监听 `3000`，只注入 `REDIS_URL=redis://valkey:6379`（同命名空间短名；facilities 的 Valkey 无密码，URL 里没有认证段）；不需要 Secret、不挂卷。首页有两个功能入口：Redis 配置编辑器与 Grafana 监控卡片（0.0.13 起，新标签页打开 `https://eks-board.faary.ai`，链接硬编码在应用首页；该域名的 Cloudflare 路由不在本仓库，EKS 监控栈尚未安装）。Redis 配置编辑器的可编辑键白名单在应用仓库里，0.0.16 起为 33 个键——`override:dispatcher-instructions`（`faary` 的 dispatcher system prompt）、`override:guest-instructions`（游客对话系统的 system prompt）、`override:dispatcher-think` / `override:guest-think`（dispatcher / 游客对话的思考深度）、`override:worker-instructions` / `override:worker-think`（dispatcher 派发的 worker 子任务 agent 的 system prompt 与思考深度；读取方是 `xxx.agent` 的 `WorkerWorkflow`，worker 0.0.20 起生效）、`override:crontab-instructions`（定时任务相关 instructions 覆盖，读取方是 `xxx.agent` 的 `CrontabContext`，worker 0.0.25 起生效；site 0.0.12 起可编辑）、`override:memory-card-instructions`（MemoryCard 指令覆盖，读取方是 `xxx.agent` 的 `MemoryCardContext`（dispatcher / worker），worker 0.0.34 起生效；site 0.0.14 起可编辑）、12 组 skill（含 `account-launch` 从零起号、`post-writing` 帖子创作、`tiktok-live-shopping` 美区直播带货与 `video-analysis` 视频分析）各自的 description / instructions 覆盖（读取方都是 worker 内置技能：`post-writing` worker 0.0.20 起生效，`tiktok-live-shopping` worker 0.0.23 起生效，`account-launch` worker 0.0.48 起生效，`video-analysis` worker 0.0.61 起生效），以及 `config:developer-list`；登记了 zod schema 的键在保存前与写入前各校验一次——`config:developer-list` 要求 JSON 整数数组，三个 think 键要求 JSON 字符串且取值为 `off` / `low` / `medium` / `high` / `max`（例如 `"high"`），未登记 schema 的键仍按任意文本放行。`faary` 的 worker 0.0.12 起读取 dispatcher / guest 两个 think 键并按 JSON 解析，与站点的 JSON 字符串要求一致；0.0.13 修复 `create_chat_options` activity 未声明 async 后动态覆盖才真正生效（0.0.11 会回退 `THINK_LEVEL`），0.0.20 起 worker 子任务也读 `override:worker-*`，见上文 worker 一节。后续监控 / 发布 / 日志模块接进同一站点。
- **站点入口**：集群内没有 NetworkPolicy 限制，任何 Pod 都能访问 3000；对外要在 Cloudflare Tunnel 给同一个 tunnel 加一条 Public Hostname `HTTP http://site.facilities.svc.cluster.local:3000` 并配 Cloudflare Access（远端管理，不在本仓库）——站点本身没有登录，且能改写 Valkey。本机调试用 `kubectl -n facilities port-forward svc/site 8080:3000`。
- **以 nonroot 运行**：镜像以 nonroot 运行，清单再加 `runAsNonRoot: true`、`allowPrivilegeEscalation: false` 与 `capabilities.drop: [ALL]`；`3000` 是非特权端口，不需要 `NET_BIND_SERVICE`。`readOnlyRootFilesystem` 暂不设——还没确认 vinext 运行期是否写缓存，需要时先验证再开。
- **`gotenberg`（文档渲染，2026-12-08 从 `faary` 迁来）**：单副本 Deployment `gotenberg` + ClusterIP Service `gotenberg:3000`，镜像 `gotenberg/gotenberg`（tag 见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)，探针 `GET /health:3000`），无持久化、无 Secret，渲染在进程内完成。调用方是 `faary` 的 `tools` 与 `website`，`GOTENBERG_URL` 写 `http://gotenberg.facilities:3000`（跨命名空间短名，解析成 `gotenberg.facilities.svc.cluster.local`，与 `valkey.facilities` 同一写法）。集群内没有 NetworkPolicy 限制，任何 Pod 都能访问 3000；不经 cloudflared 对外暴露。迁移顺序：先 `./namespaces/facilities/apply.sh` 建出新服务，再 `./namespaces/faary/apply.sh` 切 `GOTENBERG_URL`（`apply.sh` 不删对象，`faary` 里的旧 Deployment/Service 会继续存在），验证渲染正常后用 `./namespaces/faary/apply.sh --list-prune` 找到旧对象、人确认后手工删除。
- **`kube-prometheus-stack`（集群监控，2026-12-15 起）**：Helm release `kube-prometheus-stack`（chart `96.2.2` / appVersion `v0.95.2`，版本记录见 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)），values 是 [`kube-prometheus-stack-values.yaml`](namespaces/facilities/kube-prometheus-stack-values.yaml)；**不经 kustomize / `apply.sh`**；本地 OrbStack 已安装（叠加了 OrbStack override），**EKS 尚未安装**。单副本 Prometheus（7d / 8GiB retention、10Gi PVC）、Alertmanager（72h、1Gi PVC）、Grafana（StatefulSet、2Gi PVC；关闭 Grafana 登录表单、匿名角色 Admin，用户侧鉴权交给 Cloudflare Access；Basic Auth 保留给 sidecar 调 reload API）、kube-state-metrics 与每节点一个 node-exporter；关掉 EKS 不提供的 etcd / controller-manager / scheduler / kube-proxy 抓取，保留 apiserver、kubelet/cAdvisor、CoreDNS 与默认告警规则（Alertmanager 发到 `null` receiver）。所有 PVC 不写 `storageClassName`，依赖顶层 `cluster/` 的默认 StorageClass；Helm 安装 CRD（CRD 是集群级对象、不归 `apply.sh` 管，`helm upgrade` 不会升级 CRD）。三个 UI 都是 ClusterIP、不开 Ingress，本机用 `kubectl -n facilities port-forward` 访问。安装命令写在 values 文件头（`helm upgrade --install kube-prometheus-stack kube-prometheus-stack --repo https://prometheus-community.github.io/helm-charts --version 96.2.2 -n facilities -f namespaces/facilities/kube-prometheus-stack-values.yaml`）；本地 OrbStack 的 kubelet `/metrics/cadvisor` 不暴露容器指标，本地安装/升级要再叠加 [`kube-prometheus-stack-values.orbstack.yaml`](namespaces/facilities/kube-prometheus-stack-values.orbstack.yaml)（启用 `/metrics/resource`，并补上 stock 仪表盘所需的 `metrics_path` / `image` 标签；EKS 不要叠加）。按应用边界只由人确认后执行，安装前先有 `facilities` 命名空间与默认 StorageClass。细节见 [kube-prometheus-stack note](.agents/notes/implemented/feature/2026-12-15-add-facilities-kube-prometheus-stack.md)。
- **应用**：不属于 `development`，按下面的应用边界只由人确认后执行。EKS 上先手动应用顶层默认 StorageClass（`kubectl apply -k cluster`；本地 orbstack 用自带的 `local-path`，跳过这步）。首次还需要先建命名空间——`apply.sh` 的 server dry-run 预演要求它已存在：

  ```bash
  kubectl create namespace facilities
  ./namespaces/facilities/apply.sh
  ```

Valkey 与站点的细节、取舍与只读校验记录见 [valkey note](.agents/notes/implemented/feature/2026-12-01-add-facilities-valkey.md)、[persistent valkey note](.agents/notes/implemented/feature/2026-12-10-add-facilities-stateful-valkey.md) 与 [site note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md)；`gotenberg` 迁来的原因、网络策略与迁移顺序见 [move note](.agents/notes/implemented/architecture/2026-12-08-move-faary-gotenberg-to-facilities.md)；`kube-prometheus-stack` 的版本、抓取项取舍与安装前提见 [kube-prometheus-stack note](.agents/notes/implemented/feature/2026-12-15-add-facilities-kube-prometheus-stack.md)。

### 每个命名空间自带的 `apply.sh`

`namespaces/<ns>/apply.sh` 把上面那条命令固化下来：只 apply、不删除，并把“先预演、再确认”设为默认：

```bash
./namespaces/faary/apply.sh                # server dry-run 预演 → 确认 → apply
./namespaces/faary/apply.sh --dry-run      # 只预演
./namespaces/faary/apply.sh --context <name> --dry-run  # 指定 kubectl context 后只预演
./namespaces/faary/apply.sh --list-prune   # 只列出“配置里已没有”的对象，不修改
./namespaces/faary/apply.sh --yes          # 跳过确认（脚本 / CI 用）
```

命名空间名由脚本所在目录决定，没有 `-n` 覆盖入口。执行前它会校验 `kustomization.yaml` 的 `managed-by` 值等于目录名，再以 `-n <ns>` 应用：否则单元里的工作负载会落到 kubectl 的默认命名空间，`--list-prune` 也会在错误的命名空间里列举对象。`--` 之后的参数原样透传给 `kubectl apply`，但 `--prune` / `--prune-allowlist` 会被拒绝。

`--context <name>` 指定本次调用使用哪个 kubectl context，默认沿用 kubectl 的当前 context。它同时作用于 server dry-run、apply 与 `--list-prune` 的集群读取——三者必须落在同一个集群上；名字不存在时脚本在预演前用 `kubectl config get-contexts`（只读 kubeconfig）报错退出。`--` 之后透传 `--context` 会被拒绝，要写在 `--` 之前。

apply 输出的状态词（每行末尾的 `unchanged` / `configured` / `created`）由脚本逐行上色：`unchanged` 绿色，`configured` / `replaced` 红色，`created` 黄色，预演时的 `(server dry run)` 后缀原样保留；上色不缓冲，处理到一行就打印一行。资源名不对齐到同一宽度——对齐需要缓冲到 apply 结束才能输出，选择了实时显示。只有 stdout 是终端且未设置 `NO_COLOR` 时才上色；管道进文件或 CI 时不带 ANSI 码，输出与 kubectl 原生输出完全一致。预演与真实 apply 同一套处理。决策记录：[note](.agents/notes/implemented/process/2026-12-17-apply-sh-color-apply-output.md)。

`--list-prune` 的判定：集群里带 `managed-by=<ns>` 标签、类型属于脚本里的 `prune_allowlist`、且不出现在本次 `kubectl kustomize` 渲染结果里的对象。它只按标签匹配，不区分对象是否由 apply 创建；输出后需要人确认，再手工 `kubectl delete`。

`prune_allowlist` 只是“看哪些类型”的范围（起步为 `core/v1/Namespace`；`development` 另有 `core/v1/Service`、`apps/v1/StatefulSet`，`faary` 另有 `networking.k8s.io/v1/NetworkPolicy` 与 `apps/v1/Deployment`，`cloudflare` 另有 `core/v1/ServiceAccount`、`apps/v1/Deployment`、`policy/v1/PodDisruptionBudget`，`facilities` 另有 `core/v1/Service`、`apps/v1/Deployment`、`apps/v1/StatefulSet`、`networking.k8s.io/v1/NetworkPolicy`）。漏列只会少报候选；新增资源类型时记得补一行。2026-12-08 全部 NetworkPolicy 从清单移除后，两个单元仍保留该类型，用来让 `--list-prune` 列出集群里残留的旧策略，供人确认后手工删除。

### 顶层 `cluster/`：集群级对象（默认 StorageClass）

`cluster/` 不是命名空间单元：它存放集群级对象，不属于任何命名空间，没有 `apply.sh`、不带 `managed-by` 标签，也不参与上面的批量循环；由人手动应用：

```bash
kubectl apply -k cluster
```

当前只有 [`default-storageclass.yaml`](cluster/default-storageclass.yaml)：`StorageClass ebs-gp3`，通过 `storageclass.kubernetes.io/is-default-class: "true"` 设为集群默认，provisioner 是 EKS Auto Mode 的 `ebs.csi.eks.amazonaws.com`（gp3、加密、`WaitForFirstConsumer`、只调度到 Auto 节点）。EKS Auto Mode 不会自动创建 StorageClass，而集群原有的 `gp2` 用的是已移除的 in-tree provisioner `kubernetes.io/aws-ebs`，不能供应卷；没有默认 SC 时，不写 `storageClassName` 的 PVC 无法调度。`facilities` 的 `stateful-valkey` 就依赖这个默认 SC，因此清单里不再写 `storageClassName`。

默认 SC 放顶层而不是 `namespaces/facilities/`：它被所有命名空间共享，放进命名空间单元会混入该单元的回收边界；本地 orbstack 也没有该 CSI 驱动。本地集群用自带的 `local-path` 默认 SC，不要应用 `cluster/`。

## 应用边界（非 `development` 不自动 apply）

**只有 `development` 单元可以在自动流程 / 无人值守的情况下 apply。** 涉及任何非 `development` 命名空间（当前 `faary`、`cloudflare`、`facilities`）的对象都不得自动 apply：

- `faary` 与 `cloudflare` 依赖线上环境与集群外的东西（Aurora、两个命名空间各自的 Secret `secrets`、Cloudflare tunnel、域名与证书），依赖没就绪时 apply 只会把半成品写进线上；`facilities` 的依赖都在单元内，但它不是 `development` 单元，规则按单元判定；
- agent / CI / 脚本都不执行 `kubectl apply -k namespaces/<ns>` 或 `apply.sh --yes`，只由人在明确要求后确认执行；`faary`、`cloudflare` 与 `facilities` 的 `apply.sh` 运行时会打印这条提示；
- 只读校验不受限制：`kubectl diff -k`、`apply.sh --dry-run`、`apply.sh --list-prune`、`helm template` 可以随时跑；
- `faary` 的 Temporal 由 Helm 管理，`helm upgrade --install` 同属线上操作，按同一规则只给命令、等人工执行。

`facilities` 虽然也只依赖单元内资源（没有 Secret；唯一的 PVC 由 `stateful-valkey` 的 `volumeClaimTemplates` 动态创建，依赖顶层 `cluster/` 里手动 apply 的默认 StorageClass），但它不是 `development` 单元，规则按单元而不是按依赖判定，因此同样不自动 apply；需要时由人单独执行 `./namespaces/facilities/apply.sh`。`development` 例外是因为它的依赖（PostgreSQL、Valkey、Temporal）全在同一单元内，不依赖任何线上环境。决策记录：[note](.agents/notes/implemented/process/2026-11-29-no-auto-apply-non-development.md)。

## 约定

- 只用声明式 YAML，`apiVersion` / `kind` 显式书写，缩进 2 空格。
- 上述约定的唯一例外是 Temporal：`development` 与 `faary` 各有一份入库的 Helm values（两份都已安装：`development` 是本地集群，`faary` 是线上），由 Helm release `temporal` 管理，不进 `kustomization.yaml`，`apply.sh` 既不创建也不删除它们；新增类似例外要单独决策并写 note。
- 目录名与其中对象的 `metadata.name` 一致，统一 kebab-case。
- 一个目录 = 一个可独立 apply 的单元，目录内用 `kustomization.yaml` 的 `resources` 显式列出资源，不依赖隐式加载。
- 命名空间级对象不写 `metadata.namespace`，由应用方（`-n`、overlay 或 CD 控制器）决定。
- 每个 `namespaces/<ns>/kustomization.yaml` 都带 `labels` 转换器注入 `managed-by: <ns>`（`includeSelectors: false`），值等于该目录的命名空间名；目录内**所有**资源，包括日后新增的 YAML，自动带上该标签。这是该标签的唯一来源：不要在单个 YAML 里重复手写，也不要写成别的值。顶层 `cluster/` 不是命名空间单元，不注入该标签。
- 目录名、对象名、`managed-by` 值三者一致。值写错成别的命名空间，`--list-prune` 就匹配不到这些对象，候选列表会为空。
- 一个目录里的资源只属于该命名空间，不跨目录放置：标签表达的是“由哪个命名空间单元管理”，放错目录的对象带错标签，`--list-prune` 同样看不见它。
- 每个 `namespaces/<ns>/` 自带 `apply.sh`：命名空间名取自目录名，`prune_allowlist` 声明 `--list-prune` 检查的类型；新增类型时只改对应单元的脚本。
- `development` 是开发者本地环境的便捷工程，只在开发者本机/本地集群应用；生产环境只应用业务单元（`faary`），任何自动化流程都不应把 `development` 纳入生产发布。
- 非命名空间目录 `cluster/` 存放 StorageClass 等集群级对象：没有命名空间名，因此不注入 `managed-by`、不配 `apply.sh`、不参与 `namespaces/*/apply.sh` 的批量循环与 `--list-prune`，由人手动 `kubectl apply -k cluster`。
- 只依赖 `kubectl` 自带的 Kustomize（v1.27+），不引入额外渲染工具。
- 清单注释只写当前配置、前提与失败模式；不要写“哪个版本改了什么”，tag 与版本历史统一记在 [`IMAGE_TAG_HISTORY.md`](IMAGE_TAG_HISTORY.md)，决策见 `.agents/notes/`。

## 新增一个命名空间

复制 `namespaces/faary/`，把目录名、`namespace.yaml` 的 `metadata.name` 与 `app.kubernetes.io/name`、以及 `kustomization.yaml` 里的 `managed-by` 值，全部改成新命名空间名。四处漏改一处，标签与候选范围就会落错位。目录里的 `apply.sh` 不用改——命名空间名取自目录名，要改的只是它那份 `prune_allowlist`：按新单元实际会创建的类型补足。

首次 apply 时集群里还没有这个命名空间：`apply.sh` 的 server dry-run 预演会报 `namespaces "<ns>" not found`（预演不落盘，命名空间内对象无法通过校验），先 `kubectl create namespace <ns>`（或 `kubectl apply -f namespaces/<ns>/namespace.yaml`）一次，之后的预演与 apply 都正常。

## 变更与决策

结构性决策、被否决的方案记录在 [`.agents/notes/`](.agents/notes/README.md)：实现前写 `proposed/`，落地后转 `implemented/`。改动行为、布局、流程或配置格式时，同一变更内必须附带对应 note。
