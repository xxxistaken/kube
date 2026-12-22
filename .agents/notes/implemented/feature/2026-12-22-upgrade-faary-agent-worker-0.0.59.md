# Agent Note: 升级 faary/agent-worker 到 0.0.59（入站媒体与关键帧转存 agent-assets CDN）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮 pin 在 `faary/agent-worker:0.0.58`、migration 为 `0.0.8`。上游 `xxx.agent` 的 `worker-0.0.59` 相对 `worker-0.0.58` 有 2 个提交（`940e60a` update proto、`5502667` feat: relay agent media and keyframes to agent-assets CDN），`deps/proto` 子模块从 `cf6aafc` 升到 `b50d063`（`agent-assets` 0.0.9 的 `PutAgentAsset` 契约）：

- 入站消息的 `media_url` 可能是会过期、受限或渠道私有的外部地址，需要转存到 agent-assets 的自有 CDN。
- `video_analyse__read_keyframe` 原本返回 S3 预签名 URL，同样会过期；需要改成 agent-assets CDN 地址。

需要判断：哪些 tag 要改、是否涉及 schema / 环境变量 / Secret / IAM、与 agent-assets 的版本依赖和发布顺序、是否影响在途 workflow，以及 CDN 路由现状。

## Decision

1. **七份主容器一起从 `faary/agent-worker:0.0.58` 升到 `0.0.59`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 保持 `0.0.8`**：`worker-0.0.58..worker-0.0.59` 的 `migrations/` 无变化，最新 migration tag 仍为 `migration-0.0.8`。
3. **清单除 tag 与注释外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化。activities 早已注入 `AGENT_ASSETS_SERVICE` / `AGENT_ASSETS_SERVICE_TOKEN`，且 `AgentAssetsActivities` 复用已注入的 `StorageActivities`；bridge 通过 Temporal activities 队列调用 `put_agent_asset`，不新建 gRPC channel、不改环境变量。
4. **依赖 agent-assets 0.0.9**：新增的 `PutAgentAsset` RPC 只在 `agent-assets` 0.0.9 存在（0.0.8 及以前没有）。本仓库已把 `agent-assets` pin 在 `0.0.9`，但上一轮升级未 apply；发布前必须确认集群 `agent-assets` 已是 `0.0.9` 且 Ready，否则 bridge 的入站媒体转存与关键帧读取会失败（`Unimplemented` / 服务不可用；bridge 不落库、不投递，依赖消息服务 lease 重试）。建议让 `agent-worker-activities` 0.0.59 先就绪（注册 `put_agent_asset`）再切换 bridge / dispatcher / worker。
5. **上游 0.0.59 的行为**（`xxx.agent`，`worker-0.0.58..worker-0.0.59`）：
   - `schedule/activities/agent_assets_activities.py` 新增 remote activity `put_agent_asset`（`ActivityPutAgentAsset`）：外部 http(s) `url` 与 S3 `bucket` + `key` 二选一；URL 用 curl-cffi 下载（30s 超时、最多 5 次重定向、单资产上限 20 MiB），S3 经注入的 `StorageActivities` 读取（key 不存在返回 `None`）；MIME 依次取请求值、HTTP `Content-Type`、路径 / 扩展名，兜底 `application/octet-stream`；调用 `AgentAssetsService.PutAgentAsset`（30s 超时，沿用 Bearer token metadata），返回 `PutAgentAssetResult(key, cdn_address, mime_type)`。
   - `service/bridge.py` 在 claim 后、`persist_message` 落库前检查 `dispatch.content.media_url`：非空时调用 activities 队列的 `put_agent_asset`，用返回的 `cdn_address` / `mime_type` 替换 `PersistMessage.uri` / `mime_type` 与 `InboundMessage.url` / `mime_type`；转存失败直接抛错，不落库、不投递、不回退外部 URL。recover 从 `persist_message` 读回已转存的 CDN 地址。
   - `harness/video_analyse_task.py` 的 `video_analyse__read_keyframe` 保留 `storage_head_object` 确认对象存在并取 Content-Type（非 `image/` 回退 `image/jpeg`），随后调用 `ActivityPutAgentAsset(bucket, key, mime_type)` 转存关键帧，以返回的 `cdn_address` 构造 `Content.from_uri`；对象不存在或转存没有 CDN 地址时返回说明文本，不再调用 `storage_pre_sign`。
   - 触发消息里的图片沿用 bridge 已转存的 `message.url`，不重复转存；出站用户消息的 `media_url` 与 `VideoAnalyseWorkflow` 的 VLM 预签名 URL 不在本次范围。
6. **在途 workflow**：`dispatch-{uid}` / `subtask-*` 若 history 中已有 `video_analyse__read_keyframe` 的 `storage_pre_sign` 活动命令，新代码重放时会改调 `put_agent_asset`，可能触发非确定性错误；发布前需 drain / terminate 这类 workflow。`video-analyse` 队列与 `CrontabDispatcherWorkflow` 的命令序列不变，无需 drain。
7. **CDN 路由现状**：`gateway-site` 0.0.3 的 `/s/[key]` 仍只支持单段 12 位 base62 的 `markdown/<key>`，不支持 `agent-assets/<mime 大类>/<hash>`；worker 0.0.59 开始把该 `cdn_address` 作为模型媒体 URL / Content URI 返回，因此在 gateway-site 支持该 key 布局前，经 `faary.ai/s/agent-assets/...` 读取这些新资产会 404。本次只升级 agent-worker，不跨仓库改 gateway-site，记为后续项。
8. **登记与同步**：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 更新当前行并追加历史；`PROJECT_STRUCTURE.md`、`README.md` 与清单注释补充 0.0.59 行为、依赖与路由现状；相关已实施 note（agent-assets 0.0.8 / 0.0.9、0.0.50 视频分析工具）同步调用方与当前事实。

## Alternatives considered

- **只升 `agent-worker-activities` / `agent-bridge`**：同一镜像七个进程共用，按历史约定七份清单同一 tag，避免 dispatcher / worker 与 activities 版本漂移。落选。
- **同轮升 migration**：`worker-0.0.58..worker-0.0.59` 没有 migration 改动，最新 tag 仍 `migration-0.0.8`；保持 `0.0.8`。落选。
- **转存失败时回退外部 URL 或丢弃附件**：会继续把可能不可访问的外部 URL 交给模型 / 写入数据库，违背目标；上游选择整条消息处理失败等待重试，本仓库跟随。落选。
- **同轮推进 `gateway-site` 支持 `/s/agent-assets/<mime 大类>/<hash>`**：属于另一个镜像与发布节奏，本次只交付 worker 升级并记录该缺口。落选。

## Consequences

- 新入站消息媒体在 `persist_message`、session 与模型 message list 中使用自有 CDN 地址，不再依赖外部地址长期有效；相同内容按哈希复用对象。
- bridge 每条带媒体的消息多一次 activities 调用；转存失败时不落库、不投递。agent-assets 0.0.9 或 activities 不可用时，入站媒体消息与 `video_analyse__read_keyframe` 都会失败。
- 关键帧工具返回 CDN 地址，不再受预签名过期影响；但 `gateway-site` 0.0.3 尚不支持该 key 布局，模型侧读取这些图片前需补路由或调整交付方式。
- 既有 `persist_message`、`trigger_message_content` 与 session history 里的旧外部 URL 不迁移；只影响新消息与新读取的关键帧。
- `put_agent_asset` 单资产上限 20 MiB，实际还受 gRPC 消息大小限制；超限时 activity 报错，不会静默截断。资产对象需要后续 S3 lifecycle 或清理策略。
- 回滚到 0.0.58 无 schema 变化；若已部署 agent-assets 0.0.9，旧 worker 不调用 `PutAgentAsset`，可共存；若把 agent-assets 回滚到 0.0.8 而 worker 仍是 0.0.59，会因缺少 RPC 失败，需先回滚 worker。

## Testing

- 源码核对：`git log --oneline worker-0.0.58..worker-0.0.59` 为 `940e60a` 与 `5502667`；`git diff --stat` 涉及 `agent_assets_activities.py`、`schedule/activities/__init__.py`、`activity_models.py`、`bridge.py`、`video_analyse_task.py`、`worker/activities.py`、生成 proto 与文档；`git diff worker-0.0.58..worker-0.0.59 -- migrations` 为空；`migration-0.0.8` 仍指向 `7b0ce11`。
- 清单核对：七处 `faary/agent-worker:0.0.59` 与一处 `agent-worker-migration:0.0.8`；`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象（本地 context 为 orbstack，无生产对象）。
- 上游自测（见上游 note `2026-12-22-agent-asset-cdn-relay.md`）：`./lint.sh`、`pyrefly check` 0 errors；本机临时脚本验证了 URL 下载、Content-Type / MIME 解析、fake stub 的 S3 读取 / 缺失 key 返回 `None` / token metadata，以及 `ActivityPutAgentAsset` 来源二选一校验；未连接真实 agent-assets / Temporal 做端到端验证。

## Related

- [agent-worker 0.0.60（下一版本）](2026-12-22-upgrade-faary-agent-worker-0.0.60.md)：长文档资产保存改用 `markdown_address`、读取只传 `key`；原始内容 `cdn_address` 在 agent-assets 0.0.10 起指向 `https://assets.faary.ai/`。
- [agent-worker 0.0.58（上一版本）](2026-12-22-upgrade-faary-agent-worker-0.0.58.md)
- [agent-worker 0.0.50（视频分析 agent 工具与存储桶拆分）](2026-12-21-upgrade-faary-agent-worker-0.0.50.md)
- [agent-assets 0.0.9（PutAgentAsset 契约）](2026-12-22-upgrade-faary-agent-assets-put-agent-asset.md)
- [agent-assets 初装 note](2026-12-08-add-faary-agent-assets.md)
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.59` tag（`5502667`）与其 note `2026-12-22-agent-asset-cdn-relay.md`
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
