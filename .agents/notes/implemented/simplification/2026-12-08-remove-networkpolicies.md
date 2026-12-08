# Agent Note: 移除全部 NetworkPolicy

Status: implemented

## Problem

NetworkPolicy 是分几次零散加进来的：2026-11-29 加 `temporal-web-allow-cloudflared`，2026-11-30 加 `services-allow-cloudflared`，2026-12-02 加 `site-allow-cloudflared`，2026-12-08 又分别给 `agent-assets` 和 `gotenberg` 各加一条。结果是：

- **覆盖不完整**：五个 `agent-worker` 进程与 `valkey` 没有任何策略；业务服务又分成并入 `services-networkpolicy.yaml` 与单独新建两种写法，新增服务时要先判断该不该并入、`podSelector` 要不要改。
- **语义容易误读**：NetworkPolicy 是“选中即隔离”，只限制入站。新增端口或新增调用方时漏改规则，表现是连接被拒绝；没被选中的负载则完全不受限制。两类对象混在一起，清单里很难看出哪条流量真的被收口。
- **是否生效不确定**：这些策略依赖 VPC CNI / EKS Auto Mode 的 network policy 能力，未开启时策略被直接忽略。清单上写着“只放行 X”，集群里实际可能是全放行，安全边界变成了错觉。

用户明确提出：现在项目里的 NetworkPolicy 不清晰、也没有必要，先全部移除；以后有具体的权限配置需求时再加。

## Decision

1. **删除五个策略清单**：`namespaces/faary/temporal-web-networkpolicy.yaml`、`namespaces/faary/services-networkpolicy.yaml`、`namespaces/faary/agent-assets-networkpolicy.yaml`、`namespaces/facilities/site-networkpolicy.yaml`、`namespaces/facilities/gotenberg-networkpolicy.yaml`。两个 `kustomization.yaml` 同步去掉条目，渲染结果里不再出现 `networking.k8s.io/v1/NetworkPolicy`。
2. **清单注释按现状更新**：`gotenberg.yaml` 与 `site-deployment.yaml` 去掉“入站只放行某命名空间”的表述，改为说明当前没有 NetworkPolicy；`kustomization.yaml` 的服务注释不再承诺入站范围。
3. **文档同步**：`README.md`、`PROJECT_STRUCTURE.md` 与 `IMAGE_TAG_HISTORY.md` 当前值表里关于 NetworkPolicy 的描述一并移除；更新历史中的旧记录保留为历史，不改写。
4. **`apply.sh` 的 `prune_allowlist` 保留 NetworkPolicy 类型**（`faary`、`facilities` 各一行）：它只决定 `--list-prune` 会检查哪些类型，保留是为了让集群里残留的旧策略能被列出来；清单里已经没有任何策略，allowlist 不代表“还会创建”。脚本注释写明这一点。
5. **集群里的旧对象不由 agent 删除**：`faary` 与 `facilities` 都不是 `development` 单元，按[应用边界](../../../../AGENTS.md#应用边界重要)只能由人确认后执行。删除顺序是先只读列出、再手工删：

   ```bash
   ./namespaces/faary/apply.sh --list-prune        # 只列出，不删除
   ./namespaces/facilities/apply.sh --list-prune
   kubectl -n faary delete networkpolicy temporal-web-allow-cloudflared services-allow-cloudflared agent-assets-allow-faary-cloudflared
   kubectl -n facilities delete networkpolicy site-allow-cloudflared gotenberg-allow-faary
   ```

   如果集群已经开启 VPC CNI 的 network policy，残留策略在删除前仍会生效——先删对象，网络限制才真正消失。
6. **以后按具体需求再加**：不预置策略，也不为了“看起来收口”而给每个服务补一份。真的需要限制某条入站/出站时，按当时的调用方与端口写一份最小规则，并确认集群的 network policy 能力已开启。

## Alternatives considered

- **只删跨命名空间的几条，保留 `services-allow-cloudflared`**：仍然要维护 `podSelector` 与端口列表，而且“选中即隔离”让未列出的调用方直接失败；用户要求的是全部移除，保留一部分只会让边界更难解释。落选。
- **保留策略、只补注释说明覆盖范围**：解决不了“是否真的生效”和“新增服务要不要改”的问题，也与“不清晰、没有必要”的判断相悖。落选。
- **同时从 `prune_allowlist` 删掉 NetworkPolicy**：清单里没有该类型后，`--list-prune` 再也不会报告集群里的残留对象，旧策略可能长期留在集群里（若已开启 network policy 就仍在拦截）。保留一行类型成本很低。落选。
- **直接 `kubectl delete` 集群对象**：违反“非 `development` 单元不自动 apply/删除”的边界，删除是写操作，必须由人确认。落选。
- **改用 Cilium 或默认拒绝的集群级策略**：需要先改集群网络插件与默认行为，范围远大于“移除不清楚的配置”，而且当前没有具体权限需求。落选。

## Consequences

- **好处**：清单少五个策略对象，`faary` 不再有共享的 8000/50050 入站规则；“哪些流量被限制”不再需要从多份 `podSelector` 里拼出来，新增服务时也不需要再判断是否并入某份策略。
- **代价**：集群内命名空间之间默认全放行，`cloudflare` → 业务端口、`faary` → `facilities`、`facilities` 内部访问都不再有网络层限制。安全边界回到 ClusterIP 的集群内可达性、Cloudflare Access 与各服务的 gRPC token 等应用层控制；`site` 这类能改写 Valkey 的站点尤其依赖 Cloudflare Access。
- **残留与回滚**：集群里的五个 NetworkPolicy 对象会一直存在，直到人按上面的命令删除；期间如果已开启 network policy，它们仍是生效的。回滚是把对应文件与 `kustomization.yaml` 条目加回来，再按单元重新 apply。
- **重新引入的前提**：需要先确认 VPC CNI 的 network policy 能力是否开启，并把“所有调用方 + 端口”一次写全；否则策略一旦生效，会先打断现有的服务间调用。

## Testing

2026-12-08 只读校验（未 apply）：

- `kubectl kustomize namespaces/faary`、`namespaces/facilities` 渲染通过，输出里不再有 `kind: NetworkPolicy`；
- `grep -R NetworkPolicy` 在 `namespaces/` 下只剩 `apply.sh` 的 `prune_allowlist` 与说明注释，没有清单对象；
- `./namespaces/faary/apply.sh --dry-run`、`./namespaces/facilities/apply.sh --dry-run` 的 server dry-run 不再计划创建策略（真正的 apply 与集群对象删除仍由人执行）。
- 本地 OrbStack context（当前 `kubectl` context）下 `./namespaces/facilities/apply.sh --list-prune` 仍列出 `networkpolicy.networking.k8s.io/gotenberg-allow-faary` 与 `networkpolicy.networking.k8s.io/site-allow-cloudflared` 两条残留对象，`faary` 没有候选——只列出、未删除，证明 allowlist 保留该类型可以找到旧策略；生产 context 与真正的 apply 仍由人执行。
