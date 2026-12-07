# Agent Note: faary 的 agent-worker trigger 与 OAuth 完成事件

Status: implemented

## Problem

OAuth 授权在浏览器里完成，时间点不在任何一轮对话内。在 agent-worker 0.0.14 之前，bridge 虽然已经连上消息服务，但没有 tools 客户端，也没有任何消费 OAuth 完成事件的循环：用户授权成功后，tools 服务侧排队的事件没人取，agent 只能等用户下一条消息才可能发现账号已连上，体验上像是“授权没生效”。

应用侧（`xxxistaken-agent`）已经在 0.0.14 里实现了通用的 trigger 唤醒：`trigger_message` 表存 agent 可见的触发内容，`trigger` 信号唤醒 `dispatch-{uid}`，模型调用 `temporal__get_trigger` 读到后才标记消费；bridge 新增 tools 事件循环，把事件写成 trigger 再发信号；0.0.15 把事件轮询从旧的 `ConnectionService.ClaimOAuthCompletionEvent` 换到 `ToolEventService.ClaimToolEvent`。本仓库原先 pin 的是 0.0.13 与 migration 0.0.2，清单里既没有 `trigger_message` 的 schema，也没有 bridge 需要的 tools 地址与 token，所以这套能力即使镜像已经构建也无法在集群里生效。

## Decision

把 `faary` 的五个 agent-worker Deployment 统一升到 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker:0.0.15`（0.0.14 引入 trigger 与 OAuth 事件循环，0.0.15 把 bridge 的事件轮询换到 `ToolEventService`），`agent-worker-activities` 的 init 迁移镜像保持 `agent-worker-migration:0.0.3`，并只给 `agent-bridge` 保留 tools 的两项配置：

| 变更 | 位置 | 内容 |
| --- | --- | --- |
| worker 镜像 | 五份 Deployment 的主容器 | `agent-worker:0.0.14` → `0.0.15`（同一镜像，必须一起升） |
| 迁移镜像 | `agent-worker-activities` 的 init `migrate` | 保持 `agent-worker-migration:0.0.3`（0.0.15 不带新 schema） |
| tools 地址 | `agent-bridge` | `TOOLS_SERVICE=tools-headless:50050`（0.0.14 起，0.0.15 不变） |
| tools token | `agent-bridge` | `TOOLS_SERVICE_TOKEN`，取自 `secrets/grpcTokenFaaryTools` |

除此之外不改清单：activities 已有的 `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` 继续供 tools activity 使用；dispatcher / guest / sub-task-demo 不直连 tools；NetworkPolicy 已经放行同命名空间到 `50050`，不需要新增规则。

**schema（migration 0.0.3）**：在既有 guest schema 之后追加 `00004_triggers`（枚举 `trigger_target` 与表 `trigger_message`）和 `00005_dispatch_history_uid_unique`（登录用户 `(uid, message_id) where uid > 0` 的 partial unique index）。前者给 trigger 落库，后者让 trigger 启动的 `dispatch-{uid}`（`identity_id=0`）与普通消息按 uid 去重，避免 1 小时恢复循环把同一消息再投一次。0.0.15 不再改 schema，migration 仍 `0.0.3`。

**运行链路**：bridge 的 tools 事件循环空队列时约 1 秒后再试；0.0.15 起调用 `ToolEventService.ClaimToolEvent(worker_id=session_worker_id, consumer_group=agent-worker, event_types=["oauth.completed"])`（0.0.14 用 `ConnectionService.ClaimOAuthCompletionEvent`）。取到事件后先经 activities 写 `trigger_message`（`uid` 取自事件、`identity_id=0`、`target=dispatcher`），再以 `start_signal=trigger`、`start_signal_args=[]` 对 `dispatch-{uid}` 做 signal-with-start，派发成功才 `AckToolEvent`，失败 `FailToolEvent(retryable=true)`；非 `oauth.completed` 类型与 `user_id <= 0` 的事件都 `FailToolEvent(retryable=false)` 丢弃。事件正文从 `ToolEvent.payload_json` 解析（`platform` / `connection_id` / `account_name` / `external_account_id` / `scopes`；解析失败只记 warning 并按缺省字段继续），`conversation_id` / `locale` / `occurred_at` / `client_context_json` 取 `ToolEvent` 顶层字段。workflow 侧 `TemporalContext.before_run` 按 `uid + target` 读未消费行、注入 `(!trigger)` 并注册 `temporal__get_trigger`；只有模型真的调用该工具，`after_run` 才把行标为已消费。事件内容只给 agent 看，不进入用户消息。

## 版本与外部契约

- **worker 0.0.15**：本仓库 pin 的 tag 对应 `xxxistaken-agent` 的提交 `8baffcc`（该仓库本地打了 `worker-0.0.15`）；trigger 功能在 0.0.14（`c4fce2f`）引入，0.0.15 只改 bridge 的事件轮询与生成代码。
- **bridge 使用 `ToolEventService`**：`ClaimToolEvent` / `AckToolEvent` / `FailToolEvent`，`event_types=["oauth.completed"]`，事件正文在 `ToolEvent.payload_json`；对应 `xxxistaken-agent` 的 `deps/proto` pin `31531dd`，上游 faary-tools 从 `e027e43` 起（`4f8ce7e` 完成改名）。
- **tools 侧前提**：本仓库 pin 的 `faary/tools:0.0.5`（2026-12-07 升上来）包含 `ToolEventService` 与 `000005_tool_events` 迁移（init 容器 `-direction up` 会建表）；0.0.14 用的旧 `ConnectionService.ClaimOAuthCompletionEvent` 在 tools 0.0.5 已删除，因此 **worker 0.0.15 与 tools 0.0.5 配对**，不要只升其中一侧。若线上 tools 仍是 0.0.4 或更早，bridge 每次 claim 会得到 `UNIMPLEMENTED`、每秒记一条 warning，trigger 永远不会产生（普通消息链路不受影响）。
- **migration 只 `up`**：回退 worker 不会回退 schema；`trigger_message` 当前没有清理/TTL，模型一直不读时未消费行会累积。

## 应用前核对

`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只交付命令、由人执行。应用前先做只读检查：

```bash
# tools 必须是 0.0.5（或至少包含 ToolEventService + 000005_tool_events）；worker 0.0.15 与旧 RPC 的 tools 不兼容。
kubectl -n faary get deploy tools -o jsonpath='{.spec.template.spec.containers[?(@.name=="tools")].image}{"\n"}'
kubectl -n faary get deploy agent-worker-activities agent-bridge -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.template.spec.containers[?(@.name!="migrate")].image}{"\n"}{end}'
kubectl diff -k namespaces/faary -n faary
```

```sql
-- 若线上还没跑过 migration 0.0.3，先确认没有重复的登录用户 dispatch history；有输出就先清理再 apply。
select uid, message_id, count(*)
from agent_message_dispatch_history
where uid > 0
group by uid, message_id
having count(*) > 1;
```

```bash
./namespaces/faary/apply.sh   # 预演 → 确认 → apply
```

应用后按顺序看：activities 的 init 容器（`kubectl -n faary logs deploy/agent-worker-activities -c migrate`，schema 已是 0.0.3 时应为 no-op）先成功，再看 bridge 日志里 `claim tool event failed` 是否消失、`tool event dispatched` 是否出现，以及 `trigger_message` 是否出现新行。

## Alternatives considered

**在同一变更里只升 tools 到 HEAD**——tools HEAD 已改名成 `ToolEventService.ClaimToolEvent` 并删掉旧 RPC，只升 tools 会让 worker 0.0.14 的 bridge 一直拿到 `UNIMPLEMENTED`；必须同轮把 worker 也升到 0.0.15 才能配对。落选。

**等 tools 升级后再给 bridge 加 tools 配置**——配置会长期落后于镜像：0.0.14 起 bridge 启动就会尝试轮询，缺 `TOOLS_SERVICE` 时只能拿到默认地址 `tools`（不带端口），失败原因更难排查。落选，配置与镜像同轮更新。

**把 OAuth 完成事件包装成普通 `InboundMessage` 投递**——能复用 dispatch 路径，但需要伪造 `message_id`（dispatch history、去重、回复追踪都依赖它），用户还会在会话里看到一条不是自己发的消息。这是应用侧已经否决的方案，落选。

**把事件正文放进 `trigger` 信号参数**——少一次 DB 写入，但信号参数不进入会话上下文，模型看不到；还会把正文塞进 workflow history。落选，payload 留在 `trigger_message`。

**在 faary 里再加一个专门消费 OAuth 事件的 Deployment**——bridge 已经持有 Temporal client 与 activities 的调用路径，新增进程只会多一份镜像、SA 与滚动更新面。落选。

## Consequences

- 只有 bridge 多了两项 env；轮换 `grpcTokenFaaryTools` 现在要同时重启 `tools`、`agent-worker-activities` 与 `agent-bridge`（见 [`SECRETS.md`](../../../../SECRETS.md)）。
- 本轮只换 worker tag，不改 env / schema；但 **worker 与 tools 必须配对**：worker 0.0.15 依赖 tools 的 `ToolEventService`，tools 0.0.5 又删掉了 worker 0.0.14 用的旧 RPC。只回退其中一侧会让事件轮询失败（每秒 warning），普通消息链路不受影响。
- tools 不可达或未升级时，bridge 会以 1 秒间隔持续 claim 失败并记 warning；这是可见的部署依赖信号，但会污染日志。排障先看 bridge 日志里的错误码，而不是只看 Pod 是否 Ready。
- 投递是 at-least-once：`trigger_message` 已写入但发信号失败时，`FailToolEvent(retryable=true)` 的重试会再写一条，模型可能看到重复的 `(!trigger)` 内容；未消费行没有 TTL/上限。
- migration 0.0.3 会让 activities 的 init 多跑两条 SQL；`00005` 建唯一索引是阻塞操作，生产表大时要在低峰执行，且必须先确认没有重复行，否则 activities 会停在 `Init`、DB 相关 activity 全部不可用。0.0.15 不再新增迁移，schema 已是最新时 init 是 no-op。
- 0.0.15 与 0.0.3 仍是可变 tag：重新 push 同名 tag 后 `IfNotPresent` 不会重拉，要 `kubectl -n faary rollout restart deploy/<name>` 或换新 tag。
- trigger 依赖 tools 侧真的把 OAuth 完成事件入队；没有可用的 OAuth 应用时，只能验证 bridge 的轮询与 workflow 的读/消费路径，不能验证端到端授权。

## Testing

2026-12-07（只读校验，未 apply）：

- `kubectl kustomize namespaces/faary` 渲染出五处 `agent-worker:0.0.15`、一处 `agent-worker-migration:0.0.3`、两处 `tools:0.0.5`（init + 主容器）；
- `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` 各恰好两处（`agent-worker-activities` 与 `agent-bridge`）；
- 渲染结果 `kubectl apply --dry-run=client -f -` 与 `kubectl apply --dry-run=server -n default -f -` 通过；
- migration 00005 的重复行查询只作为应用前的人工核对项，没有连生产库执行；真实 OAuth 端到端仍未验证。
