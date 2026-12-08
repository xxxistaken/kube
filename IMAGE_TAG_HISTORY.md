# 镜像与版本更新记录

本仓库所有镜像 tag 与版本 pin 的**唯一记录处**：当前用哪个 tag、什么时候从哪个 tag 换到哪个 tag、为什么换。`README.md`、`PROJECT_STRUCTURE.md` 与 `.agents/notes/` 只链接到这里，不重复 tag，避免同一事实散落多处、只改一半。

改动任何 `image:` 或 Temporal 的 chart / UI 版本时，在同一变更里更新本文件的「当前版本」与「更新历史」两节。

## 当前版本

下表是各清单与 values 里此刻的取值，与文件内容一一对应；发现不一致时以清单/values 为准并修正本表。

| 单元 | 工作负载 / 位置 | 容器 | 镜像 | 当前 tag | 备注 |
| --- | --- | --- | --- | --- | --- |
| `faary` | `agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-sub-task-demo` / `agent-bridge` | 主容器 | `faary/agent-worker` | `0.0.19` | 五份清单同一镜像、不同 `command` 入口；0.0.11 起 dispatcher / guest 支持 `THINK_LEVEL` 与 facilities 的 think level 覆盖，0.0.12 修正 think 覆盖的 JSON 字符串解析，0.0.13 修正 `create_chat_options` activity 未声明 async，0.0.14 增加 trigger 唤醒并把 OAuth 完成事件接进对话，0.0.15 把 bridge 的事件轮询从 `ConnectionService.ClaimOAuthCompletionEvent` 换到 `ToolEventService.ClaimToolEvent`（`event_types=["oauth.completed"]`，正文在 `payload_json`），0.0.16 让 `temporal__send_message` / `ActivitySendMessage` 支持 image / document / WhatsApp template 出站；0.0.17 让 facilities 内容覆盖（dispatcher / guest 指令、技能正文）对所有会话（含游客）生效，取消 `config:developer-list` 门控（该名单只剩 run 链接用途）；0.0.18 增加 guest onboarding handoff：游客注册/绑定成功后 guest workflow 静默生成交接摘要、写 `target=dispatcher` 的 trigger 并 signal `dispatch-{uid}`，随后把 guest session 备份改名；清单只换 tag，环境变量与 migration 仍 `0.0.3`，通用桶 rename 需要 `s3:DeleteObject`（2026-12-07 已连同 `s3:DeleteObjectVersion` 补入角色）；0.0.19 增加 `tiktok_shop` 账号平台白名单、媒体消息 caption 与 content 都为空时把 run 链接写进 caption、每轮记录 token 用量日志；清单只换 tag，环境变量与 migration（仍 `0.0.3`）不变 |
| `faary` | `agent-worker-activities` | init `migrate` | `faary/agent-worker-migration` | `0.0.3` | golang-migrate v4.20.1，`agent_worker` 库专用（`agent-assets` 另用自己的迁移镜像）；0.0.2 更新 guest 会话 schema，0.0.3 增加 `trigger_message` 与登录用户 dispatch history 的 uid 唯一索引 |
| `faary` | `account` | init `migrate` + 主容器 | `faary/account` | `0.0.5` | 两处是同一镜像，必须一起改；2026-12-07 由 0.0.4 升来 |
| `faary` | `message` | init `migrate` + 主容器 | `faary/message` | `0.0.9` | 两处是同一镜像，必须一起改；2026-12-08 由 0.0.8 升来 |
| `faary` | `tools` | init `migrate` + 主容器 | `faary/tools` | `0.0.6` | 两处是同一镜像，必须一起改；2026-12-08 由 0.0.5 升来 |
| `faary` | `shortlink` | init `migrate` + 主容器 | `faary/shortlink` | `0.0.1` | 两处是同一镜像，必须一起改；短链服务（HTTP `:8000` + gRPC `:50050`，库 `faary_shortlink`） |
| `faary` | `website` | 主容器 | `faary/website` | `0.0.7` | 官网 / 渠道绑定页 / OAuth 回调转发，只暴露 HTTP `:8000`，无数据库；2026-12-08 升至 0.0.7 |
| `faary` | `agent-assets` | init `migrate` | `faary/agent-assets-migration` | `0.0.3` | golang-migrate v4.20.1（ENTRYPOINT 为 `migrate -path /migrations`），只在这个 Deployment 的 init 容器；与主镜像各自一条版本线；0.0.2 把迁移文件从 `1-init.*` 改为 `1_init.*`（golang-migrate 只识别 `_` 分隔的 `{version}_{title}.up|down.sql`，连字符文件名会被忽略）；0.0.3 新增 `2_markdown_s3_only`（存量 Markdown 有内联正文时失败、删除 `content_s3_key`、增加 `ck_assets_content_by_type`） |
| `faary` | `agent-assets` | 主容器 | `faary/agent-assets` | `0.0.5` | agent 资产服务，只暴露 gRPC `:50050`；元数据与外部链接 URL 存 Postgres 库 `agent_assets`，Markdown 正文一律存 Cloudflare R2 bucket `faary-assets`（对象 key `markdown/<资产 key>`）；0.0.4 起 `assets.content` 只存外部链接 URL，`AGENT_ASSETS_INLINE_CONTENT_LIMIT` 由 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES` 取代（旧变量作为 deprecated 回退，默认仍 4096）；0.0.5 起 `ReadMarkdown` 在 `address.key` 为空时可从 `address.cdn_address` 剥离 `AGENT_ASSETS_CDN_PREFIX` 得到 key（key 优先；前缀为空或不匹配时不回退），清单把该前缀设为 `https://gateway.faary.ai/s/`，`cdn_address` 形如 `https://gateway.faary.ai/s/<资产 key>` |
| `faary` | Temporal（Helm release `temporal`） | server / worker 等 chart 渲染对象 | chart `temporal` | `1.8.0`（appVersion `1.32.2`） | Helm 管理，不经 kustomize |
| `faary` | `temporal-web` | `web` | `temporalio/ui`（chart 默认仓库） | `2.58.1` | 在 `faary/temporal-values.yaml` 里 pin，覆盖 chart 默认 |
| `development` | Temporal（Helm release `temporal`） | server / worker 等 chart 渲染对象 | chart `temporal` | `1.8.0`（appVersion `1.32.2`） | 同上，本地集群 |
| `development` | `temporal-web` | `web` | `temporalio/ui` | `2.58.1` | 同上 |
| `development` | `postgres` StatefulSet | 主容器 | `postgres` | `18.7-trixie` | 本地开发数据库，库/用户 `faary` |
| `development` | `valkey` StatefulSet | 主容器 | `valkey/valkey` | `9-trixie` | 本地缓存，AOF 持久化 + 密码 |
| `cloudflare` | `cloudflared` Deployment | 主容器 | `cloudflare/cloudflared` | `2026.12.0` | Tunnel connector，2 副本；2026-12-08 由 2026.11.2 升来 |
| `facilities` | `valkey` Deployment | 主容器 | `valkey/valkey` | `9-trixie` | 开发期临时键值服务，无持久化、无密码 |
| `facilities` | `site` Deployment | 主容器 | `facilities/site` | `0.0.10` | 内部运维站点（vinext / Next.js），镜像 nonroot、容器监听 3000；提供 Valkey 可编辑键的读写界面，0.0.10 起白名单为 25 个键（新增 `override:worker-instructions` / `override:worker-think`，即 dispatcher 派发的 worker 子任务 agent 的指令与思考深度；`override:worker-think` 复用 think level 校验），think level 取值限定 `off` / `low` / `medium` / `high` / `max`，并对登记了 schema 的键做格式校验 |
| `facilities` | `gotenberg` Deployment | 主容器 | `gotenberg/gotenberg` | `8` | 独立无状态文档渲染服务（HTTP `:3000`）；2026-12-08 从 `faary` 迁来，由 `faary` 的 `tools` / `website` 通过 `http://gotenberg.facilities:3000` 调用，入站 NetworkPolicy 只放行 `faary` → 3000 |

> 上表 `faary/` 开头的镜像属于 ECR 仓库 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/`；清单里必须写完整镜像名，不要只写短名。`facilities/site` 同理属于同一 ECR 账号下的 `facilities/` 前缀。

## 更新历史

按时间从旧到新。「旧 tag」为 `—` 表示该镜像首次入库。「原因」只写提交信息、values 注释或 note 里确实记着的内容；查不到就写「未记录」，不要事后猜。

| 日期 | 单元 | 镜像 | 旧 tag | 新 tag | 原因 | 记录 |
| --- | --- | --- | --- | --- | --- | --- |
| 2026-11-14 | `development` | `postgres` | — | `18.7-trixie` | 引入本地开发用的 PostgreSQL | `08f4d8b` |
| 2026-11-19 | `development` | `valkey/valkey` | — | `9-trixie` | 引入本地开发用的 Valkey（AOF 持久化、密码认证） | `da27577` |
| 2026-11-24 | `development` | chart `temporal`（含 `temporalio/ui` 默认 tag） | — | chart `1.8.0` / appVersion `1.32.2` | 引入本地 Temporal（Helm release） | `91d6472` |
| 2026-11-25 | `development` | `temporalio/ui` | `2.56.1`（chart 1.8.0 默认） | `2.58.1` | chart 默认 UI 的 CSP 用 `script-src 'strict-dynamic'` + sha256，Chrome 158+ 会整页白屏；2.58.1 改用 `'self'` 修复，故显式 pin | `94b3b49`，见 values 注释 |
| 2026-11-29 | `faary` | chart `temporal` / `temporalio/ui` | — | chart `1.8.0` / UI `2.58.1` | 线上 Temporal 的 values 入库，沿用同一 UI pin | `335c398` |
| 2026-11-29 | `cloudflare` | `cloudflare/cloudflared` | — | `2026.11.2` | 引入 Cloudflare Tunnel connector | `e5e888c` |
| 2026-11-30 | `faary` | `faary/agent-worker` | — | `0.0.1` | 四个 worker Deployment 首次入库 | `479d9a1` |
| 2026-11-30 | `faary` | `faary/agent-worker-migration` | — | `0.0.1` | `agent-worker-activities` 的 init 迁移镜像首次入库 | `479d9a1` |
| 2026-11-30 | `faary` | `faary/account` / `faary/message` / `faary/tools` | — | `0.0.1` | 三个业务服务首次入库 | `b89bf40` |
| 2026-11-30 | `faary` | `faary/account` | `0.0.1` | `0.0.2` | 配合 gRPC 认证（`GRPC_AUTH_TOKEN`）与 `account` 的 `CODE_HASH_KEY` 上线；0.0.1 会在配置校验阶段退出 | `8e3c9dc`，见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-grpc-auth-token.md) |
| 2026-11-30 | `faary` | `faary/agent-worker` | `0.0.1` | `0.0.2` | 同轮：worker 侧带 gRPC 客户端 token 调 message / tools | `8e3c9dc`，见 [note](.agents/notes/implemented/feature/2026-11-30-add-faary-grpc-auth-token.md) |
| 2026-12-01 | `faary` | `faary/message` | `0.0.1` | `0.0.2` | 未记录（提交信息只写 bump） | `ca4a27b` |
| 2026-12-01 | `faary` | `faary/agent-worker` | `0.0.2` | `0.0.3` | 未记录（提交信息只写 bump） | `be06d37` |
| 2026-12-01 | `faary` | `faary/agent-worker` | `0.0.3` | `0.0.4` | 未记录（提交信息只写 bump） | `523c4a3` |
| 2026-12-01 | `faary` | `faary/message` | `0.0.2` | `0.0.3` | 未记录（提交信息只写 bump） | `218d0aa` |
| 2026-12-01 | `faary` | `faary/message` | `0.0.3` | `0.0.4` | 未记录（提交信息只写 bump 与 headless Service，diff 里只有 tag 与 `ACCOUNT_GRPC_ADDR`） | `a40ced2` |
| 2026-12-01 | `faary` | `faary/account` | `0.0.2` | `0.0.3` | 未记录（提交信息只写 bump） | `0f76ab2` |
| 2026-12-01 | `faary` | `faary/message` | `0.0.4` | `0.0.5` | 未记录（提交信息只写 bump） | `0f76ab2` |
| 2026-12-01 | `faary` | `faary/tools` | `0.0.1` | `0.0.2` | 未记录（提交信息只写 bump） | `0f76ab2` |
| 2026-12-01 | `faary` | `faary/agent-worker` | `0.0.4` | `0.0.5` | 更新 `agent-worker-dispatcher` 的 system prompt（镜像内置内容变更；四个 Deployment 同一镜像，一起升） | 见 [worker note](.agents/notes/implemented/feature/2026-11-30-add-faary-agent-worker-deployments.md) |
| 2026-12-01 | `facilities` | `valkey/valkey` | — | `9-trixie` | 引入开发期临时 Valkey（单副本、无持久化、无密码，用于把调试数据写进被排查的服务） | 见 [note](.agents/notes/implemented/feature/2026-12-01-add-facilities-valkey.md) |
| 2026-12-01 | `faary` | `faary/website` | — | `0.0.1` | 新增官网 / 渠道绑定页 / 资产短链渲染 / OAuth 回调转发服务（首个清单，`Deployment` + `Service`） | `41eb3b9` |
| 2026-12-01 | `faary` | `faary/website` | `0.0.1` | `0.0.2` | 未记录（提交信息只写 bump，并列出去掉 `brain` 的 gRPC 环境变量） | `d03df30` |
| 2026-12-01 | `faary` | `faary/message` | `0.0.5` | `0.0.6` | 未记录（提交信息只写 `message 升级到0.0.6`） | `f5a2f91` |
| 2026-12-01 | `faary` | `faary/agent-worker` | `0.0.5` | `0.0.6` | 用作 facilities 动态配置 `agent-worker-dispatcher` 的 system prompt：facilities 地址仍只在 `agent-worker-activities` 的 `FACILITIES_REDIS_HOST`，dispatcher 本身不注入；四个 Deployment 同一镜像，一起升 | 见 [worker note](.agents/notes/implemented/feature/2026-11-30-add-faary-agent-worker-deployments.md) |
| 2026-12-02 | `facilities` | `facilities/site` | — | `0.0.4` | 新增内部运维站点（vinext / Next.js 前端，nonroot、容器监听 3000；单副本 + Service:3000 + 只放行 cloudflare 入站的 NetworkPolicy），当前只提供 Valkey 可编辑键的读写界面 | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-02 | `faary` | `faary/agent-worker` | `0.0.7` | `0.0.8` | 外部工具确认改为零信任执行：写工具返回 `wait_confirmation` 时，运行时把挑战与 canonical 参数冻结进 session state（`custom.pending_tool_confirmations`），模型只拿 `pending_id` / 摘要 / 过期时间；用户确认后由内置控制工具用当前入站消息 id 执行，`confirmation_id` 与 `confirmed_by_message_id` 不再经过模型。无新增环境变量、`agent_worker` schema 不变，四个 Deployment 同一镜像，一起升；`dispatcher` 与 `activities` 必须同版本 | 见 [worker note](.agents/notes/implemented/feature/2026-11-30-add-faary-agent-worker-deployments.md) |
| 2026-12-03 | `facilities` | `facilities/site` | `0.0.4` | `0.0.6` | 可编辑键从只有 dispatcher prompt 扩到 18 个（dispatcher system prompt、8 组 skill 的 description/instructions、developer list），并在保存前与写入前对登记了 zod schema 的键做格式校验；未登记 schema 的键仍按任意文本放行 | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-03 | `faary` | `faary/agent-worker` | `0.0.8` | `0.0.9` | dispatcher 增加 `AI_CLIENT`（Secret 键 `aiClient`，`openai` / `gemini`）与固定值 `USE_FACILITIES=true`，完成 facilities 对接；facilities 地址仍只在 `agent-worker-activities` 的 `FACILITIES_REDIS_HOST`，四个 Deployment 同一镜像一起升 | 见 [note](.agents/notes/implemented/feature/2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md) |
| 2026-12-04 | `facilities` | `facilities/site` | `0.0.6` | `0.0.7` | 可编辑键白名单新增 `override:guest-instructions`（游客对话 system prompt），总数到 19；该键未登记 zod schema，按任意文本放行 | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-04 | `faary` | `faary/agent-worker` | `0.0.9` | `0.0.10` | 支持 guest 类型消息：bridge 对 uid=0 的入站消息按 `identity_id` 路由到 `guest-{identity_id}` 与 `guest` 任务队列；新增 `agent-worker-guest` Deployment 承载 `GuestWorkflow`，activities 新增 `ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN`。五份清单同一镜像一起升，需与 migration 0.0.2 同轮发布 | 见 [guest note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-guest.md) |
| 2026-12-04 | `faary` | `faary/agent-worker-migration` | `0.0.1` | `0.0.2` | 更新 `agent_worker` 数据库 schema（guest 会话所需变更）；与 worker 0.0.10 同轮发布，由 activities 的 init 容器 `migrate ... up` 在 worker 启动前应用 | 见 [guest note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-guest.md) |
| 2026-12-04 | `facilities` | `facilities/site` | `0.0.7` | `0.0.8` | 可编辑键白名单新增 `override:dispatcher-think` 与 `override:guest-think`（dispatcher / 游客对话的思考深度），总数到 21；两键都登记了 zod schema，内容先按 JSON 解析再限定为 `off` / `low` / `medium` / `high` / `max`，所以必须保存为 JSON 字符串（如 `"high"`） | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-04 | `faary` | `faary/agent-worker` | `0.0.10` | `0.0.11` | dispatcher / guest 新增 `--think-level` / `THINK_LEVEL`（默认 `high`，按 `AI_CLIENT` 映射成 openai `reasoning.effort` 或 gemini `thinking_config.thinking_level`），并读取 facilities 的 `override:dispatcher-think` / `override:guest-think` 做动态覆盖（只受 `USE_FACILITIES` 控制，不查 developer）；五份清单同一镜像一起升，migration 仍 `0.0.2` | 见 [think level note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-think-level.md) |
| 2026-12-04 | `faary` | `faary/agent-worker` | `0.0.11` | `0.0.12` | 修正 facilities think 覆盖的解析：worker 改用 `ThinkLevelAdapter.validate_json`（0.0.11 用 `validate_python`，读不到站点写入的 JSON 字符串 `"high"`，会静默回退默认值）。清单只换 tag，`THINK_LEVEL` / `USE_FACILITIES` 不变，migration 仍 `0.0.2` | 见 [think level note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-think-level.md) |
| 2026-12-04 | `faary` | `faary/agent-worker` | `0.0.12` | `0.0.13` | 修复 `create_chat_options` activity 未声明 async 的 bug（0.0.11 引入，同步 `def` 与本 worker 其它 activity 的 `async def` 不一致）；清单只换 tag，环境变量与 migration 不变 | 见 [think level note](.agents/notes/implemented/feature/2026-12-04-add-faary-agent-worker-think-level.md) |
| 2026-12-04 | `faary` | `faary/account` | `0.0.3` | `0.0.4` | 未记录（提交信息只写 bump 与新增 FastMoss / dev-reset 环境变量，未说明 account 的具体变更） | 上游 commit `03c2814`，见 [note](.agents/notes/implemented/feature/2026-12-04-bump-faary-services-fastmoss-dev-reset.md) |
| 2026-12-04 | `faary` | `faary/message` | `0.0.6` | `0.0.7` | 未记录（提交信息只写 bump 与新增 FastMoss / dev-reset 环境变量；同轮清单新增 `DEV_RESET_COMMAND_ENABLED=true`，是否与镜像强绑定未确认） | 上游 commit `03c2814`，见 [note](.agents/notes/implemented/feature/2026-12-04-bump-faary-services-fastmoss-dev-reset.md) |
| 2026-12-04 | `faary` | `faary/tools` | `0.0.2` | `0.0.4` | 未记录（提交信息只写 bump 与 FastMoss / dev-reset；同轮清单新增 `FASTMOSS_API_KEY` / `FASTMOSS_CACHE_TTL=1m`，FastMoss 接入是否从 0.0.4 起生效未确认） | 上游 commit `03c2814`，见 [note](.agents/notes/implemented/feature/2026-12-04-bump-faary-services-fastmoss-dev-reset.md) |
| 2026-12-04 | `faary` | `faary/website` | `0.0.2` | `0.0.3` | 未记录（提交信息只写 bump，未说明 website 的具体变更） | 上游 commit `03c2814`，见 [note](.agents/notes/implemented/feature/2026-12-04-bump-faary-services-fastmoss-dev-reset.md) |
| 2026-12-06 | `faary` | `faary/agent-worker` | `0.0.13` | `0.0.14` | 支持 trigger 唤醒：workflow 读取 `trigger_message` 并在模型消费后标记已读；bridge 新增 tools 事件循环，轮询 `ClaimOAuthCompletionEvent`，把 OAuth 完成事件写成 trigger 后以 `trigger` 信号唤醒 `dispatch-{uid}`。清单只换 tag 并给 bridge 新增 `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN`；五份清单同一镜像，一起升 | 见 [note](.agents/notes/implemented/feature/2026-12-06-add-faary-agent-worker-trigger-oauth.md) |
| 2026-12-06 | `faary` | `faary/agent-worker-migration` | `0.0.2` | `0.0.3` | 在 guest schema 之后追加 `trigger_message`（OAuth 完成事件唤醒 agent）与登录用户 dispatch history 的 `(uid, message_id) where uid > 0` 唯一索引；与 worker 0.0.14 同轮发布，由 activities 的 init 容器 `migrate ... up` 在 worker 启动前应用 | 见 [note](.agents/notes/implemented/feature/2026-12-06-add-faary-agent-worker-trigger-oauth.md) |
| 2026-12-07 | `faary` | `faary/tools` | `0.0.4` | `0.0.5` | tools 新增数据表（随镜像内 `migrate` init 容器自动迁移），并新增 SMTP 邮件、Cloudflare R2 与 Gotenberg 配置 | 见 [note](.agents/notes/implemented/feature/2026-12-07-add-faary-gotenberg-and-tools-email-r2.md) |
| 2026-12-07 | `faary` | `faary/website` | `0.0.3` | `0.0.5` | 与 `tools` `0.0.5` 对齐升级，并注入 `GOTENBERG_URL` | 见 [note](.agents/notes/implemented/feature/2026-12-07-add-faary-gotenberg-and-tools-email-r2.md) |
| 2026-12-07 | `faary` | `gotenberg/gotenberg` | — | `8` | 新增独立无状态 Gotenberg 文档渲染服务（Deployment + ClusterIP Service `:3000`），供 `tools` 与 `website` 通过 `GOTENBERG_URL=http://gotenberg:3000` 调用 | 见 [note](.agents/notes/implemented/feature/2026-12-07-add-faary-gotenberg-and-tools-email-r2.md) |
| 2026-12-07 | `faary` | `faary/website` | `0.0.5` | `0.0.6` | 未记录（用户要求升级到 `0.0.6`） | 本次变更 |
| 2026-12-07 | `faary` | `faary/account` | `0.0.4` | `0.0.5` | 未记录（用户要求升级到 `0.0.5`） | 本次变更 |
| 2026-12-07 | `faary` | `faary/message` | `0.0.7` | `0.0.8` | 未记录（用户要求升级到 `0.0.8`） | 本次变更 |
| 2026-12-08 | `faary` | `faary/message` | `0.0.8` | `0.0.9` | 未记录（用户要求升级到 `0.0.9`） | 本次变更 |
| 2026-12-08 | `faary` | `faary/shortlink` | — | `0.0.1` | 新增短链服务 `shortlink`（Deployment + ClusterIP/headless Service，HTTP `:8000` + gRPC `:50050`，init `migrate` 连接 `faary_shortlink` 库） | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-shortlink-service.md) |
| 2026-12-08 | `faary` | `faary/website` | `0.0.6` | `0.0.7` | 未记录（用户要求升级到 `0.0.7`） | 本次变更 |
| 2026-12-08 | `faary` | `faary/tools` | `0.0.5` | `0.0.6` | 未记录（用户要求升级到 `0.0.6`） | 本次变更 |
| 2026-12-08 | `cloudflare` | `cloudflare/cloudflared` | `2026.11.2` | `2026.12.0` | 上游 12 个 commit（GitHub compare `2026.11.2...2026.12.0`）：账号区域变更后的重连会先重新拉取 bootstrap 元数据并刷新 QUIC 的 SNI（TUN-11062），边缘返回的 `RateLimitExceeded`（tunnel 连接数上限）改为按永久错误处理并给出明确报错、不再继续重试（TUN-11063），新增 bootstrap 与 region-change 指标（TUN-11366），更新 distroless 基础镜像 digest；清单只换 tag，参数（`--no-autoupdate`、`--metrics 0.0.0.0:2000`）、`TUNNEL_TOKEN`、`/ready` 探针与 2 副本不变；未 apply（非 development 单元由人执行） | 本次变更 |
| 2026-12-07 | `faary` | `faary/agent-worker` | `0.0.14` | `0.0.15` | bridge 的 OAuth 完成事件轮询迁移到 `ToolEventService`：`ClaimToolEvent(event_types=["oauth.completed"])` / `AckToolEvent` / `FailToolEvent`，事件正文从 `payload_json` 解析，非 `oauth.completed` 类型直接 `FailToolEvent(retryable=false)` 丢弃；清单只换五处 tag，环境变量与 migration（仍 `0.0.3`）不变，需与 tools `0.0.5`（含 `ToolEventService` 与 `000005_tool_events` 迁移）配对 | 见 [note](.agents/notes/implemented/feature/2026-12-06-add-faary-agent-worker-trigger-oauth.md) |
| 2026-12-07 | `faary` | `faary/agent-worker` | `0.0.16` | `0.0.17` | facilities 内容覆盖取消 developer 门控：`USE_FACILITIES` 成为唯一开关，dispatcher 指令、技能 description / instructions、guest 指令对所有会话（含 `uid=0` 游客）生效，`config:developer-list` 只剩 run 链接用途；清单只换五处 tag 并把 dispatcher / guest 的注释改成现状，无新环境变量、无新 Secret 键，migration 仍 `0.0.3`；0.0.17 改变了 workflow 的 activity 命令序列，在途 workflow 重放会报非确定性错误，发布前先 drain / terminate | 见 [global override note](.agents/notes/implemented/architecture/2026-12-07-faary-facilities-content-override-global.md) |
| 2026-12-07 | `faary` | `faary/agent-worker` | `0.0.17` | `0.0.18` | guest onboarding handoff：游客注册/绑定成功后，guest workflow 静默跑一轮 `(!handoff)` 生成交接摘要（注册轮本身不回复用户），写一条 `target=dispatcher` 的 `trigger_message`（`event_type: guest.onboarding_handoff`，含 channel 与摘要）并以 signal-with-start 唤醒 `dispatch-{uid}`；随后把 guest session 的 S3 对象改名到 `.backup.<UTC 时间戳>`，避免注销后重新注册读回旧对话。清单只换五处 tag，无新环境变量 / Secret 键，migration 仍 `0.0.3`；通用桶的 rename 是 copy + delete，SA `agent-worker` 的 IAM 策略需要 `s3:DeleteObject`（2026-12-07 已连同 `s3:DeleteObjectVersion` 补入；[SA note](.agents/notes/implemented/architecture/2026-11-30-add-faary-agent-worker-service-account.md) 记录的原策略只有 List/Get/Put）；0.0.18 只在 `run_agent()` 返回后新增命令，正常在途 guest 对话重放不受影响；恰好停在收尾边界的 `guest-{identity_id}` 会报非确定性错误，terminate 后按新代码重来 | 见 [handoff note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-guest-handoff.md) |
| 2026-12-07 | `faary` | `faary/agent-worker` | `0.0.15` | `0.0.16` | 出站消息类型放开：`temporal__send_message` / `ActivitySendMessage` 支持 `text` / `image` / `document` / WhatsApp `template`，透传 `media_url` / `media_id` / `mime_type` / `filename` / `caption` / `template_*`，形状校验在 activity 模型内；清单只换五处 tag，无新环境变量、无新 Secret 键，migration 仍 `0.0.3`，依赖 message 能投递这些类型（当前 pin 的 `0.0.8` 已含） | 见 [note](.agents/notes/implemented/feature/2026-12-07-add-faary-agent-worker-outbound-message-types.md) |
| 2026-12-08 | `faary` | `faary/agent-worker` | `0.0.18` | `0.0.19` | 上游 4 个 commit：账号连接平台白名单 `_ACCOUNT_PLATFORMS` 增加 `tiktok_shop`（与 `tiktok` 是两条独立授权，只给 TikTok Shop 联盟数据；指令同步说明差异，工具层只做白名单校验，实际能否授权取决于 tools 服务是否部署并配置 `TIKTOK_SHOP_APP_KEY` / `TIKTOK_SHOP_APP_SECRET` / `TIKTOK_SHOP_REDIRECT_URI`）、媒体消息 caption 与 content 都为空时把 developer run 链接写进 caption（0.0.18 及以前写进 content 且没有 caption 可回退，链接不可见）、每轮 agent 结束记录一行 `agent round usage` token 用量日志、技能文案归属改为运营（仅文档）；清单只换五处 tag 并把 dispatcher 注释补上新行为，无新环境变量 / Secret 键，migration 仍 `0.0.3`；未新增 workflow 命令，在途 workflow 无需 drain | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md) |
| 2026-12-08 | `facilities` | `gotenberg/gotenberg` | `8` | `8` | 从 `faary` 迁到 `facilities`：Deployment + ClusterIP Service `gotenberg:3000` 整体移动，并新增只放行 `faary` → 3000 的 NetworkPolicy；`faary` 的 `tools` / `website` 的 `GOTENBERG_URL` 改为 `http://gotenberg.facilities:3000`。镜像 tag 不变，faary 里的旧对象需人确认后手工删除 | 见 [note](.agents/notes/implemented/architecture/2026-12-08-move-faary-gotenberg-to-facilities.md) |
| 2026-12-08 | `faary` | `faary/agent-assets` | — | `0.0.2` | 新增 agent 资产服务（gRPC `:50050`，Postgres 库 `agent_assets` + Cloudflare R2 bucket `faary-assets`），首次入库；清单带 `agent-assets-migration` init 容器与放行 `faary` / `cloudflare` → 50050 的 NetworkPolicy | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md) |
| 2026-12-08 | `faary` | `faary/agent-assets-migration` | — | `0.0.1` | `agent-assets` 的 init 迁移镜像首次入库（golang-migrate v4.20.1，`-path /migrations`），由 init 容器 `migrate ... up` 在主容器启动前应用 | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md) |
| 2026-12-08 | `faary` | `faary/agent-assets` | `0.0.2` | `0.0.3` | 服务代码无变化（`service-0.0.2..service-0.0.3` 只改迁移文件名、文档与测试字符串），随迁移镜像 `0.0.2` 同轮发布，保证清单两个 tag 来自同一提交 `2dc7c36`；环境变量、Secret 键与 schema 表结构不变；未 apply（`faary` 非 development 单元，由人执行） | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md) |
| 2026-12-08 | `faary` | `faary/agent-assets-migration` | `0.0.1` | `0.0.2` | 修正迁移文件名：`1-init.*` 改为 golang-migrate 要求的 `1_init.*`；旧文件名不被解析器识别，`migrate -path /migrations up` 会找不到迁移、init 容器失败；schema 内容不变（仍是初始 `1_init`），只换 init 镜像 tag | 见 [note](.agents/notes/implemented/feature/2026-12-08-add-faary-agent-assets.md) |
| 2026-12-08 | `facilities` | `facilities/site` | `0.0.8` | `0.0.9` | 可编辑键白名单新增 `post-writing`（帖子创作）技能的一对覆盖键 `override:skill-post-writing-description` / `-instructions`，总数 21 → 23、技能 8 组 → 9 组；两键未登记 zod schema，按任意文本放行。读取方是 worker 的 `post-writing` 内置技能：当前 pin 的 worker `0.0.19` 尚未包含该技能（源码提交在 `worker-0.0.19` tag 之后），需要 worker 升到含该提交的版本后覆盖才生效 | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-08 | `facilities` | `facilities/site` | `0.0.9` | `0.0.10` | 可编辑键白名单新增 dispatcher 派发的 worker 子任务 agent 的两个覆盖键：`override:worker-instructions`（system prompt，`article`、未登记 zod schema，按任意文本放行）与 `override:worker-think`（思考深度，`one-line`、复用 `thinkLevel` schema，须保存为 JSON 字符串），总数 23 → 25。读取方是 `xxx.agent` 新增的 `WorkerWorkflow`；当前 pin 的 worker `0.0.19` 尚未包含该 workflow（源码提交在 `worker-0.0.19` tag 之后），需要 worker 升级后覆盖才生效 | 见 [note](.agents/notes/implemented/feature/2026-12-02-add-facilities-site.md) |
| 2026-12-08 | `faary` | `faary/agent-assets` | `0.0.3` | `0.0.4` | Markdown 正文只存 S3：`SaveMarkdown` 总是先上传 `markdown/<资产 key>` 再写元数据，数据库行只留元数据；删除 `content_s3_key`、增加 `ck_assets_content_by_type`（`external_link` 的 content 非空、`markdown` 的 content 为空）；`AGENT_ASSETS_INLINE_CONTENT_LIMIT` 改名为 `AGENT_ASSETS_EXTERNAL_LINK_MAX_BYTES`（旧变量保留为 deprecated 回退，新变量优先，默认 4096 不变）。清单只换 tag，两个变量都未设置，Secret 键不变；与迁移 `0.0.3` 同轮发布（上游同一提交 `789ad8d`）；未 apply（`faary` 非 development 单元，由人执行） | 见 [note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md) |
| 2026-12-08 | `faary` | `faary/agent-assets-migration` | `0.0.2` | `0.0.3` | 新增 `2_markdown_s3_only`：检测到 `content_type = 'markdown'` 且 `content` 非空时 `raise exception`（不静默丢正文），否则删除 `assets.content_s3_key` 并增加 `ck_assets_content_by_type`；`down` 恢复列并按 `markdown/<key>` 回填。发布前须确认没有内联 Markdown 存量，否则 init 容器失败、rollout 停住（旧 Pod 继续服务）；与主镜像 `0.0.4` 同轮发布 | 见 [note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-markdown-s3-only.md) |
| 2026-12-08 | `faary` | `faary/agent-assets` | `0.0.4` | `0.0.5` | 上游单个提交 `5e84de7`（Support cdn_address fallback in ReadMarkdown）：`ReadMarkdown` 在 `address.key` 为空时把 `address.cdn_address` 去掉归一化的 `AGENT_ASSETS_CDN_PREFIX` 前缀后的剩余部分当作 key；key 优先，前缀为空或不匹配仍返回 `InvalidArgument: address.key is required`，推导出的 key 走同一套 `decodeAssetKey` 校验（非法 `InvalidArgument`、不存在 `NotFound`）。只改服务端读取逻辑，protobuf 与 schema 不变，迁移镜像仍 `0.0.3`；清单同轮新增 `AGENT_ASSETS_CDN_PREFIX=https://gateway.faary.ai/s/`（普通环境变量，非 Secret），服务据此生成 `cdn_address`、回退随之生效，`gateway.faary.ai` 的路由在 Cloudflare 侧、不在本仓库；未 apply（`faary` 非 development 单元，由人执行） | 见 [note](.agents/notes/implemented/feature/2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md) |

## 记录规则

- **改 tag 必须同时更新本文件**：在「当前版本」改对应行，并在「更新历史」追加一行。只改一处会在下一次升级时误导人。
- **同一镜像的所有出现一起改**：`account` / `message` / `tools` 的 init 容器与主容器同镜像；`agent-worker` 出现在五个 Deployment 里。只改一处会让同一 Pod 跑两个 tag，或让不同进程版本漂移。
- **init 迁移镜像独立记录**：`agent-worker-migration` 与 `agent-worker` 是两个仓库、两套 tag；只有 schema 需要随版本更新时才同轮改（例如 2026-12-04 的 guest 支持），其余情况不要因为主镜像升级就顺手改它。
- **第三方镜像与 chart pin 同样记录**：`postgres` / `valkey` / `cloudflared` 与 Temporal 的 chart、UI tag 都在本文件里，不只记录 ECR 业务镜像。
- **原因写在提交信息里**：以后从本文件查不到原因时记「未记录」，不要凭版本号反推。
- **历史只追加**：写错了追加一条更正行，不改旧行；「当前版本」始终反映清单与 values 的现状。
- **清单注释只写现状**：tag、迁移与版本行为的历史写在本文件的「更新历史」或 note 里，不要复制到 YAML 注释；注释只描述当前配置、前提与失败模式（见 [note](.agents/notes/implemented/process/2026-12-08-keep-manifest-comments-current-state.md)）。

## 操作注意

- **worker 与迁移同轮升级时先看迁移日志**：`apply` 后 activities 的 init 会先跑 `migrate ... up`；在它成功前 activities 不会 Ready，DB 相关 activity 也会失败。`migrate` 只 `up`，回退 worker 不会回退 schema。
- **`imagePullPolicy` 是 `IfNotPresent`，tag 可变**：重新 push 同名 tag 后 Pod 不会重拉，要 `kubectl -n <ns> rollout restart deploy/<name>`；正式发布优先发新 tag，不要覆盖旧 tag。
- **tag 不是 digest**：目前没有用 `@sha256:` 固定内容；需要可复现时再另立决策。
- **升级 `postgres` 要核对大版本**：大版本升级（如 17 → 18）不能只换 image 复用旧 PVC，要走 `pg_upgrade` 或 dump/restore；18 的 PGDATA 路径也与旧镜像不同，先看镜像与升级说明再动。
- **升级 Temporal chart 时复核 UI pin**：chart 默认 UI tag 会随 chart 变，`web.image.tag` 这个 pin 要按当时的 release 说明重新确认（见两份 `temporal-values.yaml` 的注释），`numHistoryShards` 装完不可改。
- **只读校验**（不会创建对象）：

  ```bash
  kubectl kustomize namespaces/faary | grep -n 'image:'
  kubectl diff -k namespaces/faary -n faary
  helm template temporal temporal --repo https://go.temporal.io/helm-charts \
    --version 1.8.0 -n faary -f namespaces/faary/temporal-values.yaml | grep -n 'image:'
  ```

- **查历史**：`git log -p -G 'image:' -- namespaces` 能看到每次 tag 变更的完整 diff。
