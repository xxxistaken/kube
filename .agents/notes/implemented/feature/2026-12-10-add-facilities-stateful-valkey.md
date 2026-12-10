# Agent Note: 新增 facilities 持久化 Valkey（stateful-valkey）

Status: implemented

## Problem

`facilities` 现有的 Valkey 是刻意的“用完即弃”临时通道：单副本 Deployment、无持久化，Pod 重建即清空。但 2026-12-01 起它同时存放 `dispatcher` 的 system prompt 动态配置，0.0.17 起这些内容覆盖对**所有**会话（含游客）生效，0.0.11 起还有 dispatcher / guest 的 think level 覆盖，0.0.20 起 worker 子任务也读 `override:worker-*`——这些值由内部运维站点手工维护，属于线上 prompt。任何 Pod 重建、滚动更新或节点漂移都会把它们清空，需要人工重新录入，误操作会直接影响所有会话。

需要的是把 facilities 的 Valkey 换成能跨 Pod 重建保留数据的实例，同时让现有消费方继续用同一个服务名（`valkey:6379`），不需要改 `FACILITIES_REDIS_HOST` 或站点的 `REDIS_URL`。

## Decision

把 facilities 的 Valkey 从临时 Deployment 换成持久化 StatefulSet，对外服务名保持不变：

- **删除** `valkey-deployment.yaml`（无持久化的 Deployment `valkey`）与 `stateful-valkey-service.yaml`（不再需要额外的 ClusterIP Service）。
- `stateful-valkey-statefulset.yaml`：单副本 StatefulSet `stateful-valkey`，`serviceName: stateful-valkey-headless`，镜像 `valkey/valkey:9-trixie`（与 `development` 同 tag，tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）。
  - **配置**：无密码、`--maxmemory 48mb`（默认 `noeviction`）、同样的 `valkey-cli -h 127.0.0.1 ping` 探针、`requests` `cpu: 100m` / `memory: 64Mi`、CPU 不设 limit；`limits` `memory: 128Mi`（AOF 重写 fork 子进程做 copy-on-write，需要 headroom）。
  - **持久化**：`--dir /data`、`--appendonly yes`、`--appendfsync everysec`，并用 `--save ""` 关掉 RDB（只留 AOF）；`volumeClaimTemplates` `data` 挂到 `/data`，1Gi `ReadWriteOnce`，不写 `storageClassName`（依赖集群默认 StorageClass）。
  - **`terminationGracePeriodSeconds: 30`**：默认值显式写出，给 Valkey 收到 SIGTERM 后把 AOF 刷完的时间。
- `stateful-valkey-headless-service.yaml`：`clusterIP: None` 的 `stateful-valkey-headless`，作为 governing Service 提供稳定标识 `stateful-valkey-0.stateful-valkey-headless.facilities.svc.cluster.local`。
- `valkey-service.yaml`：保留名字 `valkey`、端口 6379，只把 selector 从 `app.kubernetes.io/name: valkey` 改为 `app.kubernetes.io/name: stateful-valkey`，指向新的 StatefulSet Pod。
- `kustomization.yaml` 移除旧的 Deployment 与 `stateful-valkey-service.yaml`；`apply.sh` 的 `prune_allowlist` 保持 `Namespace` / `Service` / `Deployment` / `StatefulSet` / `NetworkPolicy`（旧的 Deployment 与 Service 会出现在 `--list-prune` 的候选里，供人确认后删除）。

**消费方不变**：`faary` 的 `agent-worker-activities` 仍用 `FACILITIES_REDIS_HOST=valkey.facilities`，站点仍用 `REDIS_URL=redis://valkey:6379`；它们自动落到持久化实例，不需要改任何环境变量。

**存储前提**：PVC 不写 `storageClassName`，依赖集群默认 StorageClass。EKS 集群原来没有默认 SC（唯一的 `gp2` 用已移除的 in-tree provisioner，EKS Auto Mode 不能用），为此在顶层 [`cluster/`](../../../../cluster/default-storageclass.yaml) 单元声明默认 SC `ebs-gp3`（`ebs.csi.eks.amazonaws.com`、gp3、加密、`WaitForFirstConsumer`），由人手动 `kubectl apply -k cluster`；本地 orbstack 自带 `local-path` 默认 SC，因此同一份 facilities 清单在本地也能启用。SC 不放进 facilities：它被所有命名空间共享，且本地没有该 CSI 驱动。详见 [cluster note](../architecture/2026-12-10-add-cluster-default-storageclass.md)。

**旧数据不自动迁移**：原 Deployment 的数据只在内存里，删除前必须先复制到新实例。推荐顺序：先 apply 新清单（`apply.sh` 不删除旧对象，旧 Pod 继续运行，Service 已指向新 Pod）→ 等 `stateful-valkey-0` Ready → 从旧 Pod 用 `MIGRATE` 把 key 搬到 `stateful-valkey-0.stateful-valkey-headless:6379` → 用 `apply.sh --list-prune` 找到旧的 `deployment.apps/valkey` 与 `service/stateful-valkey`，人确认后删除。若旧实例已经被删除或数据不重要，可跳过复制。

**应用边界**：`facilities` 不是 `development` 单元，按[非 development 不自动 apply 的规则](../process/2026-11-29-no-auto-apply-non-development.md)只由人确认后执行；本变更只交付配置与只读校验，没有在集群创建任何对象。

## Alternatives considered

- **保留临时 Deployment，再加一个持久化实例与独立 Service**（上一版方案）——两个实例并存，消费方要切换地址，`valkey` 的数据仍会丢；用户要求把现有入口直接切到持久化实例；落选。
- **把 StatefulSet 命名为 `valkey`、与旧 Deployment 同名**——Service selector 不用改，但同名 Deployment/StatefulSet 需要先删后建，过渡期无法同时跑新旧实例做数据迁移；保留 `stateful-valkey` 名字、只改 Service selector 更平滑；落选。
- **继续无持久化**——与目标相反，重建即丢 prompt 覆盖；落选。
- **把 StorageClass 放进 facilities 单元、让 PVC 显式引用**——上一版的临时方案：EKS 能用，但集群级对象混进命名空间单元的回收边界，且本地 orbstack 没有 `ebs.csi.eks.amazonaws.com`，同一份清单在本地 apply 时 `stateful-valkey` 会停在 Pending；改为顶层 `cluster/` 的默认 SC 后落选。
- **直接复用集群里已有的 `gp2`**——它的 provisioner 是 `kubernetes.io/aws-ebs`（in-tree，现代 Kubernetes 已移除，EKS Auto Mode 不提供）；PVC 会停在 Pending，Auto Mode 只接受由 `ebs.csi.eks.amazonaws.com` 供应的卷；落选。
- **用 RDB（`--save`）而不是 AOF**——RDB 只保留快照点，最近一次 save 之后的写入会丢，手工维护的 prompt 覆盖不适合这种丢失窗口；AOF `everysec` 最多丢 1 秒；落选。
- **沿用 `development` 的 512Mi 内存 limit**——这里数据上限只有 48mb，128Mi 已给 AOF 重写留出足够 headroom；落选。
- **Deployment + 手工 PVC**——单 Pod 也能挂 RWO 卷，但 Deployment 没有稳定 Pod 标识，滚动更新会先起新 Pod 抢卷；StatefulSet 的稳定标识与先删后建更契合；落选。
- **无密码之外再加密码**——现有消费方与临时实例都无密码，加密码需要在 `facilities` 另建 Secret 并同步改消费方；落选。

## Consequences

- `facilities` 现在有 2 个 Deployment（`site`、`gotenberg`）+ 1 个 StatefulSet（`stateful-valkey`）+ 4 个 Service（`valkey`、`site`、`gotenberg`、`stateful-valkey-headless`）；唯一 PVC 是 `data-stateful-valkey-0`（1Gi），由集群默认 StorageClass 供应（EKS 是 `cluster/` 的 `ebs-gp3`，本地是 `local-path`）。
- `valkey:6379` 现在指向持久化 StatefulSet，`faary` 与 `site` 不需要改配置；`stateful-valkey` 这个 Service 名不再存在，跨命名空间访问用 `valkey.facilities:6379`。
- 默认 SC 在顶层 `cluster/`，不随 `apply.sh` 创建：EKS 上要先手动 `kubectl apply -k cluster`，否则新 PVC 仍无法调度。`cluster/` 没有 `apply.sh` 与 `managed-by` 标签，`--list-prune` 不覆盖它。
- 本地 orbstack 的 `local-path` 本来就是默认 SC，本地 apply facilities 时 `stateful-valkey` 可直接启用；不要在本地应用 `cluster/`（没有该 CSI 驱动，而且会多一个默认 SC）。
- 旧 Deployment 与旧 Service `stateful-valkey` 不在清单里，但集群里仍存在；`apply.sh` 不删除对象，需要用 `--list-prune` 找到后手工删除。旧 Pod 的数据不会自动迁移，删除前先按上面的顺序复制。
- **从无 SC / 旧 SC 的 `stateful-valkey` 版本升级要重建**：`volumeClaimTemplates` 在已有 StatefulSet 上不可修改，PVC 的 `storageClassName` 也不可变；若已有旧的 `stateful-valkey` StatefulSet/PVC（例如之前加了 `stateful-valkey-gp3` 的版本），先删 StatefulSet 与 `data-stateful-valkey-0` 再应用本版本，之后按上面的顺序迁移旧 Deployment 数据。若 `stateful-valkey-gp3` SC 已经应用，也要手工删掉。
- 数据在 Pod 重建、滚动更新、节点漂移后保留；删除 StatefulSet 不删 PVC，要清空必须手工 `kubectl -n facilities delete pvc data-stateful-valkey-0`（`apply.sh` 不删除对象，`--list-prune` 也不列 PVC）。
- 无密码，任何能访问 `facilities` 的 Pod 都能读写；能写这些键仍等于能改线上 prompt。
- 内存 limit 128Mi 与 `--maxmemory 48mb` 绑定，调整时一起改；写入写满仍返回 OOM 错误（`noeviction`）。

## Verification

2026-12-10 的状态：

- `kubectl kustomize namespaces/facilities` 渲染通过，包含 `Service/valkey`（selector `app.kubernetes.io/name: stateful-valkey`）、`Service/stateful-valkey-headless`、`StatefulSet/stateful-valkey`；不再渲染 `Deployment/valkey` 与 `Service/stateful-valkey`。`kubectl kustomize cluster` 渲染出默认 `StorageClass/ebs-gp3`。
- 本机只有未运行的 orbstack 集群，没有该 EKS 的 kubeconfig，未执行任何 apply。需要人在 EKS 上先 `kubectl apply -k cluster`（如果还没应用），处理可能存在的旧 `stateful-valkey` StatefulSet/PVC，然后应用 facilities；迁移数据与清理旧对象按 Decision 里的顺序做。
- 要验证持久化：写入一个 key、`kubectl -n facilities delete pod stateful-valkey-0`，确认重建后 key 仍在；`kubectl -n facilities get pvc data-stateful-valkey-0` 应为 `Bound`。

## Related

- 顶层 `cluster/` 与默认 StorageClass：[cluster note](../architecture/2026-12-10-add-cluster-default-storageclass.md)
- 原 facilities 单元与临时 Valkey（已部分取代）：[facilities Valkey note](2026-12-01-add-facilities-valkey.md)
- 持久化的参考实现（本地开发）：[development Valkey note](2026-11-19-add-development-valkey.md)
- 镜像 tag：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 单元说明：[`README.md`](../../../../README.md) 的「`facilities` 单元」与「顶层 `cluster/`」两节
