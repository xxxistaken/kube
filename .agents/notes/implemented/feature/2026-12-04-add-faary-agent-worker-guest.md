# Agent Note: faary 支持 guest 类型消息的部署侧变更

Status: implemented

## Problem

`xxxistaken-agent` 从 0.0.10 起支持 guest 类型消息：`bridge` 对 `uid=0` 的入站消息不再走 `DispatcherWorkflow`，而是按消息服务给出的 `identity_id` 路由到 `guest-{identity_id}` 的 `GuestWorkflow`，任务队列是 `guest`。`namespaces/faary/` 当时只有四个 worker Deployment（`activities` / `dispatcher` / `sub-task-demo` / `bridge`），没有任何进程消费 `guest` 队列，游客 workflow 只会一直排队。

同一版本里 `activities` 还新增了 account 的 gRPC 客户端（channel identity 等 activity），CLI 把 `ACCOUNT_SERVICE` 标为必填；现有清单没有这个变量，直接升级会让 `agent-worker-activities` 在参数解析阶段退出（CrashLoopBackOff）。另外，guest 会话依赖 migration 0.0.2 里 `identity_id` 等 schema 变更，而线上 init 迁移仍 pin 在 0.0.1。

这三件事只有一起做才能得到「升级后 guest 消息可用」的状态：只换 tag 会丢 guest 任务并让 activities 启动失败，只加 guest Deployment 会缺列。

## Decision

`namespaces/faary/` 在 2026-12-04 同轮做四处变更：

1. **镜像 tag**：四个既有 worker 与新增的 `agent-worker-guest` 统一到 `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/agent-worker:0.0.10`；`agent-worker-activities` 的 init 迁移镜像从 `agent-worker-migration:0.0.1` 升到 `0.0.2`。两个镜像独立记录在 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。
2. **新增 `agent-worker-guest` Deployment**（`agent-worker-guest-deployment.yaml`，已列入 `kustomization.yaml`）：与 dispatcher 同源同镜像，`command: guest`，环境变量为 `TEMPORAL_SERVICE` / `S3_BUCKET` / `LOG_LEVEL` 与四个 `AI_*` 键（0.0.11 起另有 `THINK_LEVEL=high` 与 `USE_FACILITIES=true`，见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)）；不直接访问数据库，没有 init 容器；`terminationGracePeriodSeconds: 600`（与 dispatcher 同理，等模型调用收尾）。
3. **activities 增加 account 客户端**：在 `MESSAGE_SERVICE_TOKEN` 之后注入 `ACCOUNT_SERVICE=account-headless:50050` 与 `ACCOUNT_SERVICE_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryAccount`），地址用 headless Service，理由与 message / tools 一致。
4. **迁移与 worker 同轮**：migration 0.0.2 的 `migrate ... up` 仍只挂在 activities 的 init 容器上，先于该 Pod 的主容器执行；其余 worker 的 DB 调用都经 Temporal 到 activities，因此 schema 迁移实际被 activities 的就绪 blocking，不会被新 worker 抢先使用。

## guest 路由与配置

- bridge 对 `uid == 0` 的消息走 `guest-{identity_id}` / `guest` 队列；`identity_id <= 0` 时记 error、`AcceptAgentDispatch` 释放 lease 后丢弃，不会退化成所有游客共享的 `guest-0`。这条规则在应用侧，清单只负责让 `guest` 队列有 worker。
- guest 与 dispatcher 共用 `secrets` 的 `aiClient` / `aiBase` / `aiKey` / `aiModel` 四个键，但各自建模型客户端；换 provider 或模型时两个 Deployment 一起受影响。
- guest 不注入 `FACILITIES_REDIS_HOST`：facilities 地址仍只属于 activities。0.0.10 时 guest 也不注入 `USE_FACILITIES`（游客 `uid=0`，`check_is_developer` 显式拒绝 `uid <= 0`，指令 / skill 覆盖本来就不会生效）；0.0.11 起改为注入 `USE_FACILITIES=true`，打开 workflow 级的 `override:guest-think`；0.0.17 起同一开关也放行 `override:guest-instructions`（内容覆盖取消 developer 门控，对所有游客生效，见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)）。理由与边界见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)。
- guest 不挂 Service / Ingress / 探针，与其它 worker 一致；S3 读写走 ServiceAccount `agent-worker` 的 EKS Pod Identity。

## guest onboarding handoff（0.0.18 起）

0.0.18 起 guest 的收尾不再由 guest 给用户发确认：注册/绑定成功后 workflow 静默跑一轮 `(!handoff)` 生成交接摘要，写一条 `target=dispatcher` 的 `trigger_message`（`event_type: guest.onboarding_handoff`）并 signal `dispatch-{uid}`，随后把 guest session 的 S3 对象改名备份。部署侧影响：五份 Deployment 只换 tag，无新环境变量、无 migration；通用桶的 rename 是 copy + delete，SA `agent-worker` 的 `s3:DeleteObject` / `s3:DeleteObjectVersion` 已于 2026-12-07 补入角色（[SA note](../architecture/2026-11-30-add-faary-agent-worker-service-account.md) 记录的原策略只有 List / Get / Put）。发布顺序、在途 workflow 处理与未覆盖的纯 `FAARY-...` 路径见 [handoff note](2026-12-07-add-faary-agent-worker-guest-handoff.md)。

## 迁移与版本顺序

- migration 0.0.2 更新 `agent_worker` schema；应用侧 guest note 记录的关键变更是 migration 00002 的 `identity_id` / bigint 调整。它仍是 golang-migrate `up`，没有 down 路径，升级前要按不可回滚对待。
- 迁移仍由 activities 的 init 容器串行执行；activities 多副本时靠 PostgreSQL advisory lock，已是最新则 no-op。
- 应用侧把 `DispatchInitParam.identity_id` 改成必填。当前线上没有在途 dispatcher；如果实际仍有旧 workflow，滚动更新后 replay 会因缺字段失败，需要先让历史 workflow 收尾。

## Verification

2026-12-04：

- `kubectl kustomize namespaces/faary` 渲染出 9 个 Deployment；`agent-worker` 主镜像恰好五处 `0.0.10`，migration init 恰好一处 `0.0.2`；
- `agent-worker-guest` 的 `command` 为 `guest`，`AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL` 各一处，`terminationGracePeriodSeconds: 600`，没有 init 容器；0.0.10 时没有 `USE_FACILITIES`（0.0.11 起新增，见 think level note）；
- `ACCOUNT_SERVICE` / `ACCOUNT_SERVICE_TOKEN` 只在 `agent-worker-activities`，`ACCOUNT_SERVICE` 值为 `account-headless:50050`；`MESSAGE_SERVICE` / `TOOLS_SERVICE` / `FACILITIES_REDIS_HOST` 均未受影响；
- `kubectl apply --dry-run=client -f` 与 `kubectl apply --dry-run=server -n default -f` 都通过（server dry-run 落在 `default`，只校验 API schema，未创建任何对象）；
- `bash -n namespaces/faary/apply.sh` 通过。

未在线上 apply；镜像拉取、迁移、guest 对话端到端都需要人工应用后验证。

## Alternatives considered

**只升级 tag，不新增 guest Deployment**——`bridge` 仍会把游客消息投到 `guest` 队列，但没有 worker 消费，workflow 永远停在排队状态；同时 activities 缺 `ACCOUNT_SERVICE` 会直接启动失败。落选。

**把 guest 进程放进 dispatcher 的 Deployment（多容器或换 command）**——两个进程消费不同任务队列、扩缩容与故障边界不同，同 Pod 会把生命周期绑死；worker 镜像无 ENTRYPOINT，一个 Pod 也只能有一个 `command`。落选。

**让 guest 复用 dispatcher 任务队列 / workflow**——这是应用侧决策，已由 `GuestWorkflow` 按 `identity_id` 隔离；合回 dispatcher 会让所有游客共享 `dispatch-0` 的 session 与 recent 路由。落选。

**guest 保持默认 30s**——guest 与 dispatcher 一样会在 round 中调模型，默认 30s 容易打断收尾；给 600 与 dispatcher 对齐，代价只是滚动更新最多多等 10 分钟。落选。

**把 `USE_FACILITIES` 也注入 guest**——0.0.10 时游客永远不是 developer，开关只会打开一个不会生效的依赖，因此落选；0.0.11 引入不查 developer 的 `override:guest-think` 后重新评估并改为注入（见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)），该结论仅对 0.0.10 成立。

**`ACCOUNT_SERVICE` 用常规 ClusterIP `account:50050`**——可用，但应用侧对 account channel 配了 `round_robin`，headless Service 才能让 DNS 返回每个 Ready Pod 做客户端负载均衡；与 message / tools 的写法也保持一致。落选。

**把 account 地址做成 ConfigMap 或 Secret**——它不是凭据、也不按环境变化，固定值直接写清单最直观。落选。

**先只发 migration 0.0.2，再单独发 worker 0.0.10**——两步之间新 schema 对旧 worker 一般是兼容的（新增列/扩类型），但需要两次人工 apply，反而增加窗口；同轮发布让 activities 的 init 保证 schema 先于数据路径就绪。落选。

## Consequences

- worker 从四个变五个：换 `agent-worker` tag 要同步改五处，公共环境变量（Temporal / S3 / LOG_LEVEL）也重复五份；迁移镜像仍只在 activities 一处。
- 新增一个常驻进程与一份模型客户端配置，`guest` 队列的消息不再堆积；`replicas: 1` 时滚动更新期间游客请求会短暂排队，不丢消息（workflow 由 Temporal 持久化）。
- guest 与 dispatcher 共用 `aiClient` / `aiBase` / `aiKey` / `aiModel`：轮换任一键要同时重启两个 Deployment；缺 `aiClient` 会让两个 Pod 都停在 `CreateContainerConfigError`。
- activities 新增对 account gRPC 的依赖：`ACCOUNT_SERVICE_TOKEN` 轮换时要同时重启 account 与 activities；NetworkPolicy 已放行同命名空间 50050，无需改策略。
- migration 0.0.2 不可回滚；回退 worker 版本不会回退 schema，回退前要确认旧版本能读新 schema（新增列/扩类型通常可读，但本次未验证）。
- 游客链路在 0.0.10 时仍受应用侧施工状态限制（`GuestContext` 的工具与 `guest_instructions.md` 尚未定稿）；0.0.18 起注册成功会 handoff 到主对话，但 handoff 尚未在真实集群 + 账号服务上联调，部署就绪仍不等于端到端可用。排障先看 `kubectl -n faary logs deploy/agent-worker-guest`（handoff 失败记 error）与 Temporal workflow history，再看 message 侧是否提供了 `identity_id`。
- `faary` 仍是线上单元，按应用边界只由人确认后 apply；本 note 与清单都不进入自动流程。

## Related

- [agent-worker 0.0.18：游客注册成功后向主对话 handoff](2026-12-07-add-faary-agent-worker-guest-handoff.md)
- [思考深度 THINK_LEVEL 与 0.0.11–0.0.13 升级](2026-12-04-add-faary-agent-worker-think-level.md)
