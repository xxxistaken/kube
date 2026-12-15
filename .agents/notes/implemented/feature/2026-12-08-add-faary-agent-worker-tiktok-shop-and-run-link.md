# Agent Note: agent-worker 0.0.19——TikTok Shop 账号平台、run 链接落点与用量日志

Status: implemented

## Problem

线上 `faary` 的五个 worker 部署当时 pin 在 `faary/agent-worker:0.0.18`。源码仓库 tag `worker-0.0.19`（指向 `284e93a`）相对 `worker-0.0.18` 有四个 commit：

- `7733368` feat(tools): support the tiktok_shop account platform——worker 侧的平台白名单与指令放开 TikTok Shop。
- `284e93a` fix(tools): put the run link in the caption when media text is empty——developer 的 Temporal run 链接在空正文的图片 / 文件消息上原本落到不可见的字段。
- `8087ce6` feat(workflows): log per-round agent token usage——每轮多一行用量日志。
- `4dd585a` docs(agents): record that skill content is owned by ops——只改源码仓库文档，不影响本仓库。

前两项改变线上可观察行为，第三项改变日志量；没有新增环境变量、Secret 键或数据库迁移。

## Decision

1. **镜像**：五份 Deployment（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-sub-task-demo` / `agent-bridge`）一起从 `0.0.18` 换到 `0.0.19`；init 迁移镜像仍是 `agent-worker-migration:0.0.3`。
2. **`tiktok_shop` 平台**：`_ACCOUNT_PLATFORMS` 从三个平台扩到 `tiktok` / `instagram` / `gmail` / `tiktok_shop`，`temporal__list_account_connection` 的 `platform` 过滤与 `temporal__connect_account` 的 `platform` 参数都接受它，两处拒绝文案与两个工具描述同步列出四个平台；`temporal_instructions.md` 说明 `tiktok_shop` 与 `tiktok` 是两条独立授权（前者只给 TikTok Shop 联盟数据），只有 `tiktok` 连接时不要拿账号数据顶替（0.0.35 起平台名改为 `tiktok_shop_creator` 并新增 `tiktok_shop_video`，见 [0.0.35 note](2026-12-15-upgrade-faary-agent-worker-0.0.35.md)）。`temporal__disconnect_account` 按 `connection_id` 工作，不变。
3. **run 链接落点**：`_append_run_id` 对 `image` / `document` 消息，在 caption 与 content 都为空时把链接写进 `caption`。0.0.18 及以前写进 `content`，指望客户端在 caption 为空时回退到 content；这类媒体消息实际上没有可展示的正文，链接对用户不可见。text 消息与已有 caption / content 的媒体消息行为不变；`template` 仍不追加（记 info 日志）。0.0.21 起追加的内容包成 `Trace: <链接> here`，caption 不再只剩一条裸 URL，见 [0.0.21 note](2026-12-10-upgrade-faary-agent-worker-0.0.21.md)。
4. **用量日志**：`AgentWorkflow.run()` 每轮 `invoke_agent` 返回后记一行 `agent round usage`（`round` / `session` / `run_id` / `input` / `cached` / `output` / `reasoning` / `total` 与完整 `usage_details`），`cached` 取 provider 报告的 prompt cache 命中数。只是日志，不新增 activity / timer / signal。
5. **清单只换 tag 并补注释**：dispatcher 的文件头补 `tiktok_shop`、run 链接与用量日志三项行为；环境变量、Secret 引用与 migration 全部不变。
6. **技能文案归属**（`4dd585a`）是源码仓库的流程变化，本仓库不涉及。

## TikTok Shop 的部署前置条件

- worker 的白名单只做工具层校验。`temporal__connect_account(platform="tiktok_shop")` 能否真的返回授权链接，取决于 tools 服务：需要部署包含 TikTok Shop connector 的版本，并注入 `TIKTOK_SHOP_APP_KEY` / `TIKTOK_SHOP_APP_SECRET` / `TIKTOK_SHOP_REDIRECT_URI`（回调 `…/v1/connectors/tiktok-shop/oauth/callback`；可选 `TIKTOK_SHOP_SERVICE_ID`、`TIKTOK_SHOP_AUTH_URL` 等）。未配置时该平台不出现在 `connect_account` 的 enum 里，服务端返回 InvalidArgument。
- 本仓库 `tools` 当前 pin `0.0.5`，清单只注入 TikTok / Instagram / FastMoss / SMTP / R2 / Gotenberg 配置，没有 `TIKTOK_SHOP_*`；本机 `docker-build/faary-tools` 没有 tag，无法确认 `0.0.5` 是否已含该 connector。因此 0.0.19 上线后 `tiktok_shop` 处于**只有 worker 放开、tools 未配置**的 dormant 状态：模型被指令引导去连接时会拿到服务端错误。
- 补齐需要单独升级 `tools`、在清单注入 `TIKTOK_SHOP_*` 并在 [`SECRETS.md`](../../../../SECRETS.md) 登记新键；四个只读工具（`read_my_tiktok_shop_profile` 等）随 tools 版本出现在 `list_tools`，worker 不需要为它们加白名单，`invoke_tools` 通道原样透传。
- 技能正文由运营维护（见源码仓库 `4dd585a` 的约定），本次未写四个新工具与 `find_affiliate_products` 的 `source` / `link_type` 用法；在运营定稿前，模型对 TikTok Shop 结果的解释只能依赖返回值自解释。

## 发布顺序与在途 workflow

- 五份 Deployment 同一镜像，`kubectl apply -k` 后各自滚动；0.0.19 没有跨进程的版本耦合（不像 0.0.18 的 guest → dispatcher handoff），但仍按约定一起换 tag，避免版本漂移。
- 0.0.19 不新增 workflow 命令：用量日志不进 history，run 链接改动只影响发给 `ActivitySendMessage` 的入参。Temporal 重放按命令类型与顺序匹配、不比对 activity 入参，正常在途 workflow 不会因这次升级报非确定性错误，不需要 drain / terminate。
- 数据库 schema 不变（migration 仍 `0.0.3`），不需要先跑迁移。

## Alternatives considered

**同轮把 `tools` 也升到含 TikTok Shop connector 的版本并注入 `TIKTOK_SHOP_*`**——用户只要求升级 worker；tools 的构建版本与键需要单独确认（本机无法确认 `0.0.5` 是否含 connector），混在一个变更里会把未验证的 tools 配置带上生产。落选，留作后续独立变更。

**只升 dispatcher / activities，guest 与 bridge 留 0.0.18**——五份清单维护同一 tag 是现状；0.0.19 对 guest 只有用量日志与 run 链接分支的变化，`bridge` 没有相关代码变化，拆开只会让版本漂移、排障时更难对齐。落选。

**继续把 run 链接写进 `content`**——能否显示取决于下游是否在 caption 为空时回退到 content，调试信息的可见性不该依赖这种未约定的回退；写进 caption 才确定可见。落选。

**不加每轮用量日志，靠外部监控**——worker 目前没有 token 用量指标出口，日志是唯一可见入口，每轮一行可接受。落选。

## Consequences

- 上线后登录用户的 `connect_account` 会接受 `tiktok_shop`，但 tools 未配置时调用失败；指令已经要求模型向用户解释平台差异，可能出现「引导授权 → 服务端报错」的体验，直到 tools 补齐配置。
- 游客（`uid=0`）不注册这三个账号工具，不受影响。
- 每轮多一行 INFO 日志并附带完整 usage dict；日志量随对话轮次与 tool 循环增长，需要时用 `LOG_LEVEL` 或日志平台过滤。
- 空 caption 的图片 / 文件消息如果又命中 developer run 链接，caption 里会多出调试用的 run 链接（0.0.21 起是 `Trace: <链接> here`，此前是裸 URL）；这是 developer 调试场景，普通用户不触发。
- 未在线上 apply：`faary` 不是 `development` 单元，本仓库只做只读校验，实际发布由人确认后执行。

## Testing

- `kubectl kustomize namespaces/faary | grep -n 'faary/agent-worker'`：五处主容器都是 `0.0.19`，init `migrate` 仍是 `0.0.3`。
- `kubectl diff -k namespaces/faary -n faary`：预期只显示五处 image tag 变化（YAML 注释不进入对象内容）。
- 无法从本机确认 ECR 里已有 `0.0.19`：本机 AWS 身份（`xxxistaken-dev`，账号 `649430652916`）没有 `783037964060` 账号的 `ecr:DescribeImages` 权限（同 0.0.18 note）。源码仓库 tag `worker-0.0.19` 存在且指向 `284e93a`，`docker_build.sh` 只在 push 成功后才建 tag，按此推断镜像已推送。
- 未在集群验证 `tiktok_shop` 授权链路（需要 tools 配置与实际 TikTok Shop 应用）；run 链接与用量日志可在发布后从 dispatcher / guest 日志与 developer 的媒体消息上观察。

## Related

- [业务 worker 的部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [出站消息类型（0.0.16，caption / content 的来源）](2026-12-07-add-faary-agent-worker-outbound-message-types.md)
- [facilities 内容覆盖对所有会话生效（0.0.17，run 链接只剩 developer 用途）](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- [guest onboarding handoff（0.0.18）](2026-12-07-add-faary-agent-worker-guest-handoff.md)
- [`tools` 的第三方配置注入方式](2026-11-30-add-faary-account-message-tools-services.md)
- [agent-worker 的 Pod Identity 身份](../architecture/2026-11-30-add-faary-agent-worker-service-account.md)
- 应用侧设计见 `xxxistaken-agent` 的 `.agents/notes/implemented/feature/2026-12-08-tiktok-shop-platform-and-tools.md` 与 `…/process/2026-12-08-skill-content-ownership.md`（跨仓库，无法用相对链接）。
