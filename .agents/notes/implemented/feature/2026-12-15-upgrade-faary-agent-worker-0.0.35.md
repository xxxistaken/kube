# Agent Note: 升级 faary/agent-worker 到 0.0.35（TikTok Shop 平台改名与账号时区上报契约）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.34`。上游 `worker-0.0.35`（提交 `e48a2fd`，同段另含文档换行提交 `24bb498`、文档提交 `a83655a` 与 `5c59813`）同步了两项外部契约：

- `faary-tools` 把 TikTok Shop Creator 平台从 `tiktok_shop` 改名 `tiktok_shop_creator`，并新增独立平台 `tiktok_shop_video`（视频上传 / 发布 / 状态 / 表现）；`_ACCOUNT_PLATFORMS` 仍只接受旧名 `tiktok_shop`，会拒绝新平台名。
- `faary-account` 的 v2 profile 新增 `ReportUserTimezone` RPC 与 `timezone_source` / `timezone_confidence` / `timezone_updated_at` 字段，外部 agent 优先通过 `ReportUserTimezone` 上报时区；`deps/proto` 同步并重新生成 proto。
- `FixedExternalNames.source_system` 从 `agent-worker` 更正为约定值 `agent_worker`（`oauth_consumer_group` 仍为 `agent-worker`）。
- `memory_card_instructions.md` 只有一处换行合并，运行时语义不变。

本变更部分取代 [0.0.19 note](2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md) 的平台白名单、[0.0.25 note](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md) 中 `temporal__update_account_timezone` 的实现细节与 [0.0.26 note](2026-12-14-upgrade-faary-agent-worker-0.0.26.md) 的平台枚举；旧 note 保留历史决策并已交叉链接。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.34` 升到 `0.0.35`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.34..worker-0.0.35` 不含 `migrations/` 变更，schema 不变。
3. **不新增环境变量 / Secret / IAM**：清单除六处 tag 外，只更新 `agent-worker-dispatcher` 头部注释的账号平台白名单与时区上报现状。
4. **依赖已在当前 pin 就绪**：本仓库并行的其余变更已把 `account` 升到 `0.0.8`（包含 `ReportUserTimezone`）与 `tools` 升到 `0.0.15`（包含新平台名与 TikTok Shop Video 工具）；本变更不重复改它们。
5. **同步文档与 note**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史、`PROJECT_STRUCTURE.md`、`README.md`、dispatcher 清单注释，以及相关旧 note 的交叉链接。

### 上游 0.0.35 的行为（`xxx.agent`）

- `harness/temporal.py`：`_ACCOUNT_PLATFORMS` 更新为 `tiktok` / `instagram` / `gmail` / `tiktok_shop_creator` / `tiktok_shop_video` / `tiktok_business`，`list_account_connection` / `connect_account` 的工具描述与拒绝文案同步；`temporal_instructions.md` 说明 `tiktok_shop_video` 与 `tiktok` / `tiktok_shop_creator` 是独立授权。
- `schedule/activities/activity_models.py`：`UserProfile` 新增 `timezone_source` / `timezone_confidence` / `timezone_updated_at` 并序列化；新增 `ReportUserTimezoneResult(profile, updated)`。
- `schedule/activities/__init__.py`：新增 `ActivityReportUserTimezone`（activity 名 `report_user_timezone`，5s 超时，参数 `uid` / `timezone` / `source` / `idempotency_key`）。
- `schedule/activities/user_activities.py`：注册并实现 `report_user_timezone`，调 `UserProfileService.ReportUserTimezone`（5s timeout，带 `ACCOUNT_SERVICE_TOKEN` 的 gRPC metadata），日志记录 updated / revision / confidence。
- `harness/temporal.py` 的 `temporal__update_account_timezone` 改调 `ActivityReportUserTimezone`（`source=user_explicit`、`idempotency_key=uuid4()`、不重试），不再读取缓存 revision 走 `UpdateUserProfile` 的 CAS；成功后按返回 profile 更新缓存，`updated=false` 时如实回复时区未改变。`ActivityUpdateUserProfile` 仍保留给其他资料字段。
- `helpers.py`：`FixedExternalNames.source_system` 改为 `agent_worker`。

### 发布注意

- **dispatcher / worker 在途 workflow 需要 drain / terminate**：调用过 `temporal__update_account_timezone` 的旧 history 记录了 `update_user_profile` 活动，新代码会调度 `report_user_timezone`，重放到该点会报非确定性错误；发布前先 drain / terminate 在途 `dispatch-{uid}` 与 `subtask-*`。guest / crontab-dispatcher / activities / bridge 的 workflow 命令序列不受影响。
- **先让 activities 就绪**：新活动 `report_user_timezone` 注册在 activities 队列上；六份清单一起升后等 `agent-worker-activities` Ready 再让 dispatcher / worker 接单，避免新 dispatcher 调度到旧 activities 的未知活动。
- **account 必须是对应版本**：`temporal__update_account_timezone` 依赖 account 的 `ReportUserTimezone` RPC；当前 pin 的 `account` `0.0.8` 已包含，若回退到 `0.0.7` 则该工具会失败（主回复不受影响）。
- **无 migration 变更**：migration 仍为 `0.0.5`。
- **不自动 apply**：`faary` 不是 `development` 单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。

## Alternatives considered

**继续接受旧平台名 `tiktok_shop` 并映射到新名**——上游 tools 已不再接受旧名，保留只会隐藏契约漂移；直接改用新名并同步文案更清晰。落选。

**同轮再改 `account` / `tools` tag**——并行变更已把两者升到含新契约的 `0.0.8` / `0.0.15`，本变更无需重复。落选。

**同轮升级 migration 镜像**——两 tag 之间没有 `migrations/` 变更，最新仍是 `0.0.5`；升级无变更的 migration 只会制造版本漂移。落选。

**把 `temporal__update_account_timezone` 保留旧的 `UpdateUserProfile` CAS 路径**——上游要求优先走 `ReportUserTimezone`，由服务端处理置信度比较与防降级；保留旧路径会继续与 account 新模型竞争。落选。

## Consequences

- 使用 `tiktok_shop` 调用 `temporal__connect_account` / `list_account_connection` 会被工具层拒绝；应改用 `tiktok_shop_creator`，视频能力使用 `tiktok_shop_video`。
- `temporal__update_account_timezone` 改为上报时区，服务端可能返回未改变；工具会如实回复 `updated=false` 的结果。新的时区来源 / 置信度字段已进入 `UserProfile` 模型但尚未加入 memory card 展示。
- 出站契约里的 `source_system` 变成 `agent_worker`，已存在的旧 `agent-worker` 记录不会自动迁移。
- 六份 `agent-worker` Deployment 的镜像 tag 仍需一起维护；镜像继续用 `IfNotPresent`，换 tag 才会重拉。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary logs deploy/agent-worker-activities -c migrate` 应为 no-op、各 Deployment rollout 完成，再用 `temporal__update_account_timezone` 验证时区上报）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.34..worker-0.0.35`（`5c59813`、`e48a2fd`、`a83655a`、`24bb498`）与 `git diff --stat`（无 `migrations/`）；核对 `deps/proto` 子模块变化与 proto 生成文件。
- 清单侧核对 `grep -rn 'agent-worker:0.0.35' namespaces/faary` 为六处、`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.19（TikTok Shop 平台首次放开）](2026-12-08-add-faary-agent-worker-tiktok-shop-and-run-link.md)
- [agent-worker 0.0.25（MemoryCard account profile 与 `temporal__update_account_timezone` 初版）](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)
- [agent-worker 0.0.26（`tiktok_business` 平台）](2026-12-14-upgrade-faary-agent-worker-0.0.26.md)
- [agent-worker 0.0.34（MemoryCard 指令与 account timezone 引导）](2026-12-15-upgrade-faary-agent-worker-0.0.34-and-site-0.0.14.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.35` tag（`e48a2fd`）
- 上游 note `.agents/notes/implemented/feature/2026-12-15-tiktok-shop-video-platform.md` 与 `…/architecture/2026-12-14-user-profile-activities.md`（跨仓库，无法用相对链接）
