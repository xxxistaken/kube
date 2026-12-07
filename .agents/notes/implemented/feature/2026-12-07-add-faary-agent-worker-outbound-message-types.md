# Agent Note: agent-worker 0.0.16 出站消息类型

Status: implemented

## Problem

`faary` 的五个 worker 一直把出站消息硬编码成纯文本：`ActivitySendMessage` 只带 `content`，模型工具 `temporal__send_message` 也只接受正文，调用消息服务时固定 `MessageType.MESSAGE_TYPE_TEXT`。但消息服务的 `SendMessage` 已经支持图片、文档和 WhatsApp 模板（`MessageContent` 的 `media_url` / `media_id` / `mime_type` / `filename` / `caption` / `template_*`），于是 agent 既发不了工具生成的图片或 PDF，也无法在 WhatsApp 24 小时窗口外主动触达——后者必须用已获批的模板消息。

## Decision

用户要求把 `faary/agent-worker` 升到 `0.0.16`，没有说明具体功能；变更内容按源码仓库 `worker-0.0.15..worker-0.0.16` 的 diff 判定，本次只做这一件事：放开出站消息类型。

- **镜像**：五个 Deployment 一起从 `0.0.15` 换到 `0.0.16`（`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-sub-task-demo` / `agent-bridge` 同一镜像）。
- **能力**：`ActivitySendMessage` 增加 `message_type`（`text` / `image` / `document` / `template`，默认 `text`）与媒体、模板字段；`content` 变为可选、默认空串，保证旧 workflow history 反序列化不变。`temporal__send_message` 透传同一组字段，`content` 在 text 类型下仍必填（工具层校验）。
- **只暴露可投递的类型**：`audio` / `video` / `location` / `button` / `interactive` / `system` / `unknown` 在消息服务的 delivery worker 里会被判 `unsupported_outbound_type` 永久失败（`SendMessage` 本身仍返回成功），所以客户端有意不提供。
- **形状校验在 activity 模型内**：image / document 必须有 `media_url` 或 `media_id`，`media_url` 必须是 http(s) 且 ≤2048 字符；document 的 `filename` 不得含 `/`、`\`、换行且 ≤255 字节；媒体字段只能配 image / document，`template_*` 只能配 template。错误在 workflow 内以工具结果返回，不必等异步投递失败。
- **部署侧零改动**：没有新增环境变量、没有新增 Secret 键、没有新增 Service / NetworkPolicy；`agent_worker` schema 不变，migration 仍是 `0.0.3`，所以只换五处 tag。
- **developer run 链接**：text 仍追加到 `content`；image / document 优先追加到非空 `caption`，否则追加到 `content`；template 无法追加，记日志后跳过。

## 与消息服务的版本耦合

这次只升 worker，前提是消息服务已经能投递这几种类型：`faary.message.v1.MessageService.SendMessage` 与 `MessageContent` 的媒体 / 模板字段是 worker 与 message 的公共契约，worker 只负责把字段原样传过去。仓库当前 pin 的 `faary/message:0.0.8` 构建于 2026-12-07，源码仓库在 2026-12-06 已合入图片（`9df48b0`）与文档（`e7f069a`）的端到端支持，翻查仓库历史时按这个时间点核对，不要只凭 tag 反推。message 若回退到更早版本，媒体消息仍会「发送成功」（`pending`）但投递阶段失败。

## Alternatives considered

- **让模型在正文里贴图片 / 文件链接，不新增消息类型**：文本链接能到达用户，但不是原生的图片、文件卡片；WhatsApp 窗口外仍然无解，因为模板消息必须走 `template_name` / `template_language`。消息服务已支持原生类型，没有理由退化。
- **把 proto 的 11 种枚举全部暴露给模型**：最省代码，但会让模型发出注定异步失败的消息，工具还返回「已发送」，排障只能翻 delivery 日志。落选。
- **在 activity 里把不支持的类型映射成 text 或丢弃**：静默改变用户意图，图片 / 文档会被当成纯文本发出去。落选。
- **用部署侧环境变量给媒体消息加开关**：开关不能按渠道区分，也挡不住直接调用 activity 的路径；规则放模型工具层与 activity 校验里更贴近意图。
- **等 message 一起升级后再升 worker**：message 当前 pin 已含这些能力，无此必要；也不该为一次纯客户端变更顺带改动线上消息服务。

## Consequences

- `SendMessage` 返回的 `status` 仍是 `pending`，真正的失败（WhatsApp 窗口关闭、模板未配置、caption 超限、`media_url` 不可达）发生在 message 的 delivery worker；确认结果要查 `ListAgentChatMessages` / `ListMessagesByIds` 的 `delivery_state`。
- 模型仍可能把 `template` 发给 iMessage 用户：message 对已注册用户会向所有已绑定身份扇出，iMessage 侧投递失败、其他渠道可能成功。工具描述已注明 template 仅 WhatsApp。
- caption 上限由渠道决定（WhatsApp 1,024 字符，iMessage 18,996），activity 不按渠道区分，交给 message 判定。
- `media_url` 必须是公网可访问的 http(s) 地址（例如 S3 对象 URL），私有或 loopback 地址会被拒；worker 用 `agent-worker` 这个 SA 的 Pod Identity 读写 S3 桶，不需要新凭据。
- 本次无 schema 变更，回滚只需把五处 tag 换回 `0.0.15`；但没有在旧版本上验证带新字段的 workflow history 重放，回滚前先确认没有在途的媒体消息。

## Testing

- 只读校验：`kubectl kustomize namespaces/faary | grep -n 'faary/agent-worker'` 确认五处主容器都是 `0.0.16`、init `migrate` 仍是 `0.0.3`。
- **未执行 apply**：`faary` 是线上单元，按工作区规则只交付命令，由人确认后执行 `./namespaces/faary/apply.sh`。
- 发布后冒烟：文本回复、图片、PDF 文档各发一条，再看 delivery 结果；模板只在 WhatsApp 线路验证。worker 侧日志新增 `type` / `media` / `template` 字段可用来核对实际透传的值。
