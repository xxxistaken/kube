# Secrets 清单与归属

本仓库涉及的 Secret 只有三个，**全部由人在集群侧维护，不由本仓库创建、更新或回收**。本文件是它们键名、含义、消费方与维护归属的唯一记录处：`README.md` 与 `PROJECT_STRUCTURE.md` 只链接到这里；`.agents/notes/` 记录决策与取舍，不重复键表。

Secret 的值只存在于集群：仓库、文档、日志与 Issue 都不保存值，只记录键名与形状。

## 总览

| 命名空间 | Secret | 键数 | 维护方（非本 repo） | 值的来源 |
| --- | --- | --- | --- | --- |
| `faary` | `secrets` | 52 | 人，在集群侧用 `kubectl` 写入 | Aurora（数据库）、MemoryDB、模型 provider、各第三方平台后台 |
| `cloudflare` | `secrets` | 1 | 人，在集群侧写入 | Cloudflare Zero Trust 控制台生成 |
| `development` | `secrets` | 2 | 人，在本地开发集群写入 | 本地开发自行决定 |

三个 Secret 都不出现在 `kustomization.yaml` 里：`apply.sh` 不创建、不更新、不删除它们，它们也不在 `prune_allowlist` 里，`--list-prune` 不会报告它们。

`faary` 的 52 个键是本仓库**登记**的数量；集群里的 Secret 可能还有未登记的键，以 `kubectl` 列出的实际键为准（见下方命令）。

## 通用约定

- **值不入库**：清单里只写 `secretKeyRef`，不把值复制进清单、文档、日志或 Issue。
- **改完要重启**：Secret 通过环境变量注入，环境变量不热更新；改键值后要重启（或滚动更新）消费它的工作负载，否则旧 Pod 一直用旧值。
- **不要带结尾换行**：`echo | base64` 会带上 `\n`，Temporal 会报 `password authentication failed`；用 `printf` 或 `kubectl create secret --from-literal` 写入。
- **键名风格**：camelCase、小写开头（`rdsTemporalPassword`、`aiBase`、`grpcTokenFaaryAccount`）。Secret 名只能是 DNS-1123 小写形式，所以 `cloudflare` 的 token 放在键 `cfTunnelToken` 里。
- **谁能读到**：能 `kubectl get secret`、或能 `kubectl exec` 进挂了该 Secret 的 Pod 的人都能拿到明文；轮换与排障都要按凭据对待。

只看键名、不打印值的核对命令：

```bash
kubectl -n faary get secret secrets -o go-template='{{range $k, $v := .data}}{{$k}}{{"\n"}}{{end}}' | sort
```

查看 URI 的形状（主机与库名可见，账号密码被替换）：

```bash
kubectl -n faary get secret secrets -o jsonpath='{.data.rdsFaaryAccountUri}' \
  | base64 -d | sed -E 's#^(postgres(ql)?://).*@#\1<redacted>@#'
```

## `faary/secrets`（64 个键）

线上业务的全部凭据，分六组：数据库 11、模型接入 8、gRPC 认证 7、`account` 哈希密钥 1、catalog 服务密钥 3、第三方集成 34。

### 数据库（11）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `rdsTemporalPassword` | PostgreSQL 用户 `temporal` 的密码，对 `temporal` / `temporal_visibility` 两库有全部权限 | 是 | Temporal（`faary/temporal-values.yaml` 的 `existingSecret: secrets` + `secretKey`） |
| `rdsAgentWorkerPassword` | 用户 `agent_worker` 的密码（库 `agent_worker`） | 是 | `agent-worker-activities` → `DB_PASSWORD` |
| `rdsAgentWorkerUri` | 完整连接串 `postgres://agent_worker:<密码>@<writer-endpoint>:5432/agent_worker`，可能带 `sslmode` 等查询参数 | 是 | `agent-worker-activities` 的 init `migrate` → `RDS_AGENT_WORKER_URI` |
| `rdsFaaryAccountUri` | 完整连接串，用户与库都是 `faary_account` | 是 | `account` 的 init 与主容器 → `DATABASE_URL` |
| `rdsFaaryMessageUri` | 完整连接串，用户与库都是 `faary_message` | 是 | `message` 的 init 与主容器 → `DATABASE_URL` |
| `rdsFaaryToolsUri` | 完整连接串，用户与库都是 `faary_tools` | 是 | `tools` 的 init 与主容器 → `DATABASE_URL` |
| `rdsFaaryShortlinkUri` | 完整连接串，用户与库都是 `faary_shortlink` | 是 | `shortlink` 的 init 与主容器 → `DATABASE_URL` |
| `rdsFaaryMediaUri` | 完整连接串，用户与库都是 `faary_media` | 是 | `media` / `media-worker-ffmpeg` 的 init 与主容器 → `DATABASE_URL` |
| `rdsFaaryCatalogUri` | 完整连接串，用户与库都是 `faary_catalog` | 是 | `catalog` 的 init 与主容器 → `DATABASE_URL` |
| `rdsAgentAssetsUri` | 完整连接串，指向库 `agent_assets` | 是 | `agent-assets` 的 init `migrate` → `RDS_AGENT_ASSETS_URI`；主容器 → `AGENT_ASSETS_DATABASE_URL` |
| `memoryDbPassword` | Amazon MemoryDB 集群 `production` 的 ACL 用户 `faary-app` 的密码（仅密码，用户名固定为 `faary-app`、清单以明文 `REDIS_USERNAME=faary-app` 注入） | 是 | `tools` / `message` → `REDIS_PASSWORD`（2026-12-23 接入，配 `REDIS_ADDR=clustercfg.production.nxidw2.memorydb.us-east-1.amazonaws.com:6379` / `REDIS_USERNAME=faary-app` 与 `REDIS_TLS_ENABLED=true`） |

- **host 必须是集群 writer endpoint** `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com`，不能是实例 endpoint（`prod-1-instance-1.…`）：故障切换后实例 endpoint 会变成 reader，写入失败。
- 密码含 `@`、`:`、`/`、`#`、`?` 等字符时要百分号编码，否则驱动会在错误的字符处截断 URI。
- `rdsAgentWorkerUri` 内嵌的密码与 `rdsAgentWorkerPassword` 是同一密码的两种表示，轮换时必须一起更新；各业务 URI 各自独立轮换。
- 每个服务一个库、一个登录用户，各服务的迁移不再共用 `schema_migrations`。
- MemoryDB 集群 `production`（账号 `783037964060`、`us-east-1`、ARN `arn:aws:memorydb:us-east-1:783037964060:cluster/production`）：集群地址 `clustercfg.production.nxidw2.memorydb.us-east-1.amazonaws.com:6379`，与 EKS 同 VPC，TLS 开启，ACL 为 `faary-memorydb-acl`（用户 `faary-app`）；密码只存在本键里，端点与用户名不在 Secret 中。客户端须用集群模式并通过 TLS 连接并信任 CA。轮换先 `aws memorydb update-user` 改用户密码，再更新本键并重启消费方；详见 [note](.agents/notes/implemented/architecture/2026-12-23-add-faary-memorydb.md)。

### 模型接入（8）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `aiClient` | 模型客户端类型，只接受 `openai` 或 `gemini`；决定 dispatcher / guest / worker 用哪个 chat client | 否（标识） | `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` → `AI_CLIENT` |
| `aiBase` | OpenAI 兼容 API 的 base URL，原样传给 SDK 的 `base_url`（通常以 `/v1` 结尾，客户端不补版本段）；只在 `aiClient=openai` 时使用 | 否（标识） | `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` → `AI_BASE` |
| `aiKey` | 上述 API 的密钥 | 是 | `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` → `AI_KEY` |
| `aiModel` | 要使用的模型名 | 否 | `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` → `AI_MODEL` |
| `mediaImageProviderApiKey` | `media` 生图（Image）provider API key | 是 | `media` → `IMAGE_PROVIDER_API_KEY` |
| `mediaVideoProviderApiKey` | `media` 生视频（Video）provider API key | 是 | `media` → `VIDEO_PROVIDER_API_KEY` |
| `mediaTtsProviderApiKey` | `media` 配音（TTS）provider API key | 是 | `media` → `TTS_PROVIDER_API_KEY` |
| `mediaVlmProviderApiKey` | `media` 视频理解打标 / 质检（VLM）provider API key | 是 | `media` → `VLM_PROVIDER_API_KEY` |

- 四个 `ai*` 键是同一份接入配置：换 provider 时一起改，换模型只改 `aiModel`。
- 四个键同时注入 dispatcher、guest 与 worker 三个 agent 进程（0.0.10 起 guest 有独立的 `guest` 任务队列与模型客户端；0.0.20 起 worker 有独立的 `worker` 队列）；`aiClient` 的值必须是 `openai` 或 `gemini`（应用侧 `click.Choice`）：键缺失会让对应 Pod 卡在 `CreateContainerConfigError`，值非法会让进程启动即退出。
- `gemini` 只读 `aiKey` / `aiModel`，忽略 `aiBase`；切回 `openai` 时 `aiBase` 必须有效。`aiBase` 写错（缺版本段、provider 不认的路径）或 `aiModel` 写错会在调用时报 400/404，`aiKey` 错是 401；排查先看注入的变量，不要打印密钥。

### gRPC 认证（7）

按**被调服务**各一份；服务端校验与调用方出示的是同一个键，轮换时不会错位。

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `grpcTokenFaaryAccount` | 调 `account` 的 gRPC token | 是 | `account` 服务端校验 → `GRPC_AUTH_TOKEN`；`message` 客户端 → `GRPC_CLIENT_TOKEN`；`agent-worker-activities` → `ACCOUNT_SERVICE_TOKEN`；`website` 客户端 → `ACCOUNT_GRPC_TOKEN` |
| `grpcTokenFaaryMessage` | 调 `message` 的 gRPC token | 是 | `message` 服务端校验 → `GRPC_AUTH_TOKEN`；`agent-worker-activities` / `agent-bridge` → `MESSAGE_SERVICE_TOKEN`；`website` 客户端 → `MESSAGE_GRPC_TOKEN` |
| `grpcTokenFaaryTools` | 调 `tools` 的 gRPC token | 是 | `tools` 服务端校验 → `GRPC_AUTH_TOKEN`；`agent-worker-activities` / `agent-bridge` → `TOOLS_SERVICE_TOKEN` |
| `grpcTokenFaaryShortlink` | 调 `shortlink` 的 gRPC token | 是 | `shortlink` 服务端校验 → `GRPC_AUTH_TOKEN`；`tools` / `website` 客户端 → `SHORTLINK_GRPC_TOKEN` |
| `grpcTokenAgentAssets` | 调 `agent-assets` 的 gRPC token | 是 | `agent-assets` 服务端校验 → `AGENT_ASSETS_GRPC_TOKEN`；`agent-worker-activities` → `AGENT_ASSETS_SERVICE_TOKEN`（0.0.20 起）；`gateway-site` → `AGENT_ASSETS_GRPC_TOKEN`（2026-12-11 起注入；0.0.4 起由 `/v/<key>` 预览页调 `FindVideoPreview` 使用） |
| `grpcTokenFaaryMedia` | 调 `media` 的 gRPC token（同时是 `/internal/v1/ue-costs` 的 Bearer） | 是 | `media` / `media-worker-ffmpeg` 服务端校验 → `GRPC_AUTH_TOKEN`；`catalog` 客户端 → `MEDIA_GRPC_TOKEN`；`tools` 客户端 → `MEDIA_GRPC_TOKEN` |
| `grpcTokenFaaryCatalog` | 调 `catalog` 的 gRPC token | 是 | `catalog` 服务端校验 → `GRPC_AUTH_TOKEN`；`agent-worker-activities` → `CATALOG_SERVICE_TOKEN`（0.0.63 起）；`website` → `CATALOG_GRPC_TOKEN`（2026-12-25 起） |

- 七个 `migrate` init 容器不注入这些 token（只连数据库）。
- 轮换 `grpcTokenFaaryMessage` 要同时重启 `message`、`agent-worker-activities`、`agent-bridge` 与 `website`；轮换 `grpcTokenFaaryTools` 要重启 `tools`、`agent-worker-activities` 与 `agent-bridge`；轮换 `grpcTokenFaaryAccount` 要重启 `account`、`message`、`agent-worker-activities` 与 `website`。
- 轮换 `grpcTokenFaaryShortlink` 要重启 `shortlink`、`tools` 与 `website`；轮换 `grpcTokenAgentAssets` 要重启 `agent-assets` 与调用方 `agent-worker-activities`（0.0.20 起）与 `gateway-site`（2026-12-11 起注入；0.0.4 起 `/v/<key>` 页面的 `FindVideoPreview` 依赖它，轮换会影响 `/v/<key>` 的可用性，需与 `agent-assets` 同步重启）。
- 轮换 `grpcTokenFaaryMedia` 要同时重启 `media`、`media-worker-ffmpeg` 与调用方 `catalog` / `tools`（它同时是 `catalog` → `MEDIA_GRPC_TOKEN`、`tools` → `MEDIA_GRPC_TOKEN` 与 `/internal/v1/ue-costs` 的 Bearer）；轮换 `grpcTokenFaaryCatalog` 要同时重启 `catalog` 与调用方 `agent-worker-activities`（0.0.63 起）、`website`（2026-12-25 起）。
- `website` 只做客户端：它持有 `grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` 两个 token（注入为 `ACCOUNT_GRPC_TOKEN` / `MESSAGE_GRPC_TOKEN`），不注入 `grpcTokenFaaryTools`（到 `tools` 走内部 HTTP `http://tools:8000`）；`brain` 尚未上线，清单里也还没有 `grpcTokenFaaryBrain`。

### `account` 哈希密钥（1）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `faaryAccountCodeHashKey` | `account` 计算验证码等凭据哈希用的密钥，`APP_ENV=production` 下必填 | 是 | `account` → `CODE_HASH_KEY` |

### catalog 服务密钥（3）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `catalogAdminToken` | `catalog` 内部 `/admin/v1/*` 与 `/ext/v1/*` 的 X-Admin-Token，`APP_ENV=production` 下必填 | 是 | `catalog` → `ADMIN_TOKEN` |
| `catalogAllocationSigningSecret` | 签发 Spec-1B `allocation_token`（`ftk1.` HMAC-SHA256）的签名密钥，`APP_ENV=production` 下要求 >= 32 字节 | 是 | `catalog` → `ALLOCATION_TOKEN_SIGNING_SECRET` |
| `catalogAllocationVerifyKeysJson` | 校验 catalog 签发的 `ftk1.` allocation_token 的验签公钥集 JSON（key id 到公钥/算法的映射，与签名密钥对应；值形如 JSON 对象，轮换签名密钥时同步更新） | 是 | `tools` → `ALLOCATION_TOKEN_VERIFY_KEYS_JSON`（`render_shoppable_video` 验签用） |

- 三个键轮换都要重启消费方（`catalog` 与验签方 `tools`）；`catalogAllocationSigningSecret` 换后会验旧 token 失败，须确认无在途 allocation token 再轮换；`catalogAllocationVerifyKeysJson` 与签名密钥成对演进（验签方保留旧公钥可实现滚动轮换）。

### 第三方集成（34）

SendBlue / WhatsApp / TikTok / Instagram 各 4 个键，另有 FastMoss 1 个、SMTP 1 个、Resend 2 个（`account` / `tools` 各 1 个）、Cloudflare R2 4 个（`agent-assets` 的 `agentAssetsR2*` 3 个，加 1 个已无清单消费的 `r2SecretAccessKey`；`tools` / `message` 另复用 `agentAssetsR2*`）、TikTok Shop 3 个（`tiktokShopVideoAppSecret` / `tiktokShopCreatorAppSecret`，加 1 个已无清单消费的 `tiktokShopAppSecret`）、TikTok Business 1 个、OAuth state 签名密钥 1 个、飞书 3 个、Linkup 1 个、Monid 1 个。本仓库只登记键名与用途、**不做连通性/取值校验**；用途按键名与各平台公开 API 约定推断，以应用实际读取方式为准。键表中没有清单消费方的键仍计入 64 个登记键，不在本仓库的 `kustomization.yaml` 里引用。

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `sendBlueApiKeyId` | SendBlue 的 API key ID，与下面的 secret 成对 | 否（标识） | `account` / `message` / `tools` → `SENDBLUE_API_KEY_ID` |
| `sendBlueApiKeySecret` | SendBlue 的 API key secret，调其 HTTP API 用 | 是 | 同上 → `SENDBLUE_API_SECRET_KEY` |
| `sendBlueFromNumber` | 发信用的 SendBlue 号码，E.164 格式 | 否 | 同上 → `SENDBLUE_FROM_NUMBER` |
| `sendBlueSigningSecret` | SendBlue webhook 的签名密钥，校验回调来源 | 是 | 同上 → `SENDBLUE_SIGNING_SECRET` |
| `whatsAppToken` | WhatsApp Cloud API 的访问 token，调 Graph API 用 | 是 | 同上 → `WHATSAPP_TOKEN` |
| `whatsAppPhoneNumberId` | WhatsApp Cloud API 的 phone number ID，发消息的路径参数 | 否 | 同上 → `WHATSAPP_PHONE_NUMBER_ID` |
| `whatsAppAppSecret` | Meta App Secret，校验 webhook 的 `X-Hub-Signature-256` | 是 | 同上 → `WHATSAPP_APP_SECRET` |
| `whatsAppVerifyToken` | webhook 回调 URL 验证 token，与 `hub.verify_token` 比对 | 是 | 同上 → `WHATSAPP_VERIFY_TOKEN` |
| `tiktokCredentialEncryptionKey` | 加密存储 TikTok 用户凭据（refresh token 等）用的密钥 | 是 | 仅 `tools` → `CREDENTIAL_ENCRYPTION_KEY` |
| `instagramAppId` | Meta App ID（Instagram 登录/嵌入用的 App），与 App Secret 成对 | 否（标识） | 仅 `tools` → `INSTAGRAM_APP_ID` |
| `instagramAppSecret` | Meta/Instagram App Secret，校验 webhook 签名 | 是 | 仅 `tools` → `INSTAGRAM_APP_SECRET` |
| `instagramConfigId` | Instagram 登录/嵌入的配置 ID（OAuth `config_id`） | 否 | 仅 `tools` → `INSTAGRAM_CONFIG_ID` |
| `instagramRedirectUri` | OAuth 回调地址，必须与平台后台登记的完全一致 | 否 | 仅 `tools` → `INSTAGRAM_REDIRECT_URI` |
| `fastmossApiKey` | FastMoss 开放平台（TikTok 电商数据）的 API key | 是 | 仅 `tools` → `FASTMOSS_API_KEY` |
| `smtpPassword` | SMTP 发信密码/授权码 | 是 | `tools` / `account` → `SMTP_PASSWORD` |
| `resendApiKeyAccount` | Resend 邮件服务 API key（`account` 专用） | 是 | 仅 `account` → `RESEND_API_KEY` |
| `resendApiKeyTools` | Resend 邮件服务 API key（`tools` 专用） | 是 | 仅 `tools` → `RESEND_API_KEY` |
| `r2SecretAccessKey` | Cloudflare R2 对象存储的 Secret Access Key（原 `tools` 的 `faary` 桶凭据） | 是 | 无（2026-12-14 起清单不再引用，`tools` 改用 `agentAssetsR2*`；键仍登记） |
| `tiktokShopAppSecret` | TikTok Shop 开放平台的原 App Secret（与旧 `TIKTOK_SHOP_APP_KEY` 成对） | 是 | 无（2026-12-14 起 `tools` 改用 `tiktokShopVideoAppSecret` / `tiktokShopCreatorAppSecret`；键仍登记） |
| `tiktokShopVideoAppSecret` | TikTok Shop Video 开放平台的 App Secret，与 `TIKTOK_SHOP_VIDEO_APP_KEY` 成对 | 是 | 仅 `tools` → `TIKTOK_SHOP_VIDEO_APP_SECRET` |
| `tiktokShopCreatorAppSecret` | TikTok Shop Creator 开放平台的 App Secret，与 `TIKTOK_SHOP_CREATOR_APP_KEY` 成对 | 是 | 仅 `tools` → `TIKTOK_SHOP_CREATOR_APP_SECRET` |
| `tiktokBusinessClientSecret` | TikTok Business 开放平台的 Client Secret，与 `TIKTOK_BUSINESS_CLIENT_ID` 成对 | 是 | 仅 `tools` → `TIKTOK_BUSINESS_CLIENT_SECRET` |
| `agentAssetsR2KeyId` | `agent-assets` 用的 Cloudflare R2 Access Key ID，与下面的 secret 成对 | 否（标识） | `agent-assets` / `gateway-site` / `tools` / `message` / `media` / `media-worker-ffmpeg` / `catalog`（同一套凭据）→ `AWS_ACCESS_KEY_ID` 或 `R2_ACCESS_KEY_ID` |
| `agentAssetsR2AccessKey` | `agent-assets` 用的 Cloudflare R2 Secret Access Key | 是 | `agent-assets` / `gateway-site` / `tools` / `message` / `media` / `media-worker-ffmpeg` / `catalog` → `AWS_SECRET_ACCESS_KEY` 或 `R2_SECRET_ACCESS_KEY` |
| `agentAssetsR2Endpoint` | `agent-assets` 用的 R2 S3 兼容 endpoint（`https://<account-id>.r2.cloudflarestorage.com`） | 否（地址） | `agent-assets` / `gateway-site` / `tools` / `message` / `media` / `media-worker-ffmpeg` / `catalog` → `AWS_ENDPOINT_URL_S3` 或 `R2_ENDPOINT` |
| `oauthStateSigningSecret` | OAuth state 签名密钥，用于防 CSRF 与跨服务校验回调 state | 是 | `tools` / `website` → `OAUTH_STATE_SIGNING_SECRET` |
| `feishuAppSecret` | 飞书应用 App Secret | 是 | 仅 `message` → `FEISHU_APP_SECRET` |
| `feishuVerificationToken` | 飞书事件订阅 Verification Token，校验回调来源 | 是 | 仅 `message` → `FEISHU_VERIFICATION_TOKEN` |
| `feishuEncryptKey` | 飞书事件订阅 Encrypt Key，解密回调事件正文 | 是 | 仅 `message` → `FEISHU_ENCRYPT_KEY` |
| `linkupApiKey` | Linkup 搜索服务的 API key | 是 | 仅 `tools` → `LINKUP_API_KEY` |
| `monidApiKey` | Monid 网页抓取回退后端的 API key | 是 | 仅 `tools` → `MONID_API_KEY`（配固定值 `WEBPAGE_FALLBACK_BACKEND=monid` 启用） |

- **键名是 `instagram*`**：`instagramAppSecret` / `instagramConfigId` / `instagramRedirectUri` 线上最初录入时少打了一个 `a`（`instgram*`），2026-11-30 已在 Secret 里修正；`instagramAppId` 拼写一直正确。代码与清单按 `instagram*` 读取，旧日志里的 `instgram*` 只是历史残留，不要照抄。
- **前缀即平台**：`sendBlue*` 对应 SendBlue，`whatsApp*` 对应 WhatsApp Cloud API（注意驼峰是 `whatsApp`），`tiktok*` 对应 TikTok，`instagram*` 对应 Instagram，`fastmoss*` 对应 FastMoss（TikTok 电商数据）。同一平台的键一起轮换、一起核对。
- **`FASTMOSS_CACHE_TTL` 不是 Secret**：它是 `tools` 清单里的固定值 `1m`（FastMoss 接口结果的进程内缓存时长），与 `fastmossApiKey` 无关；调低会增加对 FastMoss 的请求量。
- **必须与平台后台一致**：`whatsAppVerifyToken`、`whatsAppAppSecret`、`instagramAppSecret`、`sendBlueSigningSecret` 以及 `whatsAppPhoneNumberId`、`instagramAppId`、`instagramConfigId`、`instagramRedirectUri`、`tiktokRedirectUri` 差一个斜杠或大小写都会被拒，表现为回调验证失败或签名校验失败、消息进不来。
- **`tiktokCredentialEncryptionKey` 不能直接换掉**：它加密存储了 TikTok 用户凭据（refresh token 等），替换前必须确认旧数据能解密，否则用户要重新授权。
- **R2：一套在用凭据加一个遗留键**：`agentAssetsR2*` 是 `agent-assets` 的（三个键都取 Secret，region 固定写 `auto`，bucket `faary-assets`）；2026-12-11 起 `gateway-site`、2026-12-13 起 `tools`、2026-12-15 起 `message`、2026-12-23 起 `media` / `media-worker-ffmpeg` / `catalog` 复用同一套凭据（`tools` / `message` 的 `AWS_*`、`media` / `catalog` 的 `R2_*` 都是这三个键；media 的对象 key 走 `media/...` 前缀、catalog 走素材前缀，同桶互不冲突）。七个消费方一起轮换、一起重启，不要把旧 `r2*` 凭据互相拷贝；旧的 `r2SecretAccessKey` 配合已从 `tools` 删除的明文 `R2_ACCESS_KEY_ID` 自 2026-12-14 起无清单消费，集群侧确认不需要后可清理。`gateway-site` **只读**指应用只调用 `GetObject`，凭据本身的权限与 `agent-assets` 相同（可写）；需要真正最小权限时要另签发只读 R2 token。

### 清单侧写法

```yaml
env:
  - name: DATABASE_URL
    valueFrom:
      secretKeyRef:
        name: secrets
        key: rdsFaaryAccountUri   # message → rdsFaaryMessageUri；tools → rdsFaaryToolsUri
```

`agent-worker-activities` 的应用侧仍读拆开的 `DB_*` 变量：`DB_HOST` 是明文 writer endpoint（Secret 没有单独的 host 键），`DB_USER` / `DB_NAME` 为 `agent_worker`，`DB_PASSWORD` 取 `rdsAgentWorkerPassword`，init 迁移用 `rdsAgentWorkerUri`。0.0.10 起它同时是 account 的 gRPC 客户端（channel identity 等 activity），`ACCOUNT_SERVICE=account-headless:50050`、`ACCOUNT_SERVICE_TOKEN` 取 `grpcTokenFaaryAccount`。变量名由应用决定，本文件只约定键名与来源。

`agent-assets` 用整串 URI：主容器注入 `AGENT_ASSETS_DATABASE_URL`，init 的 golang-migrate 把同一个键展开进 `-database` 参数（变量名 `RDS_AGENT_ASSETS_URI`）。R2 走 AWS SDK 默认链，因此 `agentAssetsR2*` 与 `rdsAgentAssetsUri` 分别注入 `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_ENDPOINT_URL_S3` 与 `AGENT_ASSETS_DATABASE_URL`，没有拼 host 的写法。

## `cloudflare/secrets`（1 个键）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `cfTunnelToken` | remotely-managed Cloudflare Tunnel 的 token | 是 | `cloudflared` → `TUNNEL_TOKEN` |

- 由人在 Cloudflare Zero Trust 控制台生成 tunnel token 后写入集群；`cloudflare` 与 `faary` 的 `secrets` 是两个命名空间里各自独立的 Secret。
- 创建（token 用占位符，不要写进 shell 历史或仓库）：

  ```bash
  kubectl -n cloudflare create secret generic secrets --from-literal=cfTunnelToken='<tunnel token>'
  ```

## `development/secrets`（2 个键）

| 键 | 含义 | 凭据 | 消费方 → 注入的变量 |
| --- | --- | --- | --- |
| `dbPassword` | PostgreSQL 用户 `faary` 的密码；本地 Temporal 的 `temporal` / `temporal_visibility` 两库也在同一实例上，复用此密码 | 是 | `postgres` → `POSTGRES_PASSWORD`；`development/temporal-values.yaml` 的 `existingSecret: secrets` + `secretKey` |
| `vkPassword` | Valkey 的 `requirepass` 密码 | 是 | `valkey` → `VALKEY_PASSWORD`（在 `args` 里展开给 `--requirepass`） |

- 只在开发者本地/本地集群使用；生产环境不使用这个单元。
- **轮换 `dbPassword` 不会改已有库的密码**：它只是 StatefulSet 启动时传给镜像的初始密码；已有数据目录里用户的密码要另在库内修改，否则改完 Secret 后 Pod 反而连不上。

## 键集变更（历史）

记录本仓库文档层面对键集的增删；日期以首次登记进仓库为准，集群里实际写入的时间可能更早。

| 日期 | Secret | 变更 | 说明 | 记录 |
| --- | --- | --- | --- | --- |
| 2026-11-14 | `development/secrets` | 新增 `dbPassword` | 随本地 PostgreSQL 引入 | `08f4d8b` |
| 2026-11-19 | `development/secrets` | 新增 `vkPassword` | 随 Valkey 引入，作为 `--requirepass` | `da27577` |
| 2026-11-29 | `faary/secrets` | 新增 `rdsTemporalPassword` | 线上 Temporal 入库并改指 Aurora writer endpoint | `690dfc2` |
| 2026-11-29 | `cloudflare/secrets` | 新增 `cfTunnelToken` | 引入 Cloudflare Tunnel connector | `e5e888c` |
| 2026-11-30 | `faary/secrets` | 新增 `rdsHost` / `rdsFaaryPassword` / `rdsFaaryUri` | 业务库先用单库单用户（当日即被下一条取代） | `7e08e94` |
| 2026-11-30 | `faary/secrets` | 数据库键按服务拆分：删 `rdsHost` / `rdsFaaryPassword` / `rdsFaaryUri`，改为 `rdsAgentWorkerPassword` / `rdsAgentWorkerUri` + 三个 `rdsFaary*Uri` | 每服务一个库与登录用户 | `93c4585` |
| 2026-11-30 | `faary/secrets` | 新增 `aiBase` / `aiKey` / `aiModel` | `dispatcher` 调 OpenAI 兼容 API | `3af1ded` |
| 2026-11-30 | `faary/secrets` | 新增 14 个第三方集成键，同日追加 `tiktokRedirectUri`、补登 `instagramAppId`，共 16 个 | 只登记键名，未做连通性校验 | `02c6bb6`、`5b6b45c` |
| 2026-11-30 | `faary/secrets` | 新增 `grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools` | 服务间 gRPC 认证，按被调服务各一份 | `8e3c9dc` |
| 2026-11-30 | `faary/secrets` | 新增 `faaryAccountCodeHashKey` | `account` 的验证码哈希密钥 | `95c1fd7` |
| 2026-12-03 | `faary/secrets` | 新增 `aiClient` | dispatcher 按 `openai` / `gemini` 选择 chat client（注入 `AI_CLIENT`） | 见 [note](.agents/notes/implemented/feature/2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md) |
| 2026-12-04 | `faary/secrets` | 新增 `fastmossApiKey` | `tools` 接入 FastMoss 开放平台（TikTok 电商数据），注入 `FASTMOSS_API_KEY`；`FASTMOSS_CACHE_TTL=1m` 是清单固定值 | 见 [note](.agents/notes/implemented/feature/2026-12-04-bump-faary-services-fastmoss-dev-reset.md) |
| 2026-12-07 | `faary/secrets` | 新增 `smtpPassword` / `r2SecretAccessKey` | `tools` 新增邮件发送（SMTP）与 Cloudflare R2 对象存储凭据 | 见 [note](.agents/notes/implemented/feature/2026-12-07-add-faary-gotenberg-and-tools-email-r2.md) |
| 2026-12-08 | `faary/secrets` | 新增 `rdsFaaryShortlinkUri` / `grpcTokenFaaryShortlink` | 新增 `shortlink` 短链服务的数据库 URI（库 `faary_shortlink`）与入站 gRPC 认证 token | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-shortlink-service.md) |
| 2026-12-08 | `faary/secrets` | 新增 `tiktokShopAppSecret` | `tools` 接入 TikTok Shop 开放平台（注入 `TIKTOK_SHOP_APP_SECRET`）；`TIKTOK_SHOP_APP_KEY` 与 `TIKTOK_SHOP_REDIRECT_URI` 为清单固定值 | 本次变更 |
| 2026-12-08 | `faary/secrets` | 新增 `rdsAgentAssetsUri` / `grpcTokenAgentAssets` / `agentAssetsR2KeyId` / `agentAssetsR2AccessKey` / `agentAssetsR2Endpoint` | `agent-assets` 入库：Postgres 库 `agent_assets`、gRPC Bearer token、Cloudflare R2 bucket `faary-assets` 的连接参数 | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md) |
| 2026-12-11 | `faary/secrets` | 无新增键；`gateway-site` 复用 `agentAssetsR2*` 与 `grpcTokenAgentAssets` | 官网从 Cloudflare Worker 迁到 EKS，分享页只读 R2；gRPC token 为预留 | 见 [note](.agents/notes/implemented/feature/2026-12-11-move-faary-gateway-to-eks.md) |
| 2026-12-13 | `faary/secrets` | 新增 `oauthStateSigningSecret` / `resendApiKeyAccount` / `resendApiKeyTools` / `tiktokBusinessClientSecret`；`smtpPassword` 消费方新增 `account` | `account` 接入 SMTP 与 Resend；`tools` 接入 Resend、TikTok Business 与 OAuth state 签名；`website` 共用 OAuth state 签名密钥 | `776afd0`，见 [SMTP note](.agents/notes/implemented/feature/2026-12-13-add-faary-account-smtp.md)、[OAuth state note](.agents/notes/implemented/feature/2026-12-13-add-faary-oauth-state-signing-secret.md)、[Resend note](.agents/notes/implemented/feature/2026-12-13-add-faary-resend-api-keys.md)、[TikTok Business note](.agents/notes/implemented/feature/2026-12-13-add-faary-tools-tiktok-business.md) |
| 2026-12-14 | `faary/secrets` | 新增 `feishuAppSecret` / `feishuVerificationToken` / `feishuEncryptKey` | `message` 接入飞书渠道 | `bf05adb`，见 [note](.agents/notes/implemented/feature/2026-12-14-add-faary-message-feishu.md) |
| 2026-12-14 | `faary/secrets` | 新增 `tiktokShopVideoAppSecret` / `tiktokShopCreatorAppSecret`；`tiktokShopAppSecret` 不再被清单消费 | `tools` 改用 TikTok Shop Video / Creator 两个开放平台的 App Key / Secret | `73fe70c`，见 [note](.agents/notes/implemented/feature/2026-12-14-add-faary-tools-tiktok-shop-video-secret.md) |
| 2026-12-14 | `faary/secrets` | 无新增/删除键；`tools` 移除旧 `R2_*` 配置，`r2SecretAccessKey` 不再被清单消费，`agentAssetsR2*` 消费方新增 `tools` | `tools` 改读写 `faary-assets` bucket（S3 兼容接口） | `776afd0`、`b0c5762`，见 [note](.agents/notes/implemented/feature/2026-12-14-add-faary-tools-agent-assets-r2.md) |
| 2026-12-15 | `faary/secrets` | 无新增键；`agentAssetsR2*` 消费方新增 `message` | `message` 通过 S3 兼容接口读写 `faary-assets` bucket | `d9b8550`，见 [note](.agents/notes/implemented/feature/2026-12-15-add-faary-message-agent-assets-r2.md) |
| 2026-12-16 | `faary/secrets` | 新增 `linkupApiKey` | `tools` 接入 Linkup 搜索服务（注入 `LINKUP_API_KEY`） | `d8144a1`，见 [note](.agents/notes/implemented/feature/2026-12-16-add-faary-tools-linkup.md) |
| 2026-12-23 | `faary/secrets` | 新增 `memoryDbPassword` | 线上 MemoryDB 集群 `production` 的 ACL 用户 `faary-app` 的密码（端点 `clustercfg.production.nxidw2.memorydb.us-east-1.amazonaws.com:6379`）；暂未接入清单 | 见 [note](.agents/notes/implemented/architecture/2026-12-23-add-faary-memorydb.md) |
| 2026-12-23 | `faary/secrets` | 新增 `rdsFaaryMediaUri` / `rdsFaaryCatalogUri` / `grpcTokenFaaryMedia` / `grpcTokenFaaryCatalog` / `mediaImageProviderApiKey` / `mediaVideoProviderApiKey` / `mediaTtsProviderApiKey` / `mediaVlmProviderApiKey` / `catalogAdminToken` / `catalogAllocationSigningSecret`；`agentAssetsR2*` 消费方新增 `media` / `media-worker-ffmpeg` / `catalog` | `media`（库 `faary_media`）与 `catalog`（库 `faary_catalog`）入库：数据库 URI、入站 gRPC token、media 四模态各自独立的 provider API key、catalog 后台 Admin token 与 allocation_token 签名密钥；R2 `faary-assets` 桶凭据复用 | 见 [note](.agents/notes/implemented/feature/2026-12-23-add-faary-media-and-catalog.md) |
| 2026-12-23 | `faary/secrets` | 新增 `catalogAllocationVerifyKeysJson`；`memoryDbPassword` 消费方新增 `tools` / `message`；`grpcTokenFaaryMedia` 消费方新增 `tools` | `tools` 对接 media（`MEDIA_GRPC_ADDR` / `MEDIA_GRPC_TOKEN`）与 catalog allocation_token 验签（`ALLOCATION_TOKEN_VERIFY_KEYS_JSON`）；MemoryDB 接入 tools（限流 + L2 缓存）与 message（入站限流） | 见 [note](.agents/notes/implemented/architecture/2026-12-23-add-faary-memorydb.md) |
| 2026-12-23 | `faary/secrets` | 新增 `monidApiKey` | `tools` 接入 Monid 网页抓取回退后端（`WEBPAGE_FALLBACK_BACKEND=monid` 为清单固定值，`MONID_API_KEY` 取本键） | 本次变更 |
| 2026-12-24 | `faary/secrets` | 无新增键；`grpcTokenFaaryCatalog` 消费方新增 `agent-worker-activities` | worker 0.0.63 的 `CatalogActivities` 经 `CATALOG_SERVICE_TOKEN` 调 catalog | 见 [note](.agents/notes/implemented/feature/2026-12-24-upgrade-faary-agent-worker-0.0.63-and-site-0.0.17.md) |

## 轮换与排障

- **顺序**：先在来源侧（Aurora / provider / 平台后台）生成新值，再更新 Secret，最后重启所有消费方。gRPC token 的服务端与客户端共用同一个键，必须一起重启，否则中间态会 `Unauthenticated`。
- **成对更新**：`rdsAgentWorkerUri` 与 `rdsAgentWorkerPassword` 必须同时改；`agentAssetsR2KeyId` 与 `agentAssetsR2AccessKey` 成对（七个消费方 `agent-assets` / `gateway-site` / `tools` / `message` / `media` / `media-worker-ffmpeg` / `catalog` 一起重启）；`oauthStateSigningSecret` 同时影响 `tools` 与 `website`；各业务 URI 各自独立轮换。
- **先核对键名与形状**：401/403、`password authentication failed`、URI 解析失败、回调验证失败，多数是键名拼错、值带换行、host 用了实例 endpoint、或与平台后台不一致。核对时不要打印值。
- **确认键数**：`faary/secrets` 登记 64 个、`cloudflare/secrets` 1 个、`development/secrets` 2 个；对不上时先查是否有未登记的新键，再把本文件补上。
- **不要 `kubectl describe secret` 后贴到 Issue**：它虽然只显示字节数，但同一条命令稍改参数就会打印明文；排查只贴键名。
