# faary 新增 media 与 catalog 服务

Status: implemented
Date: 2026-12-23
Owner: faary

## 背景

新增两个 Go + PostgreSQL 业务服务（源码分别在 `faary-media` / `faary-catalog` 仓库），二者是 Strict DAG 上下游：

- `faary-media`：统一媒体处理与生成式 AI 路由叶子服务，单仓轻重双进程——`media-api`（`MediaService` + `MediaEventService` gRPC `:50056`，HTTP `:8086`）与 `media-worker-ffmpeg`（纯 CPU 渲染工作进程，消费 `cpu_ffmpeg` step 队列，镜像含 ffmpeg/resvg/Noto 字体）。终态媒体事件经 `MediaEventService` 单向 Pull 暴露。
- `faary-catalog`：供给域权威服务（TAP Campaign / SKU 池 / 类目树 / style_packs / 镜头库 / 分配账本），HTTP `:8087` + gRPC `:50057`，含 `web/dist` 运营后台。启动即 dial media / shortlink / tools 的 gRPC，任一失败即退出，因此 **catalog 必须与 media 同轮发布**。

## 决策

1. **新增 `namespaces/faary/media.yaml`（media-api）与 `namespaces/faary/media-worker-ffmpeg.yaml`**：
   - media-api：Deployment + ClusterIP Service（`http 8086` / `grpc 50056`），init 容器用 `faary/media` 镜像的 `/usr/local/bin/migrate -direction up` 跑 `faary_media` 库迁移。
   - media-worker-ffmpeg：独立 Deployment（镜像线 `faary/media-worker-ffmpeg`，其镜像不含 migrate，init 用 `faary/media` 镜像跑同一库迁移；golang-migrate 的 Postgres 驱动带锁，两个 init 并发安全）；/tmp 挂 2Gi `emptyDir`（ffmpeg 中间产物）并开只读根文件系统；资源 1C/1Gi–2C/2Gi；无 Service、无探针（队列消费进程）。
   - 两个进程都经 `config.Load`，production 强制 `GRPC_AUTH_TOKEN`（worker 虽不 serve gRPC 也注入同一键）、`STORAGE_MODE=r2`。media-api 强制 `PROVIDER_MODE=live`（production 禁 `mock_*`）：四模态 Gemini provider 全部显式配置，`IMAGE/VIDEO/TTS/VLM_PROVIDER_API_KEY` 共用新 Secret 键 `mediaProviderApiKey`；`GEMINI_PAID_BILLING_VERIFIED=true` 是 VLM provider 在 production 构建的前提（否则拆解打标 / 质检不可用）。**worker 不注入 provider 配置**：VLM 打标 / AI 母素材生成实际运行在 media-api 的 `RunIOAPIWorker` 中，worker 纯 ffmpeg 渲染、不调用外部 AI。
   - media-api 显式注入 `DISSECT_PURGE_IMMEDIATELY=false` 与 `DISSECT_TEMP_VIDEO_TTL=23h`：拆解临时视频拆完不立即焚毁、按 TTL 保留 23h（排查慢拆解时可回看中间产物；清扫由 `temp_sweeper` 按 TTL 兜底）；拆解的拉取/决策在 media-api 侧，worker 不配置这两个参数。
2. **新增 `namespaces/faary/catalog.yaml`**：
   - Deployment + ClusterIP Service（`http 8087` / `grpc 50057`），init 容器 migrate 跑 `faary_catalog` 库迁移。
   - 依赖地址：`MEDIA_GRPC_ADDR=media-headless:50056`（+`MEDIA_GRPC_TOKEN`）、`MEDIA_HTTP_ADDR=http://media:8086`（/internal/v1/ue-costs）、`SHORTLINK_GRPC_ADDR=shortlink-headless:50050`、`TOOLS_GRPC_ADDR=tools-headless:50050`（后两者 token 复用既有键）。
   - `STORAGE_MODE=r2`，复用 R2 桶 `faary-assets` 与 `agentAssetsR2*` 凭据（media 同理；media 对象 key 走 `media/...` 前缀，同桶不冲突）。R2 环境变量用 AWS SDK 默认链风格（`S3_BUCKET` / `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_DEFAULT_REGION=auto` / `AWS_ENDPOINT_URL_S3`），与 `tools` 一致（media / catalog / media-worker-ffmpeg 代码兼容这套变量名）。
3. **R2 复用而非新建**：media（按 objectkey 设计即与 tools 共桶）与 catalog 都复用 `faary-assets` + `agentAssetsR2*`；`SECRETS.md` 的消费方列表同步扩到七个。若以后要最小权限隔离，再为 media/catalog 签发独立 R2 token。
4. **Secret 新键**（值由人在集群侧维护，见 [`SECRETS.md`](../../../../SECRETS.md)）：`rdsFaaryMediaUri`、`rdsFaaryCatalogUri`、`grpcTokenFaaryMedia`、`grpcTokenFaaryCatalog`、`mediaProviderApiKey`、`catalogAdminToken`（`ADMIN_TOKEN`）、`catalogAllocationSigningSecret`（`ALLOCATION_TOKEN_SIGNING_SECRET`，>= 32 字节）。
5. **PUBLIC_CATALOG_UPLOAD_URL=https://catalog.faary.ai`**：商家免登供片按 catalog 仓库约定公网经 `faary-website` 反代 `MerchantUploadService`；Cloudflare Public Hostname 与 website 侧反代代码**尚未配置**，属集群外前置条件（ apply 不阻塞服务启动，只影响供片链接可用性）。
6. **headless Service**：`headless-services.yaml` 新增 `media-headless`（8086/50056）与 `catalog-headless`（8087/50057）。
7. **tools 对接（2026-12-23 同批）**：`tools` 注入 `MEDIA_GRPC_ADDR=dns:///media-headless:50056` + `MEDIA_GRPC_TOKEN`（启用 `render_shoppable_video` / `resume_shoppable_video` / `create_image`）与 `ALLOCATION_TOKEN_VERIFY_KEYS_JSON`（新 Secret 键 `catalogAllocationVerifyKeysJson`，校验 catalog 签发的 `ftk1.` allocation_token）；方向为 tools → media / catalog（tools 调 media，`render_shoppable_video` 验 catalog 签发的令牌），无反向调用。
7. **镜像 tag 按 0.0.1 写入**（`faary/media:0.0.1`、`faary/media-worker-ffmpeg:0.0.1`、`faary/catalog:0.0.1`），镜像**尚未构建推送 ECR**——apply 前置条件。

## 验证

- 只读校验：`kubectl kustomize namespaces/faary` 正常渲染 media / media-worker-ffmpeg / catalog 三个 Deployment、media / catalog 两个常规 Service 与七个 headless Service。
- 未验证（集群侧，由人执行）：Aurora 建 `faary_media` / `faary_catalog` 库与用户、向 `faary/secrets` 写入 7 个新键、构建推送三个镜像、`namespaces/faary/apply.sh`。`faary` 非 development 单元，本变更未 apply。

## Related

- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- NetworkPolicy 已全部移除（2026-12-08），新服务不建 NetworkPolicy：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
