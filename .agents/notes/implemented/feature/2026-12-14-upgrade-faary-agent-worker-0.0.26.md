# Agent Note: 升级 faary/agent-worker 到 0.0.26（tiktok_business 平台与 Feishu 渠道契约）

Status: implemented

## Problem

上游 `xxx.agent` 的 `worker-0.0.26`（提交 `57442cd`，前置 proto 同步 `9df9531`）同步了三处上游契约变化：

- `faary-tools` 新增 `tiktok_business` 平台，但 agent-worker 的 `_ACCOUNT_PLATFORMS` 白名单只有 `tiktok` / `instagram` / `gmail` / `tiktok_shop`，会拒绝该平台的连接与列表过滤；
- `faary-message` 的 `Channel` 新增 `CHANNEL_FEISHU = 3`，guest workflow 的渠道映射只认识 iMessage / WhatsApp，飞书游客会话会抛 `UnknownChannel`；
- `temporal__send_message` 的工具描述需要补充 Feishu 出站约束（支持 text / image / document、无客户窗口限制、不支持 template）。

`faary` 的六份 agent-worker Deployment 仍 pin 在 `0.0.25`，不升级就仍然拒绝 `tiktok_business` 连接，且飞书游客会话会失败。

## Decision

1. **六份主容器一起从 `faary/agent-worker:0.0.25` 升到 `0.0.26`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.25..worker-0.0.26` 不包含 `migrations/` 变更，schema 不变。
3. **不新增环境变量 / Secret / IAM**：本版本没有新增 CLI 参数或必需环境变量，也没有新的 AWS 权限或 gRPC 调用。
4. **更新 dispatcher 头部注释**：账号连接平台白名单列出五个平台并说明 `tiktok_shop` / `tiktok_business` 是独立授权，补充 Feishu 出站约束与对 tools 侧 OAuth 配置的依赖（平台枚举在 0.0.35 改为 `tiktok_shop_creator` / `tiktok_shop_video`，见 [0.0.35 note](2026-12-15-upgrade-faary-agent-worker-0.0.35.md)）。

### 上游 0.0.26 的行为

两个 commit：

- `9df9531` 同步 `deps/proto`：引入 `faary-message` 的 `CHANNEL_FEISHU = 3`（并重新生成 `message_pb2`）；
- `57442cd` 在 `harness/temporal.py` 的 `_ACCOUNT_PLATFORMS` 增加 `tiktok_business`，同步 `list_account_connection` / `connect_account` 的参数描述与拒绝文案，并在 `temporal_instructions.md` 说明 `tiktok_business` 与 `tiktok` 是独立授权；`harness/guest.py` 的 `AccountChannelLiteral` 增加 `feishu`，`get_channel_name` 把 `Channel.CHANNEL_FEISHU` 映射为 `feishu`；`temporal__send_message` 工具描述补充 Feishu 出站约束。该提交的 note 同时说明技能正文仍缺少 `tiktok_business` 平台与两个新工具的指引，待运营定稿后同步，本次不改技能正文。

### 发布注意

- **无 workflow 命令序列变化**：未新增 / 删除 activity 或 local activity 调用，`get_channel_name` 是纯函数映射；在途 workflow 无需 drain / terminate。
- **指令内容生效时机**：`temporal_instructions.md` 在 workflow 启动时构建一次，已有会话要等下次 continue-as-new 或新建会话才看到 `tiktok_business` 的说明（与以往 system prompt 变更一致）。
- **端到端生效依赖外部配置**：能否真正授权 `tiktok_business` 取决于 tools 服务是否部署并配置 TikTok Business OAuth；Feishu 游客会话取决于 message 的 `FEISHU_ENABLED`（已在清单启用）与上游配置。tools / message / account 本轮不随后自动升级。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。
- **文档同步**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史已在本变更中同步。

## Alternatives considered

**在本地维护一份 TikTok Business 工具清单**——tools registry 是唯一事实来源，worker 通过 `ListTools` 动态发现工具，本地复制会在下一次上游变更后再次漂移。落选。

**只更新 proto 与 guest 渠道映射、不改平台白名单**——工具层仍拒绝 `tiktok_business`，飞书游客的账号连接请求会在 whitelist 校验处失败。落选。

**把飞书并入 `whatsapp` / `imessage` 渠道**——上游有独立渠道枚举与飞书身份绑定流程，混用会绕过渠道策略与账号契约。落选。

**同轮升级 tools / message / account**——本次只跟踪 agent-worker 镜像；这些服务的版本由各自的升级请求决定，且 Feishu / TikTok Business 的部署配置已在其他变更中处理。落选。

## Consequences

- 平台白名单从四个变成五个；飞书游客 onboarding 上下文与 handoff 摘要得到 `channel: feishu`。
- 技能正文仍缺少 `tiktok_business` 与两个新工具的指引，需要运营后续同步；不影响本次镜像滚动。
- 六份 Deployment 的镜像 tag 仍需一起维护。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status deploy/agent-worker-dispatcher` 等）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.25..worker-0.0.26` 与 `git diff --stat worker-0.0.25..worker-0.0.26`：仅两提交、无 `migrations/` 变更。
- 清单侧核对 `grep -rn 'agent-worker:0.0.26' namespaces/faary` 为六处，`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染校验通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.25 升级](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)
- 上游源码仓库 `.agents/notes/implemented/feature/2026-12-14-tiktok-business-and-feishu-channel.md`
