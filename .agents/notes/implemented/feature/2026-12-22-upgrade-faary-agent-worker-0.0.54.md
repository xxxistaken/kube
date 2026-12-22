# Agent Note: 升级 faary/agent-worker 到 0.0.54（trigger 有序内容项）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 上一轮已 pin 在 `agent-worker:0.0.53`、migration 为 `0.0.7`，但 0.0.53 尚未部署。上游 `xxx.agent` 的 `worker-0.0.54` 相对 `worker-0.0.53` 有 1 个提交（`7b0ce11`），需要处理以下问题：

- **trigger 内容顺序丢失**：0.0.53 的 `trigger_message.content` 只能存一段文本，guest handoff 的图片附件另存 `trigger_message_image` 子表，`temporal__get_trigger` 把所有文本聚合成一项、所有图片追加在最后；主 agent 无法知道某张图片紧跟在哪段文字之后，多条 pending 消息混合文字与图片时顺序关联丢失。
- **migration 链需要跟进**：0.0.54 新增 `00010_trigger_message_content`，把文本与图片统一成有序内容项，并删除 `trigger_message.content` 列与 `trigger_message_image` 表。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.53` 升到 `0.0.54`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 同轮从 `0.0.7` 升到 `0.0.8`**：`migration-0.0.8` 与 `worker-0.0.54` 是同一提交 `7b0ce11`，包含 `00009_trigger_message_image` 与新的 `00010_trigger_message_content`。0.0.53 未部署、0.0.7 未应用，所以本次直接从 0.0.53 的 pin 升到 0.0.54、0.0.8；若库里当前仍停在 0.0.52 线的 `00008`，activities 的 init 容器会按序执行 `00009` → `00010`。
3. **清单除 tag 与 schema 注释外不变**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化；`facilities` 覆盖键没有新增，`facilities/site` 白名单无需改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.54 的行为（`xxx.agent`，`worker-0.0.53..worker-0.0.54`，1 个提交）

- **有序内容项表**（`7b0ce11`）：migration `00010_trigger_message_content` 建立 `trigger_message_content_type` 枚举（`text` / `image`）与 `trigger_message_content` 表（`trigger_message_id` 外键级联删除、`content_type`、`content`（text 行存正文、image 行存 URL）、`mime_type`（image 行必填、text 行为空，由 check 约束保证）、自增 `id` 保序、`(trigger_message_id)` 索引）；迁移把已有 `trigger_message.content` 转成每个 trigger 的 text 项、`trigger_message_image` 按 `id` 转成 image 项，然后删除 `trigger_message.content` 列与 `trigger_message_image` 表；`down` 反向恢复旧表与列。
- **模型与 activity 契约**：`activity_models` 移除 `TriggerImage`，新增 `TriggerTextContent(type="text", text)` 与 `TriggerImageContent(type="image", url, mime_type)`，`TriggerContent` 为按 `type` 区分的联合类型；`TriggerMessage.content` 与 `ActivityCreateTriggerMessage.content` 改为 `list[TriggerContent]`（不再有单独 `images` 字段，默认空列表）。`create_trigger_message` 插入主表后逐项写入 `trigger_message_content`，`find_trigger_message` 用 `trigger_message_id = any(...)` 一次查询子表、按 `id` 顺序挂回。其他 trigger 写入方（OAuth 完成事件、crontab、task 状态事件）把原文本包成单元素 `TriggerTextContent` 列表，行为不变。
- **guest handoff**：`send_handoff` 把摘要拆成有序内容项——header 文本、pending 说明文本、每条 pending 消息的文本；若该消息附件是 `image/*`，紧接着插入一条 `TriggerImageContent`，多条消息保持到达顺序。非图片附件仍只走文本。
- **`temporal__get_trigger`**：把每个 trigger 的 `content` 按顺序展开成 `list[Content]`：`TriggerTextContent` → `Content.from_text`，`TriggerImageContent` → `Content.from_uri(url, media_type=mime_type)`；文本与图片在工具结果中按写入顺序交错返回，不再把全部 trigger 文本聚合成一个 JSON 字符串数组（`StrListAdapter` 删除）。`temporal_instructions.md` 同步说明图片与相邻文本按相同顺序返回。

### 发布注意

- **先应用 migration 00010 再使用新 worker**：activities init 会自动 `migrate ... up` 执行 00009 + 00010；00010 删除 `trigger_message.content` 列与 `trigger_message_image` 表，**旧 worker 依赖被删的列 / 表，不能与新 schema 混跑**：滚动升级窗口内未更新的旧 Pod 在 trigger 读写 / 事件投递时会报错（旧 worker 也不能与已迁移的库共存），因此需一次滚动完七份 Deployment 并留意窗口内的 trigger 操作。回退 worker 不会回退 schema，回退需同时执行 down migration（且与新代码不兼容）。
- **在途 workflow 需要 drain / terminate**：`dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `crontab-dispatcher-*` 的 activity 输入或结果形状改变（`ActivityCreateTriggerMessage.content` 从字符串 / images 改为有序内容项列表、`TriggerMessage.content` 结构改变），旧 history 重放可能因 payload / 结果反序列化不匹配报非确定性错误；发布前先 drain 或 terminate 这些在途 workflow。`video-analyse` 队列不涉及 trigger，无需 drain。
- **bridge 与 activities 同步**：bridge 的 OAuth trigger 写入与 crontab / 任务状态触发都改传内容项列表，滚动窗口内旧 activities 与新 bridge 混跑会因 activity 输入模型不匹配失败，七份 Deployment 同镜像一起升级。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.54` 启动、`agent-worker-migration` init 为 `0.0.8` 且迁移日志显示已升到版本 10；确认 `trigger_message_content` 表存在且 `trigger_message.content` / `trigger_message_image` 已删除；跑一次游客注册 handoff 带图片确认主 agent 的 `temporal__get_trigger` 按文字 / 图片相邻顺序返回。

## Alternatives considered

- **保留 `trigger_message_image` 子表并额外存位置列**：需要维护文本与图片两张表的顺序，读写与迁移都更复杂；统一成一张有序内容表更直接。落选。
- **只升 worker 不升 migration**：新 worker 的 `create_trigger_message` / `find_trigger_message` 已改用 `trigger_message_content`，旧 `trigger_message.content` / `trigger_message_image` 不能再工作，必须同轮升 migration。落选。
- **保留 0.0.53 的 `trigger_message_image` 方案直接部署**：0.0.53 未部署，且上游已用同一提交把该表迁移进有序内容项；直接部署 0.0.54 避免刚建表又迁移删除。落选。

## Consequences

- 每个 trigger 的文本与图片按写入顺序交错返回，主 agent 能把图片与相邻文字对应起来；纯文本 trigger 得到单个文本 Content。
- 图片 Content 使用原始消息 URL；URL 必须是模型 provider 可访问且未过期的地址。trigger 仍无清理 / TTL，内容项随 trigger 行级联清理。
- 旧 worker 与新 schema 不兼容，发布窗口需要一次滚动完七份 Deployment；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.53..worker-0.0.54` 为单个提交 `7b0ce11`；diff 涉及 `migrations/00010_trigger_message_content`、trigger 模型 / database activities、`temporal.py`、`guest.py`、`crontab_dispatcher.py`、`task_management.py`、`service/bridge.py` 与指令文案；最新 migration tag 为 `migration-0.0.8`（与 `worker-0.0.54` 同一提交 `7b0ce11`）。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.54`，`agent-worker-migration` 升到 `0.0.8`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过（七处 `agent-worker:0.0.54` 与一处 `agent-worker-migration:0.0.8`）；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.53（上一版本，运行中消息注入与 trigger 图片附件；已提交未部署，被本版本的有序内容项取代）](2026-12-22-upgrade-faary-agent-worker-0.0.53.md)
- [agent-worker 0.0.52（视频分析空闲释放原生内存、报告与 OCR 语言默认改为 en）](2026-12-22-upgrade-faary-agent-worker-0.0.52.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.54` tag（`7b0ce11`）与 note `2026-12-22-trigger-message-content`
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
