# Agent Note: 在 faary 命名空间配置 agent-assets

Status: implemented

## Problem

agent 运行时需要把 Markdown 报告/计划与外部链接作为可长期引用的资产保存下来，不能继续塞进 worker 的临时文件或会话记录。对应的项目 `faary.ai/agent-assets`（独立的 Go 仓库）已经具备可部署形态：Go 写的 gRPC 服务，元数据与外部链接 URL 存 Postgres，Markdown 正文存 Cloudflare R2（0.0.4 起不再有内联阈值，见 [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)）；镜像 `faary/agent-assets` 与迁移镜像 `faary/agent-assets-migration` 已在 ECR（当前 tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）。

本仓库此前没有它的任何清单。同时用户在集群侧给 `faary/secrets` 补了 5 个键：`rdsAgentAssetsUri`（库 `agent_assets` 的连接串）、`grpcTokenAgentAssets`（gRPC Bearer token）与 `agentAssetsR2KeyId` / `agentAssetsR2AccessKey` / `agentAssetsR2Endpoint`（R2 的 S3 兼容凭据与 endpoint）。需要把这些键接进一个可在 `faary` 单元 apply 的工作负载。

要求：`agent-assets-migration` 作为 init 容器、`agent-assets` 作为实际服务；迁移 init 仿照 `agent-worker-activities` 的写法，但数据库 URI 用 `rdsAgentAssetsUri`。用户确认该服务不需要 ServiceAccount（R2 用 Secret 里的显式凭据），因此清单不指定 `serviceAccountName`。

## Decision

1. **新增 `namespaces/faary/agent-assets.yaml`**：一个 `Deployment`（`agent-assets`，`replicas: 1`，标签 `part-of: faary` / `component: api`）+ 一个 ClusterIP `Service`（只暴露 `grpc 50050`）。镜像自带 ENTRYPOINT（`/app/agent-assets`，distroless nonroot），主容器不覆盖 `command`；不写 `serviceAccountName`，Pod 使用命名空间的 `default`。
2. **init 容器跑迁移**：`migrate` 用 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-assets-migration`（当前 tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)；golang-migrate v4.20.1，ENTRYPOINT `migrate -path /migrations`），`args: [-database, $(RDS_AGENT_ASSETS_URI), up]`；环境变量 `RDS_AGENT_ASSETS_URI` 取 `secrets/rdsAgentAssetsUri`。变量名只用于 args 展开，迁移镜像本身不读它；这样与 `agent-worker-activities` 的 `RDS_AGENT_WORKER_URI` 写法一致。0.0.3 起含 `2_markdown_s3_only`（存量内联 Markdown 会让迁移失败，见 [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)），0.0.5 起还含 `3_short_asset_key`（把 `assets.key` 从 `uuid` 改成 `text`，要求 `assets` 表为空，见 [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)），0.0.6 起含 `4_video_preview`（只新建 `video_previews` 表，无数据前提，见 [0.0.11 升级 note](.agents/notes/implemented/feature/2026-12-25-upgrade-faary-agent-assets-video-preview.md)）。
3. **主容器环境变量**（键义见 [`SECRETS.md`](../../../../SECRETS.md)）：

| 变量 | 值 |
| --- | --- |
| `AGENT_ASSETS_GRPC_ADDR` | `:50050`（固定值） |
| `AGENT_ASSETS_GRPC_TOKEN` | `secrets/grpcTokenAgentAssets` |
| `AGENT_ASSETS_DATABASE_URL` | `secrets/rdsAgentAssetsUri` |
| `S3_BUCKET` | `faary-assets`（固定值） |
| `AWS_ACCESS_KEY_ID` | `secrets/agentAssetsR2KeyId` |
| `AWS_SECRET_ACCESS_KEY` | `secrets/agentAssetsR2AccessKey` |
| `AWS_DEFAULT_REGION` | `auto`（固定值，R2 的约定） |
| `AWS_ENDPOINT_URL_S3` | `secrets/agentAssetsR2Endpoint` |
| `AGENT_ASSETS_CDN_PREFIX` | `https://assets.faary.ai/`（固定值，原始内容地址前缀；0.0.10 起为 `assets.faary.ai`，此前为 `https://faary.ai/s/`，2026-12-09 前为 `https://gateway.faary.ai/s/`；见 [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)、[CDN 前缀切换 note](2026-12-09-switch-faary-agent-assets-cdn-prefix.md) 与 [0.0.10 升级 note](2026-12-22-upgrade-faary-agent-assets-split-address.md)） |
| `AGENT_ASSETS_MARKDOWN_PREFIX` | `https://faary.ai/s/`（固定值，网页渲染地址前缀；0.0.10 起与 `AGENT_ASSETS_CDN_PREFIX` 拆分，见 [0.0.10 升级 note](2026-12-22-upgrade-faary-agent-assets-split-address.md)） |
| `AGENT_ASSETS_VIDEO_PREFIX` | `https://faary.ai/v/`（固定值，视频预览地址前缀；0.0.11 起读取，见 [0.0.11 升级 note](.agents/notes/implemented/feature/2026-12-25-upgrade-faary-agent-assets-video-preview.md)） |
| `GOTENBERG_URL` | `http://gotenberg.facilities:3000`（固定值，与 `tools` / `website` 同名） |

`GOTENBERG_URL` 与 `tools` / `website` 同名、同值，跨单元地址统一写 `http://gotenberg.facilities:3000`。当前镜像（0.0.12）还没有读取它，接入渲染时才会用到；现在注入，后续换镜像不用再改清单。
4. **不指定 ServiceAccount / 不建 IAM**：Pod 用命名空间的 `default`。本服务的对象存储访问走 Secret 里显式的 `AWS_*` 凭据，不需要 IAM 角色、Pod Identity 或访问 worker 的备份桶。
5. **独立的 NetworkPolicy**：`agent-assets-networkpolicy.yaml` 选中 `app.kubernetes.io/name: agent-assets`，放行同命名空间 `faary` 与 `cloudflare` 命名空间 → TCP 50050：前者是命名空间内部的 gRPC 调用方，后者让 Cloudflare Tunnel connector 直接把流量转发到 `agent-assets:50050`。不并入 `services-networkpolicy.yaml`（那份策略的 8000 规则对只有 gRPC 的 agent-assets 没有意义）。与其它策略一样，只有 VPC CNI 开启 network policy 后才生效。
6. **gRPC 探针**：服务注册了标准 `grpc.health.v1.Health`（空 service 名与 `agent_assets.v1.AgentAssetsService` 都是 `SERVING`，且 health 不校验 token），readiness / liveness 直接用 `grpc: {port: 50050}`。gRPC 探针要求 Kubernetes >= 1.27，线上 EKS Auto Mode 满足。
7. **加 headless Service**：2026-12-08 在 `headless-services.yaml` 新增 `agent-assets-headless`（`clusterIP: None`，选择器与常规 Service 相同，只暴露 `grpc 50050`）。规则与 `account` / `message` / `tools` / `shortlink` 一致：常规 `agent-assets:50050` 保留给 Cloudflare 等不需要 Pod 粒度寻址的调用方；后续调用方需要按 Pod 分摊时用 `dns:///agent-assets-headless:50050` 并在应用侧配 `round_robin`。当前仍 1 副本，headless 暂时没有额外收益，是为接入调用方预留。NetworkPolicy 不变：headless 只改变寻址，入站仍是 Pod 的 `50050`，现有的 `agent-assets-allow-faary-cloudflared` 已覆盖。
8. **登记与文档**：`kustomization.yaml` 加入两份清单；[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 登记两个 tag；[`SECRETS.md`](../../../../SECRETS.md) 登记 5 个新键（当前 `faary/secrets` 共 41 个）；`README.md` 与 `PROJECT_STRUCTURE.md` 更新服务与库列表。

## 部署前提

- Aurora 里已有库 `agent_assets` 与有权限的用户。init 迁移只改表和索引（创建 / 删除列与约束），**不建库、不建扩展**；`1_init.up.sql` 明确要求先 `CREATE EXTENSION IF NOT EXISTS "uuid-ossp"`（迁移有意不建，避免要求过高权限）。迁移文件名按 golang-migrate 的 `{version}_{title}` 用 `_` 分隔，用 `-` 会被解析器忽略、导致 init 容器找不到迁移而失败。0.0.3 的 `2_markdown_s3_only` 还要求存量 Markdown 行的 `content` 为空；有内联正文时迁移会失败，init 不通过。0.0.5 的 `3_short_asset_key` 还要求 `assets` 表为空：有存量行时格式 CHECK 失败、init 不通过，见 [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)。库、扩展或存量数据任一不满足时 init 容器都会失败，主容器不会启动。
- R2 里已有 bucket `faary-assets`；endpoint 形如 `https://<account-id>.r2.cloudflarestorage.com`，region 固定 `auto`。
- 集群侧 `faary/secrets` 已含上述 5 个键。缺 `grpcTokenAgentAssets` / `rdsAgentAssetsUri` 会让 Pod 卡在 `CreateContainerConfigError`；缺 `agentAssetsR2*` 时服务能起，但 0.0.4 起所有 Markdown 读写都会失败。
- `faary` 是线上单元，按工作区应用边界只由人确认后执行 `./namespaces/faary/apply.sh`；本次没有 apply 任何对象。

## Alternatives considered

- **把资产表并进 `agent_worker` 库**：放弃。agent-assets 是独立服务、独立镜像与迁移线，共用库会让两套迁移争同一个 `schema_migrations`；Secret 已经按服务拆库，新服务沿用同一规则。
- **让 agent-assets 复用 `tools` 的 R2 凭据（`r2SecretAccessKey` + 明文 `R2_ACCESS_KEY_ID`）**：放弃。两套凭据的变量名与 SDK 用法都不同（`tools` 用应用自定义的 `R2_*`，agent-assets 走 AWS SDK 默认链的 `AWS_*`），共用会让轮换互相牵连；用户已单独提供三个 `agentAssetsR2*` 键，按专用凭据接入。
- **沿用本地 `.env` 里的 `GOTENBERG` 键名**：放弃。用户要求与 `tools` / `website` 统一成 `GOTENBERG_URL`；该变量当前没有被任何镜像读取，改名没有兼容性代价。
- **并入 `services-networkpolicy.yaml`**：放弃。共享策略的规则围绕 8000 端口与四个对外 HTTP 服务，agent-assets 只有 gRPC 50050；单开一份策略能把「faary 内部 + cloudflare connector」这两个来源写清楚。
- **暂不配探针**：放弃。服务专门注册了不校验 token 的 health 服务供探针使用，`replicas: 1` 且后续会被 worker 调用，没有 readiness 会让 Service 在进程未就绪时也转发。
- **共用 `agent-worker` 的 ServiceAccount**：放弃。用户确认该服务不需要 ServiceAccount，且 R2 凭据来自 Secret，挂上 worker 的 SA 只会让它继承一份用不到的 IAM 权限；用命名空间 `default` 权限最小。
- **把 headless Service 追加进 `agent-assets.yaml`**：保持一个服务一个文件的直觉，但 `faary` 的 headless 统一放在 `headless-services.yaml`（与 account / message / tools / shortlink 一致），同类对象集中一份文件便于一起 review；agent-assets 的常规 Service 仍在原文件。落选。

## Testing

只读校验（本地 OrbStack 集群，未 apply）：

- `kubectl kustomize namespaces/faary`：正常渲染 `agent-assets` Deployment / Service / `agent-assets-allow-faary-cloudflared` NetworkPolicy（faary 与 cloudflare 两条入站规则），init args 保留为 `$(RDS_AGENT_ASSETS_URI)`；
- `kubectl apply --dry-run=client -f <rendered>`：全部对象通过客户端校验（包括 `grpc` 探针字段）；
- `grep` 核对 10 个环境变量的 `secretKeyRef` 与 `SECRETS.md` 的键名一致。

生产集群的 `kubectl diff -k` 与真正 apply 由人用正确 context 执行。

## Consequences

- **好处**：agent 资产有了独立归属——数据库、R2 bucket、gRPC token 与迁移线都不与其它服务共享；资产服务重启或扩容不影响 worker。
- **代价**：`faary/secrets` 新增 5 个键（当前共 41 个）；多一个 Deployment 与 NetworkPolicy 要 review；R2 的两套凭据（`tools` 与 `agent-assets`）需要分别轮换，不能用同一份。
- **前提缺口**：清单不建数据库、不建 `uuid-ossp` 扩展、不建 bucket；这三项任一缺失都会让服务起不来或让 Markdown 读写失败，见「部署前提」。
- **前瞻性变量**：`GOTENBERG_URL` 当前镜像（0.0.9）仍未读取，接入渲染时才生效；届时若清单里的键名与代码不一致，渲染调用会静默回退/失败。
- **回滚**：从 `kustomization.yaml` 去掉两份清单并重新 apply 不会删除对象（`apply.sh` 不 prune）；需要人工 `kubectl -n faary delete deploy/agent-assets svc/agent-assets networkpolicy/agent-assets-allow-faary-cloudflared`。删库/删 bucket 属于数据操作，不在回滚范围内。
- **0.0.4 的 schema 回退**：回滚主镜像到 0.0.3 前必须先跑 `migrate ... down 1` 恢复 `content_s3_key`（down 会按 `markdown/<key>` 回填），否则旧代码查询缺列；详见 [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)。**0.0.7 的 key 回退更贵**：`assets.key` 已是 12 位 base62，回滚到 0.0.6 前必须 `migrate ... down 1`，而 down 只有在库里 key 全是 UUID 文本时才能成功（新代码不会写出这种数据），见 [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)。

## Related

- [`SECRETS.md`](../../../../SECRETS.md)：5 个新键的键义、消费方与轮换方式。
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)：`faary/agent-assets` 与 `faary/agent-assets-migration` 的当前 tag 与升级历史。
- [0.0.4 升级 note](2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md)：Markdown 正文只存 S3 的 schema 迁移、发布顺序与存量数据检查。
- [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)：`ReadMarkdown` 的 `cdn_address` 回退与 `AGENT_ASSETS_CDN_PREFIX` 的取值。
- [0.0.6 升级 note](2026-12-08-upgrade-faary-agent-assets-meta-only.md)：`ReadMarkdownRequest.meta_only` 只读元数据、跳过 R2 正文读取。
- [0.0.7 升级 note](2026-12-09-upgrade-faary-agent-assets-short-base62-key.md)：对外 key 改为 12 位 base62、`assets.key` uuid → text 的迁移前提与发布顺序。
- [0.0.8 升级 note](2026-12-22-upgrade-faary-agent-assets-put-agent-image.md)：新增 `PutAgentImage`（只写 R2 不写数据库，按内容哈希存 `agent-images/<hash>`）。
- [0.0.9 升级 note](2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md)：`PutAgentImage` 更名为 `PutAgentAsset`，对象 key 改为 `agent-assets/<mime 大类>/<hash>`。
- [0.0.10 升级 note](2026-12-22-upgrade-faary-agent-assets-split-address.md)：`AssetAddress` 拆出 `markdown_address`，原始内容前缀改为 `https://assets.faary.ai/`，新增 `AGENT_ASSETS_MARKDOWN_PREFIX=https://faary.ai/s/`。
- [0.0.11 升级 note](.agents/notes/implemented/feature/2026-12-25-upgrade-faary-agent-assets-video-preview.md)：新增视频预览 `PutVideoPreview` / `FindVideoPreview` 与 `4_video_preview` 迁移，`AssetAddress` 追加 `video_preview_address`，新增 `AGENT_ASSETS_VIDEO_PREFIX=https://faary.ai/v/`。
- [0.0.12 / worker 0.0.67 / gateway-site 0.0.4 note](.agents/notes/implemented/feature/2026-12-25-upgrade-faary-agent-worker-0.0.67-assets-0.0.12-gateway-0.0.4.md)：视频预览改用独立 `VideoPreview` 消息（移除 `AssetAddress.video_preview_address`），worker 与 gateway-site 接入预览链路。
- [agent-worker 0.0.59 升级 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)：worker 0.0.59 起经 activities 的 `put_agent_asset` 调用 `PutAgentAsset`（入站媒体与视频关键帧转存）。
- [headless Service note](../architecture/2026-12-01-add-faary-headless-services.md)：headless 的通用规则与调用方切换方式。
- [`agent-worker` 部署 note](2026-11-30-add-faary-agent-worker-deployments.md)：迁移 init 的写法来源。
 - [nonroot note](../architecture/2026-12-26-nonroot-local-dev-images.md)：2026-12-26 起 migration 镜像加 `USER 65532:65532`、agent-assets 的 Pod 加 `runAsNonRoot: true`。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
