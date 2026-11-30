# Agent Note: faary Secret `secrets` 的第三方集成键（SendBlue / WhatsApp / TikTok / Instagram）

Status: implemented

## Problem

`faary` 命名空间里的线上业务要接多个第三方消息/社交平台：SendBlue（iMessage/SMS）、WhatsApp Cloud API、TikTok 与 Instagram 的开放平台。每个渠道都需要一组凭据与标识——API key、webhook 签名密钥、发信号码、phone number ID、OAuth client、回调地址与验证 token。`faary` 命名空间的 Secret `secrets` 此前只有数据库键（`rds*`）与模型接入键（`ai*`），没有这些第三方集成的约定，见 [模型接入 note](2026-11-30-add-faary-ai-credentials.md)。

如果这些参数散落在部署清单、ConfigMap 与各平台后台之间，同一份接入配置就分成多个来源：轮换 token、换号码或改回调地址时漏改一处，只会表现为运行时的 401/403 或 webhook 签名校验失败；密钥一旦写进仓库清单就是永久的历史泄露。用户 2026-11-30 已在集群侧确认这些键（16 个）都在 `faary/secrets` 里，要求本仓库只登记键名，不做验证；其中 `instagramAppId` 线上早已存在，本仓库此前漏记，同日补登。

## Decision

`faary` 命名空间 Secret `secrets` 登记 16 个第三方集成键（2026-11-30 由人在集群侧确认；TikTok 的 `tiktokRedirectUri` 是首批 14 个之后同日补充的，`instagramAppId` 线上已有、同日补登），按平台前缀分成四组。Instagram 的 `instagramAppSecret` / `instagramConfigId` / `instagramRedirectUri` 三个键最初录入时少打了一个 `a`（`instgram*`），同日已在集群侧修正为 `instagram*`；`instagramAppId` 不受该拼写问题影响。下表与文档按修正后的键名记录。本仓库只记录键名与用途、不保存值、不做连通性校验：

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

- **Instagram 的键是 `instagram*`**（`instagramAppId` / `instagramAppSecret` / `instagramConfigId` / `instagramRedirectUri`，四个）。其中后三个线上曾短暂写成 `instgram*`，已修正；`instagramAppId` 一直存在、不受影响。应用读取处与清单都按 `instagram*` 写，旧日志或旧交付物里的 `instgram*` 属于历史拼写。
- **前缀即平台**：`sendBlue*` 对应 SendBlue，`whatsApp*` 对应 WhatsApp Cloud API（注意驼峰是 `whatsApp`，不是 `Whatsapp` / `WhatsApp`），`tiktok*` 对应 TikTok 开放平台，`instagram*` 对应 Instagram。同一平台的键一起轮换、一起核对。
- **`whatsAppVerifyToken` / `whatsAppAppSecret` 与 `instagramAppSecret` 是入站 webhook 的钥匙**：值必须与平台后台（Meta 应用设置、webhook 订阅）一致；不一致时回调 URL 验证不通过或签名校验失败，消息进不来。`whatsAppPhoneNumberId`、`instagramAppId`、`instagramConfigId`、`instagramRedirectUri`、`tiktokRedirectUri` 也必须与平台侧登记值一致（两个回调地址差一个斜杠或大小写都会被拒）。
- **归属与既有键相同**：Secret 由人在集群侧维护，`apply.sh` 不创建也不回收，`--list-prune` 不报告它。本仓库的 `account` / `message` / `tools` 三个服务（2026-11-30 新增）已用 `secretKeyRef` 引用这些键，其余清单仍不引用；新增工作负载同样只写 `secretKeyRef`，不要把值复制进清单。三服务的注入方式见 [三服务 note](2026-11-30-add-faary-account-message-tools-services.md)。
- **不做校验**：按要求只登记、不联调。拼错号码、token 过期、签名密钥或回调地址与平台不一致，都只在运行时暴露（401/403、签名失败、回调验证失败），排查先核对 Secret 里的键与平台后台，不要打印值。
- **轮换**：在平台侧重新生成后同时更新对应键，再重启（或滚动更新）消费它的工作负载——环境变量不热更新。SendBlue 的 key ID/secret、WhatsApp token、TikTok client secret 与 `tiktokCredentialEncryptionKey` 的轮换各按平台流程走；`tiktokCredentialEncryptionKey` 一旦替换，此前用它加密存储的用户凭据需要能解密或重新授权，不能直接换掉。
- **文档落点**：README 的「`faary` 的 Secret `secrets` 与业务容器」一节列出全部 23 个键（数据库 4、模型 3、第三方集成 16）；PROJECT_STRUCTURE 的 `namespaces/faary/` 行与 `namespaces/faary/temporal-values.yaml` 的前提注释同步列出分组（Temporal 不使用这些键）。

## Alternatives considered

- **每个平台用一个键存 JSON（如 `sendBlue: {"keyId": …, "secret": …, …}`）**——Secret 键少，但消费方（HTTP 客户端、SDK、webhook 校验）要的是独立参数，容器侧得先解析 JSON，字段拼错只会在运行时暴露。落选：与 `ai*` 键的取舍一致，一项配置一个键。
- **把非密钥（`sendBlueFromNumber`、`whatsAppPhoneNumberId`、`tiktokClientKey`、`instagramAppId`、`instagramConfigId`、`instagramRedirectUri`、`tiktokRedirectUri`）放 ConfigMap，只把密钥留 Secret**——更符合最小暴露原则；但这些是同一份接入配置的一半，分开后改号码/回调地址容易只改一处，且平台参数往往一起换。落选：同源、同处维护。
- **沿用最初录入的 `instgram*` 拼写**——可以少改一次集群；但拼写错误的键会一直被应用、清单与日志复制，且与 `instagram` 的常规写法不一致。落选：在集群侧把 Secret 键改成 `instagram*` 再按新键名记录。
- **先联调验证每个平台再写文档**——能确认用途与取值；但用户明确要求不验证，且本仓库不含应用代码、无法端到端跑通，验证成本高于收益。落选：文档只登记键名并标注「用途按键名推断」。
- **用全大写键名与容器环境变量同名**——与 Secret 现有 camelCase 风格（`rdsTemporalPassword`、`aiBase`）冲突，也把应用的变量名固化进 Secret。落选。

## Consequences

- 16 个键集中在一个 Secret 里，应用按 `secretKeyRef` 取用；换渠道或轮换凭据只改 Secret 并重启工作负载，不需要动仓库清单。
- 其中 8 个是明文凭据（`sendBlueApiKeySecret`、`sendBlueSigningSecret`、`whatsAppToken`、`whatsAppAppSecret`、`whatsAppVerifyToken`、`tiktokClientSecret`、`tiktokCredentialEncryptionKey`、`instagramAppSecret`）：能读该 Secret、或 `kubectl exec` 进挂了它的 Pod 的人都能拿到。仓库、文档、日志、Issue 都不得出现值。
- 未做校验意味着用途描述（尤其 SendBlue 与 TikTok 的具体调用方式）只是按平台约定的推断；应用实际读取的键与平台侧配置才是权威，发现不一致时改文档而不是改 Secret 键名。
- `instagramAppSecret` / `instagramConfigId` / `instagramRedirectUri` 三个键曾以 `instgram*` 短暂存在，现已修正为 `instagram*`；若旧日志、旧清单或旧对话里出现 `instgram*`，按历史拼写处理，不要反向改回。
- 现有 Temporal、四个 worker 都不读这 16 个键，新增它们不影响已装组件。
