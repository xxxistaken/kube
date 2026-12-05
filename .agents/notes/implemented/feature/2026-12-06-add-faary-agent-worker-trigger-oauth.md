# Agent Note: faary 的 agent-worker trigger 与 OAuth 完成事件

Status: implemented

## Problem

OAuth 授权在浏览器里完成，时间点不在任何一轮对话内。在 agent-worker 0.0.14 之前，bridge 虽然已经连上消息服务，但没有 tools 客户端，也没有任何消费 OAuth 完成事件的循环：用户授权成功后，tools 服务侧排队的事件没人取，agent 只能等用户下一条消息才可能发现账号已连上，体验上像是“授权没生效”。

应用侧（`xxxistaken-agent`）已经在 0.0.14 里实现了通用的 trigger 唤醒：`trigger_message` 表存 agent 可见的触发内容，`trigger` 信号唤醒 `dispatch-{uid}`，模型调用 `temporal__get_trigger` 读到后才标记消费；bridge 新增 tools 事件循环，把 `ClaimOAuthCompletionEvent` 拿到的事件写成 trigger 再发信号。本仓库原先 pin 的是 0.0.13 与 migration 0.0.2，清单里既没有 `trigger_message` 的 schema，也没有 bridge 需要的 tools 地址与 token，所以这套能力即使镜像已经构建也无法在集群里生效。

## Decision

把 `faary` 的五个 agent-worker Deployment 统一升到 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker:0.0.14`，把 `agent-worker-activities` 的 init 迁移镜像升到 `agent-worker-migration:0.0.3`，并只给 `agent-bridge` 增加 tools 的两项配置：

| 变更 | 位置 | 内容 |
| --- | --- | --- |
| worker 镜像 | 五份 Deployment 的主容器 | `agent-worker:0.0.13` → `0.0.14`（同一镜像，必须一起升） |
| 迁移镜像 | `agent-worker-activities` 的 init `migrate` | `agent-worker-migration:0.0.2` → `0.0.3` |
| tools 地址 | `agent-bridge` | 新增 `TOOLS_SERVICE=tools-headless:50050` |
| tools token | `agent-bridge` | 新增 `TOOLS_SERVICE_TOKEN`，取自 `secrets/grpcTokenFaaryTools` |

除此之外不改清单：activities 已有的 `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` 继续供 tools activity 使用；dispatcher / guest / sub-task-demo 不直连 tools；NetworkPolicy 已经放行同命名空间到 `50050`，不需要新增规则。

**schema（migration 0.0.3）**：在既有 guest schema 之后追加 `00004_triggers`（枚举 `trigger_target` 与表 `trigger_message`）和 `00005_dispatch_history_uid_unique`（登录用户 `(uid, message_id) where uid > 0` 的 partial unique index）。前者给 trigger 落库，后者让 trigger 启动的 `dispatch-{uid}`（`identity_id=0`）与普通消息按 uid 去重，避免 1 小时恢复循环把同一消息再投一次。

**运行链路**：bridge 的 tools 事件循环空队列时约 1 秒后再试；取到事件后先经 activities 写 `trigger_message`（`uid` 取自事件、`identity_id=0`、`target=dispatcher`），再以 `start_signal=trigger`、`start_signal_args=[]` 对 `dispatch-{uid}` 做 signal-with-start，派发成功才 `Ack`，失败 `Fail(retryable=true)`。workflow 侧 `TemporalContext.before_run` 按 `uid + target` 读未消费行、注入 `(!trigger)` 并注册 `temporal__get_trigger`；只有模型真的调用该工具，`after_run` 才把行标为已消费。事件内容只给 agent 看，不进入用户消息。

## 版本与外部契约

- **worker 0.0.14**：本仓库 pin 的 tag 对应 `xxxistaken-agent` 的提交 `c4fce2f`（该仓库本地同时打了 `worker-0.0.14`），trigger 功能在更早的 `334f478` / `be5481c` 已实现。
- **bridge 使用 pull 队列契约**：`ConnectionService.ClaimOAuthCompletionEvent` / `AckOAuthCompletionEvent` / `FailOAuthCompletionEvent`，对应 `xxxistaken-agent` 的 `deps/proto` pin `96f0d3c`，上游 faary-tools 是 `da80078`..`44d53b8` 这段。
- **tools 侧前提**：本仓库当前 pin 的 `faary/tools:0.0.4` 是 2026-12-04 升上来的，而 faary-tools 的 OAuth 完成事件 pull 队列到 `da80078`（2026-12-05）才加入；按仓库记录推断 0.0.4 不包含该 RPC，也不含配套的 `000004_oauth_completion_events` 迁移。应用前必须确认线上 tools 镜像包含它，否则 bridge 的每次 claim 都会得到 `UNIMPLEMENTED`、每秒记一条 warning，trigger 永远不会产生（普通消息链路不受影响）。
- **不要直接升到 tools HEAD**：faary-tools 的 `e027e43` 已把 RPC 改名为 `ToolEventService.ClaimToolEvent`（事件走 `event_type` + `payload_json`），并新增 `000005_tool_events` 迁移；与 worker 0.0.14 的客户端不一致，需要 worker 同步改造后才能配对升级。只升 tools 时，它的 init 容器会用同一镜像跑 `-direction up`，必须同时带上 `000004_*`。
- **migration 只 `up`**：回退 worker 不会回退 schema；`trigger_message` 当前没有清理/TTL，模型一直不读时未消费行会累积。

## 应用前核对

`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只交付命令、由人执行。应用前先做两项只读检查：

```sql
-- migration 00005 要求没有重复的登录用户 dispatch history；有输出就先清理再 apply。
select uid, message_id, count(*)
from agent_message_dispatch_history
where uid > 0
group by uid, message_id
having count(*) > 1;
```

```bash
kubectl diff -k namespaces/faary -n faary
./namespaces/faary/apply.sh   # 预演 → 确认 → apply
```

应用后按顺序看：activities 的 init 容器（`kubectl -n faary logs deploy/agent-worker-activities -c migrate`）先成功，再看 bridge 是否还在反复报 claim 失败、以及 `trigger_message` 是否出现新行。

## Alternatives considered

**在同一变更里把 tools 升到 HEAD 或某个更新的 tag**——tools HEAD 已经改名成 `ToolEventService.ClaimToolEvent`，与 worker 0.0.14 的客户端不兼容；仓库里也没有登记过包含旧契约的新 tools tag，凭空换 tag 会让问题从“事件没人消费”变成“RPC 不存在”。落选，先如实记录依赖，由人确认 tools 版本。

**等 tools 升级后再给 bridge 加 tools 配置**——配置会长期落后于镜像：0.0.14 的 bridge 启动就会尝试轮询，缺 `TOOLS_SERVICE` 时只能拿到默认地址 `tools`（不带端口），失败原因更难排查。落选，配置与镜像同轮更新。

**把 OAuth 完成事件包装成普通 `InboundMessage` 投递**——能复用 dispatch 路径，但需要伪造 `message_id`（dispatch history、去重、回复追踪都依赖它），用户还会在会话里看到一条不是自己发的消息。这是应用侧已经否决的方案，落选。

**把事件正文放进 `trigger` 信号参数**——少一次 DB 写入，但信号参数不进入会话上下文，模型看不到；还会把正文塞进 workflow history。落选，payload 留在 `trigger_message`。

**在 faary 里再加一个专门消费 OAuth 事件的 Deployment**——bridge 已经持有 Temporal client 与 activities 的调用路径，新增进程只会多一份镜像、SA 与滚动更新面。落选。

## Consequences

- 只有 bridge 多了两项 env；轮换 `grpcTokenFaaryTools` 现在要同时重启 `tools`、`agent-worker-activities` 与 `agent-bridge`（见 [`SECRETS.md`](../../../../SECRETS.md)）。
- tools 不提供该 RPC 时，bridge 会以 1 秒间隔持续 claim 失败并记 warning；这是可见的部署依赖信号，但会污染日志。排障先看 bridge 日志里的错误码，而不是只看 Pod 是否 Ready。
- 投递是 at-least-once：`trigger_message` 已写入但发信号失败时，`Fail(retryable)` 的重试会再写一条，模型可能看到重复的 `(!trigger)` 内容；未消费行没有 TTL/上限。
- migration 0.0.3 会让 activities 的 init 多跑两条 SQL；`00005` 建唯一索引是阻塞操作，生产表大时要在低峰执行，且必须先确认没有重复行，否则 activities 会停在 `Init`、DB 相关 activity 全部不可用。
- 0.0.14 与 0.0.3 仍是可变 tag：重新 push 同名 tag 后 `IfNotPresent` 不会重拉，要 `kubectl -n faary rollout restart deploy/<name>` 或换新 tag。
- trigger 依赖 tools 侧真的把 OAuth 完成事件入队；没有可用的 OAuth 应用时，只能验证 bridge 的轮询与 workflow 的读/消费路径，不能验证端到端授权。

## Testing

2026-12-06（只读校验，未 apply）：

- `kubectl kustomize namespaces/faary` 渲染出五处 `agent-worker:0.0.14`、一处 `agent-worker-migration:0.0.3`；
- `TOOLS_SERVICE` / `TOOLS_SERVICE_TOKEN` 各恰好两处（`agent-worker-activities` 与 `agent-bridge`）；
- 渲染结果 `kubectl apply --dry-run=client -f -` 与 `kubectl apply --dry-run=server -n default -f -` 通过；
- migration 00005 的重复行查询只作为应用前的人工核对项，没有连生产库执行。
