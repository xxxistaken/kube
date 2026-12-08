# Agent Note: faary 三个业务服务的 headless Service

Status: implemented

## Problem

`faary` 里的 `account` / `message` / `tools` 各自只有一个 ClusterIP Service（见 [account/message/tools note](../feature/2026-11-30-add-faary-account-message-tools-services.md)）。ClusterIP 是 kube-proxy 背后的虚拟 IP：客户端建好一条连接就固定在同一台后端 Pod 上。对 gRPC 这种长连接（`message` 调 `account`、worker 调 `message`）来说，即使把 Deployment 扩到多副本，单个客户端进程也只会把流量压到一个 Pod，扩副本对吞吐几乎没有帮助。

要让客户端按 Pod 分摊，它必须先看到全部后端地址。headless Service（`clusterIP: None`）正是这个入口：不分配虚拟 IP，DNS 直接返回每个 Ready Pod 的地址。用户要求为三个服务分别建一个 headless Service。

## Decision

`namespaces/faary/headless-services.yaml` 新增三个 Service 对象，并列入同目录 `kustomization.yaml` 的 `resources`：

| 对象 | 选择器 | 端口 |
| --- | --- | --- |
| `account-headless` | `app.kubernetes.io/name: account` | `http` 8000 → 容器 `http`、`grpc` 50050 → 容器 `grpc` |
| `message-headless` | `app.kubernetes.io/name: message` | 同上 |
| `tools-headless` | `app.kubernetes.io/name: tools` | 同上 |

2026-12-08 起同一份文件里还包含 `shortlink-headless`（`http` 8000 / `grpc` 50050，见 [shortlink note](../feature/2026-12-08-add-faary-shortlink-service.md)）与 `agent-assets-headless`（只暴露 `grpc` 50050，见 [agent-assets note](../feature/2026-12-08-add-faary-agent-assets.md)）。它们沿用下面的共同约定；`agent-assets` 没有 HTTP 端口，所以只暴露 gRPC。

四条共同约定：

1. **与常规 Service 并存**：`account` / `message` / `tools` 三个 ClusterIP Service 原样保留、名称不变，headless 是给需要按 Pod 粒度连接的调用方的另一个入口。Cloudflare Tunnel 指向的 `*.faary.svc.cluster.local:8000` 继续走常规 Service；`message` 调 account 的 `ACCOUNT_GRPC_ADDR` 在同批之后（2026-12-01，`message` 0.0.5）改为 `dns:///account-headless:50050`。
2. **端口集合与常规 Service 一致**：`http` 8000 与 `grpc` 50050 都暴露，`targetPort` 按容器端口名引用。客户端按需选其中一个：需要客户端负载均衡时用 `grpc`，只想按 Pod 直连排障时用 `http`。
3. **`publishNotReadyAddresses` 保持默认 `false`**：只有 Ready 的 Pod 进入 Endpoints 与 DNS。滚动更新中或迁移 init 还没完成的 Pod 不会被解析到；代价是全部 Pod 都不 Ready 时 DNS 返回空，客户端要能重试。
4. **标签与常规 Service 相同**：`app.kubernetes.io/name`（也是选择器）、`part-of: faary`、`component: api`；`managed-by` 仍由 `kustomization.yaml` 的 `labels` 转换器注入。`--list-prune` 的 `prune_allowlist` 里已经有 `core/v1/Service`，`apply.sh` 无需改动。

### 调用方切换（2026-12-01，同一变更）

与这三个 Service 同一批改动里，把**指向这三个服务的 agent-worker 环境变量换成了 headless 地址**（实际被引用的是 message 与 tools）：

- `namespaces/faary/agent-worker-activities-deployment.yaml` 与 `agent-bridge-deployment.yaml` 的 `MESSAGE_SERVICE` 从 `message:50050` 改为 `message-headless:50050`；
- `agent-worker-activities` 同批新增 `TOOLS_SERVICE=tools-headless:50050`（与 `TOOLS_SERVICE_TOKEN` ← `secrets/grpcTokenFaaryTools` 一起，见 [gRPC token note](../feature/2026-11-30-add-faary-grpc-auth-token.md)），一开始就写 headless 地址，没有从常规 Service 改过来的过程；
- `agent-worker-dispatcher` 与 `agent-worker-worker`（0.0.20 起替代 `agent-worker-sub-task-demo`）不引用这三个服务，没有可换的变量；
- `message` 的 `ACCOUNT_GRPC_ADDR` 属于服务间调用（`message` 不是 agent-worker 进程）：本批 headless Service 入库时仍是 `account:50050`，同日随后（`message` 升 0.0.5 那批）改为 `dns:///account-headless:50050` 并加 `ACCOUNT_STUB_ENABLED=false`，让 `message` 也按 Pod 分摊。

地址格式不变（裸服务名 + 显式端口），只是把解析目标从虚拟 IP 换成 Pod 列表。

### 怎样真的用上

headless Service 只负责“让 DNS 返回多个 Pod 地址”，是否分摊由客户端决定：

- gRPC-go 的默认负载策略是 `pick_first`：即使目标是 headless 名字，默认也只连解析到的第一个地址（近年版本默认用 DNS resolver，老版本默认 passthrough）。要分摊得配 `round_robin` 服务配置（必要时把目标写成 `dns:///account-headless:50050` 显式选 resolver）。
- DNS 在建立连接时才重新解析；长连接不会因为扩缩容自动迁移，Pod 被替换后旧连接断开、由客户端重连。
- worker 侧的 `MESSAGE_SERVICE` 现在指向 `message-headless:50050`，但值仍是纯 `host:port`：gRPC-go 的默认策略是 `pick_first`，会把 DNS 解析到的第一个地址作为连接，请求不会自动摊到所有 Pod。要让 `MESSAGE_SERVICE` 真正分摊，应用仓库还得给 dial 配 `round_robin` 服务配置（或改用 `dns:///` 目标）——headless 名字只是前提。
- headless 至少让客户端能看到全部 Ready 的 Pod：message Pod 失效后，gRPC 重新解析时可选的下一个地址是另一个 Pod，而不是一个不变的虚拟 IP。

## Alternatives considered

- **把常规 Service 直接改成 headless**：少一个对象，但 `account:8000` 这类名字现在被 Cloudflare Tunnel 配置和既有环境变量使用；改成 headless 后这些客户端拿到的是一组 Pod IP，依赖“一个稳定虚拟 IP”的行为都会变。多留一个 Service 让切换成为调用方的单点选择。落选。
- **每个服务一份 `*-headless-service.yaml`**：与 `development` 的 `postgres-headless-service.yaml` / `valkey-headless-service.yaml` 命名一致；但那两个是 StatefulSet 的 governing Service，必须与各自 StatefulSet 同名。这里三个对象形状完全相同、总是一起改，一份文件让“三个 headless Service”作为整体 review，也与 `services-networkpolicy.yaml` 一份文件覆盖同三个服务的做法一致。落选：一份文件三个对象。
- **把 headless Service 追加进 `account.yaml` / `message.yaml` / `tools.yaml`**：保持“一个服务一个文件”的既有约定；但 headless 是独立的一组寻址入口，追加会让三份已经很长的清单再长一截、diff 散在三个大文件里，也让“新增了三个 Service”不容易一眼看全。落选。
- **`publishNotReadyAddresses: true`**：StatefulSet 的 peer discovery 常这么配，DNS 不依赖 Readiness；但这里会让客户端在 Pod 还在跑迁移 init 或探针未通过时就解析到它。落选。
- **改用 StatefulSet + governing headless Service**：能同时得到稳定 Pod 名，但这三个服务无状态、迁移在 init 完成、不挂盘，Deployment 已经够用，改 StatefulSet 只会增加滚动更新与命名约束。落选。
- **给 headless Service 另写 NetworkPolicy**：不需要。headless 不改变流量的形状——目标仍是 Pod IP + 8000/50050，而 `services-allow-cloudflared` 已按 Pod 选中并放行 `faary` 内的 8000/50050。落选。
- **只在 headless 上暴露 gRPC 50050**：端口面更小，但“headless 是同一服务的另一种寻址方式”会变得模糊，以后要用 Pod 粒度看 HTTP 又得再加一个端口。落选：两个端口都与常规 Service 一致。

## Consequences

- 三个服务各有两种集群内地址：`account:50050`（虚拟 IP，kube-proxy 转发）与 `account-headless:50050`（Pod 列表，客户端自选）。哪一个生效取决于调用方怎么连——清单已经把门打开，是否用上是应用侧的决定。
- `agent-worker-activities` / `agent-bridge` 的 `MESSAGE_SERVICE` 改指 `message-headless:50050` 后，连接目标是 Pod IP：message Pod 重启或滚动更新时旧地址消失，worker 靠 gRPC 重连 + 重新解析恢复；`pick_first` 下仍只连一个 Pod，真正的请求分摊要应用侧配 `round_robin`。
- DNS 返回的是 Pod IP：Pod 重建后地址变化，长连接不会自动迁移，需要客户端 resolver 重新解析或重试。
- 默认只发布 Ready Pod：滚动更新期间 Endpoints 会短暂为空，客户端必须处理解析为空或连接失败。
- 多三个 Service 对象；`core/v1/Service` 已在 `faary` 的 `prune_allowlist` 里，`--list-prune` 的候选范围不变。
- 未 apply：`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只能由人确认后执行 `./namespaces/faary/apply.sh`。headless Service 本身对正在运行的 Pod 没有影响（不改现有 Service 的端口与名字），但 worker 的 `MESSAGE_SERVICE` / `TOOLS_SERVICE` 是环境变量、不会热更新，apply 后要 `kubectl -n faary rollout restart deploy/agent-worker-activities deploy/agent-bridge` 才生效。

## Verification

- `kubectl kustomize namespaces/faary` 渲染出 6 个 Service（`account` / `message` / `tools` 与三个 `*-headless`）：三个 headless 都带 `clusterIP: None`、选择器 `app.kubernetes.io/name=<svc>`、`http` / `grpc` 两个命名端口，并自动带上 `managed-by: faary`；
- `kubectl create --dry-run=client -f <渲染结果>` 通过；
- `kubectl apply --dry-run=server -n default -f <渲染结果>` 通过（本地 OrbStack 集群没有 `faary` 命名空间，server dry-run 落在 `default`，只校验 API schema，未创建任何对象）；
- 把 `agent-worker-activities` 与 `agent-bridge` 的 `MESSAGE_SERVICE` 改为 `message-headless:50050` 后重新渲染，两处值均为 `message-headless:50050`，client 与 server dry-run 再次通过（2026-12-01）；
- `agent-worker-activities` 新增 `TOOLS_SERVICE=tools-headless:50050` 后重新渲染，渲染结果里该值为 `tools-headless:50050`，client dry-run 通过（2026-12-01）；
- 合并 `origin/main` 的 `message` 0.0.5 后重新渲染，`message` 的 `ACCOUNT_GRPC_ADDR=dns:///account-headless:50050`、`ACCOUNT_STUB_ENABLED=false`，三处 headless Service 与常规 Service 并存（2026-12-01）；
- 未在线上 apply，也没有验证实际 DNS 记录与 gRPC 客户端行为：应用之后在 `faary` 的 Pod 里跑 `nslookup account-headless.faary.svc.cluster.local` 才能确认返回的是 Pod 地址。
- 2026-12-08 新增 `agent-assets-headless` 后重新渲染：该 Service 带 `clusterIP: None`、选择器 `app.kubernetes.io/name: agent-assets`、只含命名端口 `grpc 50050`；`kubectl apply --dry-run=client` 通过。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
