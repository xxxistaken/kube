# Agent Note: faary 的 account / message / tools 三个业务服务

Status: implemented

## Problem

`faary` 命名空间此前只有 Temporal 与四个 `agent-worker` 进程（同一镜像、不同 `command`、只做出站连接）。用户要求把 `account` / `message` / `tools` 三个 Go 服务部署进来：每个服务一组 Deployment + Service，Service 直接暴露 HTTP `8000`（`HTTP_ADDR=:8000`）与 gRPC `50050`（`GRPC_ADDR=:50050`）两个端口，凭据全部从同命名空间 Secret `secrets` 注入，并在 Pod 启动前用**同一镜像**里的迁移工具把数据库迁移跑一遍。

如果不入库，镜像地址、Service 名与端口、每个服务读取的环境变量名、以及它们分别对应 Secret 的哪个键，就会散落在三个应用仓库的本地部署文档里；服务间引用（现有 `agent-bridge` / `agent-worker-activities` 的 `MESSAGE_SERVICE=message:50050`）也没有可指向的 Service。

## Decision

`namespaces/faary/` 新增三份服务清单（每个文件包含一个 Deployment 和一个 Service）和一份 NetworkPolicy，并列入同目录 `kustomization.yaml` 的 `resources`：

| 文件 / 对象名 | 镜像（`783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/`） | Service 端口 |
| --- | --- | --- |
| `account.yaml` | `account` | `8000` → `http`、`50050` → `grpc` |
| `message.yaml` | `message` | `8000` → `http`、`50050` → `grpc` |
| `tools.yaml` | `tools` | `8000` → `http`、`50050` → `grpc` |

镜像 tag 只记在 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)，本 note 不维护第二份（当前值以清单与该文件为准）。

三个服务在各自的常规 ClusterIP Service 之外，还各有一个 headless Service（`account-headless` / `message-headless` / `tools-headless`，同一份清单 `headless-services.yaml`，`clusterIP: None`），2026-12-01 新增，供需要按 Pod 粒度寻址的 gRPC 客户端做客户端负载均衡；常规 Service 的名称与端口不变，见 [headless note](../architecture/2026-12-01-add-faary-headless-services.md)。

四条共同约定：

1. **入口**：镜像自带 ENTRYPOINT（`/usr/local/bin/account-server` / `message-server` / `tools-server`），主容器不覆盖 `command`，也不写 `args`。
2. **Service 名与端口**：Service 分别命名为 `account`、`message`、`tools`，与既有 `MESSAGE_SERVICE=message:50050` 引用一致（2026-12-01 起两个 worker 的 `MESSAGE_SERVICE` 改指 headless 的 `message-headless:50050`，这三个常规 Service 仍保留）。Service 直接暴露容器监听的两个端口：`8000` 映射到容器 `http`，`50050` 映射到容器 `grpc`，供集群内服务间调用（现有 `agent-bridge` 与 `agent-worker-activities` 就在用 `message:50050`）。两个端口都加了名字，Service 的 `targetPort` 按名字引用，不重复写数字。
3. **健康检查**：三个镜像的 HTTP 端口都提供 `GET /healthz`（进程存活）与 `GET /readyz`（DB 可用），因此主容器配 `livenessProbe` / `readinessProbe`，都打 `http` 端口。
4. **入站网络**：新增 `services-networkpolicy.yaml`（NetworkPolicy `services-allow-cloudflared`），用 `matchExpressions` 选中 `app.kubernetes.io/name in (account, message, tools)` 的三个 Pod，只放行 `cloudflare` 命名空间到 TCP `8000`、`faary` 命名空间到 TCP `8000` / `50050`。NetworkPolicy 选中即隔离，其他命名空间的入站默认拒绝；kubelet 探针与 `kubectl port-forward` 按语义始终允许，且只有 VPC CNI 开启 network policy 后才真正生效。

其余取值：`replicas: 1`（内部测试阶段，扩容只改这一行）；`ClusterIP`；`imagePullPolicy: IfNotPresent`（ECR 拉取权限在节点侧，清单不放 `imagePullSecrets`）；Pod 级 `seccompProfile: RuntimeDefault`，容器级 `allowPrivilegeEscalation: false` + drop `ALL`；请求 `100m` / `128Mi`、`limits.memory: 512Mi`。标签只用 `app.kubernetes.io/name`（选中器）、`part-of: faary`、`component: api`；`managed-by` 仍由 Kustomization 注入。

### 环境变量

三个服务注入同一组“公共”变量（按用户指定，即使某些服务当前不读取也照配）：

| 变量 | 来源 |
| --- | --- |
| `DATABASE_URL` | 各服务自己的 URI 键：`secretKeyRef secrets/rdsFaaryAccountUri` / `rdsFaaryMessageUri` / `rdsFaaryToolsUri`（2026-11-30 起按服务拆库，见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)） |
| `HTTP_ADDR` | 字面量 `:8000` |
| `GRPC_ADDR` | 字面量 `:50050` |
| `APP_ENV` | 字面量 `production` |
| `GRPC_AUTH_TOKEN` | 各服务自己的 token 键：`secretKeyRef secrets/grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools`（2026-11-30 新增，见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)） |
| `CODE_HASH_KEY`（仅 `account`） | `secretKeyRef secrets/faaryAccountCodeHashKey`（2026-11-30 新增） |
| `GRPC_CLIENT_TOKEN`（仅 `message`） | `secretKeyRef secrets/grpcTokenFaaryAccount`——`message` 调 `account` 的 gRPC 客户端 token（2026-11-30 新增，与 account 服务端 `GRPC_AUTH_TOKEN` 同一个键） |
| `ACCOUNT_GRPC_ADDR`（仅 `message`） | 字面量 `dns:///account-headless:50050`（2026-11-30 新增 `account:50050`，2026-12-01 改为 headless 地址）；同批加 `ACCOUNT_STUB_ENABLED=false` 关掉内置 account stub |
| `WEBSITE_URL`（仅 `message`） | 字面量 `https://faary.ai`（2026-11-30 以占位域名新增，2026-12-01 改为品牌正式域名；production 必填） |
| `DEV_RESET_COMMAND_ENABLED`（仅 `message`） | 字面量 `true`（2026-12-04 新增，生产也开启开发用 reset 命令，由人确认） |
| `SENDBLUE_API_KEY_ID` / `SENDBLUE_API_SECRET_KEY` / `SENDBLUE_FROM_NUMBER` / `SENDBLUE_SIGNING_SECRET` | `secrets/sendBlueApiKeyId` / `sendBlueApiKeySecret` / `sendBlueFromNumber` / `sendBlueSigningSecret` |
| `WHATSAPP_TOKEN` / `WHATSAPP_PHONE_NUMBER_ID` / `WHATSAPP_APP_SECRET` / `WHATSAPP_VERIFY_TOKEN` | `secrets/whatsAppToken` / `whatsAppPhoneNumberId` / `whatsAppAppSecret` / `whatsAppVerifyToken` |

`tools` 额外注入 8 项 TikTok / Instagram 配置：`TIKTOK_CLIENT_KEY` / `TIKTOK_CLIENT_SECRET` / `TIKTOK_REDIRECT_URI` / `CREDENTIAL_ENCRYPTION_KEY` / `INSTAGRAM_APP_ID` / `INSTAGRAM_APP_SECRET` / `INSTAGRAM_REDIRECT_URI` / `INSTAGRAM_CONFIG_ID`，分别引用 `secrets/tiktokClientKey` / `tiktokClientSecret` / `tiktokRedirectUri` / `tiktokCredentialEncryptionKey` / `instagramAppId` / `instagramAppSecret` / `instagramRedirectUri` / `instagramConfigId`。注：前三项 TikTok Developer 授权配置已于 2026-12-23 移除（见 [remove-tools-tiktok-developer-oauth-env](../../simplification/2026-12-23-remove-tools-tiktok-developer-oauth-env.md)），现注入 5 项。

2026-12-04 起 `tools` 另注入 FastMoss 接入：`FASTMOSS_API_KEY` 引用 `secrets/fastmossApiKey`（FastMoss 开放平台，TikTok 电商数据），`FASTMOSS_CACHE_TTL=1m` 为清单固定值，表示接口结果的进程内缓存时长；同轮 `message` 新增 `DEV_RESET_COMMAND_ENABLED=true`。见 [服务镜像与 FastMoss / dev-reset note](2026-12-04-bump-faary-services-fastmoss-dev-reset.md)。

### init 容器迁移

三个 Deployment 的 Pod 都有一个 `migrate` init 容器，**使用与主容器相同的应用镜像**；`command` 覆盖镜像 ENTRYPOINT，指向镜像内的 `/usr/local/bin/migrate`：

```yaml
command:
  - /usr/local/bin/migrate
  - -direction
  - up
```

`-direction up` 是镜像内 `cmd/migrate` 的 flag；迁移目录由镜像 ENV `MIGRATIONS_DIR=/app/migrations` 决定，所以 init 仍只需要 `DATABASE_URL`。init 容器只注入 `DATABASE_URL`（该服务自己的 `rdsFaary*Uri` 键），不注入公共变量，也没有探针与端口。迁移在应用容器启动前完成；Pod 重启（含扩容、滚动更新）会再跑一次，已是最新版本时由迁移工具的 `no change` 处理。

## 已知限制（上线前必须核对）

下面是与本仓库能看到的应用代码仍然存在的冲突；这里记录现状，避免把“清单已写好”误当成“可以直接 apply”：

1. **`APP_ENV=production` 的必填变量与 `account` 的 SMS adapter**。当前源码在 production 下会校验：`account` 需要 `GRPC_AUTH_TOKEN`、`CODE_HASH_KEY`，且 `SMS_STUB_ENABLED` 必须为 false；`message` 需要 `GRPC_AUTH_TOKEN`、`GRPC_CLIENT_TOKEN`、`WEBSITE_URL`；`tools` 需要 `GRPC_AUTH_TOKEN`。`GRPC_AUTH_TOKEN` 已于 2026-11-30 补齐（三个服务各引用自己的 `secrets/grpcTokenFaary*` 键），`account` 的 `CODE_HASH_KEY` 也已于同日由 `secrets/faaryAccountCodeHashKey` 注入，`message` 的 `GRPC_CLIENT_TOKEN` 也于同日注入（`secrets/grpcTokenFaaryAccount`，配 `ACCOUNT_GRPC_ADDR=dns:///account-headless:50050`，2026-12-01 由 `account:50050` 改来，见 [headless Service note](../architecture/2026-12-01-add-faary-headless-services.md)），见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)；`message` 的 `WEBSITE_URL` 也已于同日注入，并在 2026-12-01 由占位域名改为品牌正式域名 `https://faary.ai`。至此三个服务在 production 下校验的必填变量都已注入，配置校验不再缺项；但 `account` 的 `SMS_STUB_ENABLED=false` 仍会走到“没有 production SMS adapter”的硬错误，等于该服务目前仍无法以 production 模式运行，需要应用侧或镜像侧先解决。
此前记录的“三个服务共用同一个 `faary` 库、迁移工具共用 `schema_migrations` 表”冲突已在 2026-11-30 消除：每个服务改用独立库与登录用户（`faary_account` / `faary_message` / `faary_tools`），见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)。

## Alternatives considered

- **Service 端口用 `80` → 容器 `8000` 的映射**：外部消费方用惯常的 `80`，容器不用改监听端口；但用户明确更正为“暴露 grpc 50050 与 http 8000 两个端口”，且 `8000` 与容器监听端口一致、少一层映射。落选。
- **NetworkPolicy 只写 cloudflare → 8000、不放行同命名空间**：策略会切断 `agent-bridge` / `agent-worker-activities` → `message:50050` 等既有服务间调用。落选。
- **不写 NetworkPolicy**：默认全放行，cloudflare 本来就能访问；但用户要求像 `temporal-web-allow-cloudflared` 一样显式收口，且以后开默认拒绝时不会漏掉这三个服务。落选。
- **每个服务一个 NetworkPolicy**：三份几乎相同的规则，改端口要改三处；一个策略用 `matchExpressions` 选中三个 Pod 足够。落选。
- **只给实际消费方注入对应变量**（`message` 才要 SendBlue/WhatsApp，`tools` 才要 TikTok/Instagram）：更贴合最小暴露，但用户明确列出“每个服务都需要”的公共变量，且统一注入让三个服务保持同一套部署模板。落选。
- **每个服务拆成 `-deployment.yaml` + `-service.yaml` 两个文件**：与目录里既有的 `*-deployment.yaml` 命名一致，但三对对象本来一起改、一起 review，拆开只会多三个文件。落选：一个服务一个文件。
- **迁移改用独立 Job / Helm hook**：可以只跑一次，但要额外保证“Job 完成后再滚动 Deployment”，否则应用可能先于迁移启动；用户也明确要求 init 容器。落选：init 容器提供强顺序，重复执行由迁移工具兜底。
- **用 `args` 覆盖迁移入口**：`args` 追加在镜像 ENTRYPOINT 之后，而这几个镜像的 ENTRYPOINT 是应用 server，会跑错入口；必须用 `command` 整体覆盖（用户也明确要求 `command`）。落选。
- **保留 golang-migrate CLI 的 `-path /app/migrations up`**：与镜像实际提供的 `cmd/migrate` 不符（只认 `-direction`，迁移目录来自 `MIGRATIONS_DIR`），init 会以 `flag provided but not defined: -path` 退出。落选：改为 `-direction up`。
- **不加探针**：与四个 `agent-worker` 的“无 HTTP 健康端口”先例一致；但这三个服务都确实提供 `/healthz` 与 `/readyz`，探针能让滚动更新和 DB 故障时的行为更可控。落选。

## Consequences

- 三个服务首次有了集群内的稳定名字与端口：`account:8000` / `message:8000` / `tools:8000`（HTTP）与 `:50050`（gRPC）；`agent-bridge` 既有的 `message:50050` 现在有 Service 可解析（2026-12-01 起两个 worker 改指 `message-headless:50050`）。
- 三个 Deployment 文件与公共环境变量高度重复；换镜像 tag、公共变量或 Secret 键名要改三处（`tools` 还要多改 8 项）。
- 按用户清单，`account` / `tools` 也会拿到 SendBlue/WhatsApp 凭据（目前不读取），扩大了这两个 Pod 里可见的 Secret 面；`APP_ENV=production` 下必填变量已齐，但 `account` 仍会因没有 production SMS adapter 而启动失败，见「已知限制」。
- `message` 的 `WEBSITE_URL` 现在是 `https://faary.ai`（2026-12-01 起；此前是占位域名 `https://example.com`）：域名变化要改清单并重新 apply（环境变量不热更新），否则回调/链接类功能会指向旧域名。
- 三个服务各持一个 gRPC token（`GRPC_AUTH_TOKEN`），换/轮换其中一个只影响对应服务；但环境变量不热更新，改 Secret 后要重启使用方。
- init 容器每次 Pod 启动都会跑迁移；迁移失败（数据库不可达、迁移 SQL 冲突）会让三个 Deployment 停在 `Init`，业务完全不可用。
- `apply.sh` 的 `prune_allowlist` 增加了 `core/v1/Service`：删除某个 Service 后 `--list-prune` 能把它列为回收候选（仍只列不删）。
- 三个服务的入站被收口到 `cloudflare:8000` 与 `faary` 内的 `8000` / `50050`；其他命名空间（除节点发起流量）一律拒绝。以后新增消费方要同步补规则，否则表现为连接超时。
- Cloudflare 侧仍需在 Tunnel 里配置指向 `account.faary.svc.cluster.local:8000` / `message…` / `tools…` 的 Public Hostname（远端管理，不在本仓库）；本清单只放行网络，不改 tunnel 路由。
- 该策略只有 VPC CNI 开启 network policy 后才生效，未开启时与其他 NetworkPolicy 一样被忽略。
- 仍未 apply：`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只能由人确认后执行 `./namespaces/faary/apply.sh`。

## Verification

2026-11-30：

- `kubectl kustomize namespaces/faary` 渲染出 Namespace、两个 NetworkPolicy（`services-allow-cloudflared` 与 `temporal-web-allow-cloudflared`）、三个 Service 与七个 Deployment（三个新服务 + 四个 `agent-worker`）；
- `kubectl create --dry-run=client -f <渲染结果>` 与 `kubectl apply --dry-run=server -n default -f <渲染结果>` 都通过（本地 OrbStack 集群没有 `faary` 命名空间，server dry-run 落在 `default`，只校验 API schema，未创建任何对象）；
- `init` 容器的 `command` 从 `-path /app/migrations up` 改为 `-direction up`（镜像内 `cmd/migrate` 只认该 flag，迁移目录由 `MIGRATIONS_DIR` 决定），重新渲染并用 client/server dry-run 校验通过；
- 把三个服务的 `DATABASE_URL` 从 `rdsFaaryUri` 改为各自的 `rdsFaary*Uri` 键后重新渲染，client dry-run 通过（2026-11-30，见 [RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)）；
- 给 `message` 主容器加 `WEBSITE_URL=https://example.com` 后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 把 `message` 的 `WEBSITE_URL` 从 `https://example.com` 改为 `https://faary.ai` 后重新渲染，client 与 server dry-run 通过（2026-12-01）；
- 给 `message` 主容器加 `GRPC_CLIENT_TOKEN`（`secrets/grpcTokenFaaryAccount`）与 `ACCOUNT_GRPC_ADDR=account:50050` 后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 给 `account` 主容器加 `CODE_HASH_KEY`（`secrets/faaryAccountCodeHashKey`）后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 给三个服务的公共环境变量加 `GRPC_AUTH_TOKEN`（分别取 `secrets/grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools`）、并把 `account` 的主容器与 init 迁移镜像升到 `account:0.0.2` 后重新渲染，client 与 server dry-run 通过（2026-11-30，见 [gRPC token note](2026-11-30-add-faary-grpc-auth-token.md)）；
- 2026-12-04 合并上游的镜像 bump（`account:0.0.4` / `message:0.0.7` / `tools:0.0.4` / `website:0.0.3`）与 FastMoss / dev-reset 变量后重新渲染：三处服务镜像与 `website` 均为新 tag，`FASTMOSS_API_KEY` 只出现在 `tools`、`DEV_RESET_COMMAND_ENABLED` 只出现在 `message`；client 与 server dry-run 通过（见 [note](2026-12-04-bump-faary-services-fastmoss-dev-reset.md)）；
- `bash -n namespaces/faary/apply.sh` 通过；
- **未在线上 apply，也未拉取镜像**：init 迁移能否跑通、`APP_ENV=production` 的配置校验，以及 NetworkPolicy 的实际拦截效果（依赖 CNI），都要在人工应用后才会暴露。首次应用建议先看 init 容器日志（`kubectl -n faary logs deploy/account -c migrate`，另两个同理），再看主容器日志。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
