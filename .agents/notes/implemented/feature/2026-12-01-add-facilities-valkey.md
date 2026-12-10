# Agent Note: 新增 facilities 单元与开发期 Valkey

Status: implemented

## Problem

调试集群里的业务服务时，需要把一批数据（用户、会话、缓存键等）快速写进正在排查的实例，但生产库和业务命名空间不能随手改。仓库需要一个“用完即弃”的临时键值空间：能从集群内按服务名访问、单副本、占资源极小、不与业务对象共享命名空间与回收边界，也不面向用户。

`development` 单元里已有 Valkey，但它属于开发者本地环境：AOF 持久化、PVC、密码，语义是“共享开发依赖”，且该单元明确不部署线上集群；调试经常发生在线上集群，那里没有 `development`。把调试数据写进共享实例也会污染它。

## Decision

**后续变更（2026-12-10）**：本 note 记录的无持久化 Deployment `valkey` 已从清单删除，Service `valkey:6379` 改名不改，selector 改为指向持久化 StatefulSet `stateful-valkey`（AOF + PVC，见 [stateful note](2026-12-10-add-facilities-stateful-valkey.md)）。下面的临时实例取舍保留为当时的决策记录；facilities 单元的归属边界、无密码与安全边界仍然适用。

新增 `namespaces/facilities/`，与其它单元同构：

- `namespace.yaml`：`Namespace facilities`，标签 `app.kubernetes.io/name: facilities`。
- `kustomization.yaml`：显式列出 resources，`labels` 转换器注入 `managed-by: facilities`（`includeSelectors: false`）。
- `valkey-deployment.yaml`：单副本 Deployment `valkey`，镜像 `valkey/valkey:9-trixie`（与 `development` 同 tag，tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）。
  - **无持久化**：不挂卷，`args` 关掉 RDB（`--save ""`）与 AOF（`--appendonly no`）；Pod 重建即清空，正是调试脚本要的语义。
  - **无密码**（用户明确要求）：唯一的访问边界是 ClusterIP 与命名空间隔离。
  - **资源**：`requests` `cpu: 100m` / `memory: 64Mi`，`limits` `memory: 64Mi`（用户指定 100m / 64Mi；CPU 不设 limit，与 `development` 的 Valkey 一致，只限内存）。
  - **`--maxmemory 48mb` + 默认 `noeviction`**：数据面留在容器 64Mi 上限之下，写满时写入返回 OOM 错误，而不是把整个容器 OOMKill。
  - **探针**：`valkey-cli -h 127.0.0.1 ping` 等于 `PONG`；没有密码，不需要 `-a`。
- `valkey-service.yaml`：ClusterIP `valkey:6379`；从 `faary` 访问用 `valkey.facilities.svc.cluster.local:6379`。
- `apply.sh`：从 `cloudflare` 的脚本复制，命名空间名仍由目录名推出；`prune_allowlist` 为 `core/v1/Namespace`、`core/v1/Service`、`apps/v1/Deployment`（2026-12-02 起加 `networking.k8s.io/v1/NetworkPolicy`，2026-12-10 起加 `apps/v1/StatefulSet`）；运行提示与注释改为“`facilities` 不是 `development` 单元，不自动 apply”。

**应用边界**：`facilities` 不是 `development` 单元，按[非 development 不自动 apply 的规则](../process/2026-11-29-no-auto-apply-non-development.md)只由人确认后执行；本变更只交付配置与只读校验，没有在集群创建任何对象。规则按单元名判定，而不是按依赖是否自包含判定——即使 `facilities` 的依赖全在单元内，它也不属于 `development`。

**后续增补（2026-12-02）**：同目录新增内部运维站点 `site`（Deployment + Service:3000 + 只放行 `cloudflare` 的 NetworkPolicy），是独立决策，见 [site note](2026-12-02-add-facilities-site.md)；本 note 只记录 Valkey 本身。

**后续增补（2026-12-10）**：新增并列的持久化版 StatefulSet `stateful-valkey`（AOF + PVC、无密码，依赖集群默认 StorageClass，由顶层 [`cluster/`](../architecture/2026-12-10-add-cluster-default-storageclass.md) 提供），临时 Valkey 本身不变；是独立决策，见 [stateful-valkey note](2026-12-10-add-facilities-stateful-valkey.md)。

## Alternatives considered

- **复用 `development` 的 Valkey**——那个实例是本地开发的共享依赖（PVC + AOF + 密码），线上集群没有该单元，把调试数据写进去还会污染共享数据；落选。
- **放进 `faary` 命名空间**——省一个单元，但调试工具与业务负载共享命名空间和回收边界，删减工具时容易误伤业务对象，业务 Secret / NetworkPolicy 也会被卷进来；落选。
- **StatefulSet（+ 可选 PVC）**——与 `development` 同构，但没有持久化需求时 `volumeClaimTemplates`、headless Service 与稳定标识都没有收益；落选。（2026-12-10 起持久化版 `stateful-valkey` 取代了这里的临时 Deployment，Service 名不变，见 [stateful-valkey note](2026-12-10-add-facilities-stateful-valkey.md)。）
- **保留 AOF 但用 `emptyDir`**——`emptyDir` 只在容器重启（而非 Pod 重建）时保留，调试数据本来就该随 Pod 消失，还多一份写盘；落选。
- **沿用 `secrets/vkPassword` 加密码**——需要在 `facilities` 里另建 Secret，或让两个单元的密码耦合；用户明确不需要密码，数据也只是临时调试数据；落选。
- **`--maxmemory-policy allkeys-lru`**——能避免写满报错，但会静默淘汰刚塞进去的 key，调试时更难判断数据是否还在；保留默认 `noeviction`，写满时显式报错；落选。
- **CPU 也设 `limit: 100m`**——同步大批 key 时会被节流，而空闲时 Valkey 用不到多少 CPU；只保留 request；落选。
- **不做探针**——工具挂了没人发现，Service 会把流量打给未就绪的 Pod；用最轻的 PING 探针；落选。
- **用 Deployment 但配 `strategy: Recreate`**——单副本滚动更新时会短暂出现两个空实例，对调试数据无害；保持默认；落选。

## Consequences

- 多一个命名空间单元：2026-12-10 起为 2 个 Deployment（`site`、`gotenberg`）+ 1 个 StatefulSet（`stateful-valkey`，唯一带 PVC 的工作负载）+ 4 个 Service（`valkey`、`site`、`gotenberg`、`stateful-valkey-headless`）；临时 Deployment `valkey` 已移除，Service `valkey` 指向持久化实例，`stateful-valkey` 见 [note](2026-12-10-add-facilities-stateful-valkey.md)。`site` / `gotenberg` 不挂卷，站点见 [site note](2026-12-02-add-facilities-site.md)。
- `valkey.facilities.svc.cluster.local:6379` **没有认证**，任何能访问该命名空间的 Pod 都能读写；只放临时调试数据与配置，不要放凭据或用户真实数据。
- 2026-12-10 起 `valkey:6379` 指向持久化的 StatefulSet `stateful-valkey`，Pod 重建、滚动更新与节点漂移后数据仍在；删除 StatefulSet 不删 PVC。旧临时 Deployment 的数据不自动迁移，要先用 MIGRATE 复制再删旧对象，见 [stateful-valkey note](2026-12-10-add-facilities-stateful-valkey.md)。
- 消费方在别的命名空间，应用侧要用 `<Service>.<Namespace>`（如 `valkey.facilities`）或 FQDN；在 `facilities` 里可简写 `valkey:6379`。2026-12-01 起 `faary` 的 `agent-worker-activities` 用固定值 `FACILITIES_REDIS_HOST=valkey.facilities` 访问（短名经 Pod 的 `svc.cluster.local` 搜索域解析，见 [agent-worker note](2026-11-30-add-faary-agent-worker-deployments.md)）；`agent-worker:0.0.6` 起 facilities 里还存放 `dispatcher` 的 system prompt 动态配置，但地址同样只注入 activities；`facilities` 单元本身没有为此改动。
- `--maxmemory 48mb` 与容器 64Mi 上限绑定：调整内存限制时要一起调整；写满后写入返回 OOM 错误，需要 `FLUSHALL` 或改配置。
- 非 `development` 单元：agent / CI 不自动 apply，运维需要人工执行。集群里还没有 `facilities` 命名空间时，要先 `kubectl create namespace facilities`——`apply.sh` 的 server dry-run 预演不落盘，命名空间内对象会因 `namespaces "facilities" not found` 失败（真实 apply 会按渲染顺序先创建 Namespace，但预演在它之前运行）。`--list-prune` 报告 Namespace / Service / Deployment / StatefulSet / NetworkPolicy（不列 StatefulSet 控制器创建的 PVC）。

## Verification

2026-12-01 在 orbstack 集群（kubectl v1.32.3，内置 kustomize v5.5.0）做只读校验：

- `kubectl kustomize namespaces/facilities` 渲染出 Namespace、Service、Deployment 三个对象，且都带 `managed-by: facilities`；
- `kubectl apply --dry-run=client -k namespaces/facilities -n facilities` 通过：`namespace/facilities`、`service/valkey`、`deployment.apps/valkey` 均为 created (dry run)；
- `kubectl diff -k namespaces/facilities -n facilities` 与 `kubectl apply -k namespaces/facilities -n facilities --dry-run=server` 都返回 `namespaces "facilities" not found`：集群里还没有该命名空间，本变更按规则没有执行 apply；真实 `apply.sh` 在首次应用前需要先建命名空间；
- 未创建或修改任何集群对象。

## Related

- 镜像 tag：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 单元说明：[`README.md`](../../../../README.md) 的「`facilities` 单元」一节
- 应用边界：[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)
- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
