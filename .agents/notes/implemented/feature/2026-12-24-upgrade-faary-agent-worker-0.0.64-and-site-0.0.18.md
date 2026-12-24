# Agent Note: 升级 faary agent-worker 到 0.0.64 与 facilities site 到 0.0.18

Status: implemented

## Problem

`xxx.agent` 在 `worker-0.0.63` 之后新增了两个变更：带货视频指令可通过 facilities 覆盖，以及中途消息注入续调模型时保留完整对话上下文。前者需要 facilities 站点同步提供 `override:shoppable-video-instructions` 的白名单入口，否则运维仍然只能直接改 Valkey；后者需要在所有 worker 进程上更新同一镜像。

## Decision

将七份 `faary` 的 `agent-worker` Deployment（activities / dispatcher / guest / worker / crontab-dispatcher / video-analyse / bridge）从 `0.0.63` 升到 `0.0.64`，将 `facilities` 的 `site` Deployment 从 `0.0.17` 升到 `0.0.18`；`agent-worker-migration` 仍为 `0.0.9`（0.0.63→0.0.64 没有迁移变更）。清单只换 tag（`site` 同时更新头部白名单注释里的键数与键名），无环境变量、Secret、探针、资源或安全上下文变更。

### `agent-worker` 0.0.64

上游 2 个提交：

- `3f61140`（feat: allow facilities to override shoppable video instructions）：`FacilitiesKey` 新增 `shoppable_video_instruction_override = "override:shoppable-video-instructions"`；`ShoppableVideoContext.before_run` 在 `USE_FACILITIES=true` 时，对已登录用户（`uid > 0`）先调 `check_use_facilities()`（`read_config`），再经 `safe_read_facilities` 读取该键，去首尾空白后非空则替换内置 `shoppable_video_instructions.md`，空值记录 warning、读取失败记录异常后回退内置文案；facilities 指令同步脚本也加入该目标。读取只在 dispatcher / worker 的该 context provider 中发生，游客与其他进程不受影响。`dispatch-{uid}` / `subtask-*` 的在途 workflow 每轮命令序列因此改变（已登录用户新增 config / facilities 读取 activity），发布前需 drain / terminate。
- `a6fe20a`（fix: preserve conversation context on message injection continuation）：`CustomMessageInjectionMiddleware` 在注入消息后再次调用模型时，若响应没有 `conversation_id`（本项目 `TemporalChatClient` 固定 `store=False` 的本地历史模式），保留上一次完整 `context.messages` 加 assistant 响应，仅服务端托管会话（响应带 `conversation_id`）才清空 `context.messages` 只发新注入消息；修复此前中途注入续调只剩注入消息、丢失历史与 TimeAwareness / MemoryCard 等上下文的问题。已发生过中途注入续调的 `dispatch-{uid}` / `subtask-*` / `guest-{identity_id}` 旧 history 中记录的模型 activity 输入与新代码重算不一致，发布前同样按需 drain / terminate（guest handoff 跳过注入，guest 普通轮仍可能命中）。

无新环境变量 / Secret 键 / IAM，migration 仍 `0.0.9`；`crontab-dispatcher`、`video-analyse` 队列的 workflow 不受影响。

### `facilities/site` 0.0.18

上游 2 个提交：

- `70b09d7`（feat: sync shoppable video redis key）：`backend/redis_config_manipulate.ts` 的白名单新增 `override:shoppable-video-instructions`，`name: shoppable-video-instructions`、`description: TikTok Shop 带货视频（shoppable video）的 instructions 覆盖`、`size_type: article`，不登记 zod schema（按任意文本放行）；可编辑键总数 31 → 32，技能覆盖组仍 11 组。读取方是 worker 0.0.64 的 `ShoppableVideoContext`，两个镜像同轮发布；站点先应用也不会出错（旧 worker 不读取该键）。
- `b876e4d`（feat: auto-increment patch version in docker_build.sh）：构建脚本在省略 version 时从最新 `vX.Y.Z` tag 自动取 patch+1；只影响发布工具，运行时不变。

清单只换 tag 并更新白名单注释与 `IMAGE_TAG_HISTORY.md` 的说明，环境变量、探针、资源与安全上下文不变；站点先应用也不会出错。`facilities` 不是 `development` 单元，按[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)只交付配置与只读校验，不执行 apply。

## Alternatives considered

**只升 worker 不升 site。** 这样 `override:shoppable-video-instructions` 仍只能通过 `redis-cli` 修改，站点无法展示或编辑该键，与 `FacilitiesKey` 白名单不同步。落选。

**为两个镜像各拆一次发布。** 站点白名单与 worker 读取方是同一功能的两半，且顺序都安全；同轮发布让 tag 与记录互相对齐。落选。

**因 middleware 修复顺带调整清单或新增配置。** 该修复只改变本地历史模式下续调模型的输入构造，不需要新环境变量或 Secret，清单只改 tag。落选。

## Consequences

- 站点可编辑键从 31 个回到 32 个，新增带货视频 instructions 覆盖；Valkey 中已存在的该键在站点升级后立刻可见、可改，worker 0.0.64 起每轮生效。
- `dispatch-{uid}` / `subtask-*` 中已登录用户在途 workflow 新增每轮 facilities 读取 activity，且已发生中途消息注入续调的 workflow 模型输入改变；发布前需 drain / terminate，避免 Temporal 重放非确定性错误。
- 0.0.64 的本地历史模式修复让中途注入后的后续 model call 保留完整上下文，避免模型只看到新注入消息；服务端托管会话（带 `conversation_id`）行为不变。
- 两个仓库都已存在目标 tag（`worker-0.0.64`、`v0.0.18`），本次未构建或推送镜像；`facilities` 与 `faary` 的非 development 对象都未 apply，需由人确认后执行。

## Testing

- `kubectl kustomize namespaces/faary` 渲染出的七份 `agent-worker` 镜像均为 `0.0.64`，migration 仍 `0.0.9`。
- `kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.18`。
- `git diff --check` 通过；未对集群执行 apply 或 diff，未创建或修改任何集群对象。

## Related

- [site note](2026-12-02-add-facilities-site.md)
- [0.0.63 同批升级 note](2026-12-24-upgrade-faary-agent-worker-0.0.63-and-site-0.0.17.md)
- [0.0.53 升级 note（自定义消息注入 middleware 引入）](2026-12-22-upgrade-faary-agent-worker-0.0.53.md)
- 镜像 tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
