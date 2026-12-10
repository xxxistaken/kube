# Agent Note: 新增 facilities 持久化 Valkey（stateful-valkey）

Status: implemented

## Problem

`facilities` 现有的 Valkey 是刻意的“用完即弃”临时通道：单副本、无持久化，Pod 重建即清空。但 2026-12-01 起它同时存放 `dispatcher` 的 system prompt 动态配置，0.0.17 起这些内容覆盖对**所有**会话（含游客）生效，0.0.11 起还有 dispatcher / guest 的 think level 覆盖，0.0.20 起 worker 子任务也读 `override:worker-*`——这些值由内部运维站点手工维护，属于线上 prompt。任何 Pod 重建、滚动更新或节点漂移都会把它们清空，需要人工重新录入，误操作会直接影响所有会话。

需要的是一个与现有 `valkey` 配置一致（同镜像、无密码、同样的内存上限与探针）、但能跨 Pod 重建保留数据的实例；同时不能改变现有临时通道的语义、Service 名和消费方。

## Decision

在 `namespaces/facilities/` 新增三个并列对象，现有 `valkey` / `site` / `gotenberg` 一律不动：

- `stateful-valkey-statefulset.yaml`：单副本 StatefulSet `stateful-valkey`，`serviceName: stateful-valkey-headless`，镜像 `valkey/valkey:9-trixie`（与临时 `valkey` 同 tag，tag 记录见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）。
  - **配置与临时 valkey 一致**：无密码、`--maxmemory 48mb`（默认 `noeviction`）、同样的 `valkey-cli -h 127.0.0.1 ping` 探针、`requests` `cpu: 100m` / `memory: 64Mi`、CPU 不设 limit。
  - **持久化**：`--dir /data`、`--appendonly yes`、`--appendfsync everysec`，并用 `--save ""` 关掉 RDB（只留 AOF）；`volumeClaimTemplates` `data` 挂到 `/data`，1Gi `ReadWriteOnce`，不写 `storageClassName`（依赖集群默认 StorageClass）。
  - **内存 limit 从 64Mi 提到 128Mi**：AOF 重写会 fork 子进程做 copy-on-write，64Mi 在接近 48mb 数据时可能被 OOMKill；其余资源参数不变。
  - **`terminationGracePeriodSeconds: 30`**：默认值显式写出，给 Valkey 收到 SIGTERM 后把 AOF 刷完的时间。
- `stateful-valkey-headless-service.yaml`：`clusterIP: None` 的 `stateful-valkey-headless`，作为 governing Service 提供稳定标识 `stateful-valkey-0.stateful-valkey-headless.facilities.svc.cluster.local`。
- `stateful-valkey-service.yaml`：ClusterIP Service `stateful-valkey:6379`，供应用按服务名连接。
- `kustomization.yaml` 列出三个新资源；`apply.sh` 的 `prune_allowlist` 增加 `apps/v1/StatefulSet`。StatefulSet 控制器创建的 PVC 不带 `managed-by` 标签，故意不进 allowlist：删除 StatefulSet 不应连带删除数据，`--list-prune` 也不该把 PVC 当回收候选。

**存储前提**：PVC 不写 `storageClassName`，依赖集群默认 StorageClass。目标 EKS 集群原来没有默认 SC（唯一的 `gp2` 用已移除的 in-tree provisioner，EKS Auto Mode 不能用），为此在顶层 [`cluster/`](../../../../cluster/default-storageclass.yaml) 单元声明默认 SC `ebs-gp3`（`ebs.csi.eks.amazonaws.com`、gp3、加密、`WaitForFirstConsumer`），由人手动 `kubectl apply -k cluster`；本地 orbstack 自带 `local-path` 默认 SC，因此同一份 facilities 清单在本地也能启用。SC 不放进 facilities：它被所有命名空间共享，且本地没有该 CSI 驱动，放进来会让本地 Pod 停在 Pending。详见 [cluster note](../architecture/2026-12-10-add-cluster-default-storageclass.md)。

**不切换任何消费方**：`facilities` 现有消费方仍指向临时实例——`faary` 的 `agent-worker-activities` 用 `FACILITIES_REDIS_HOST=valkey.facilities`，站点用 `REDIS_URL=redis://valkey:6379`。切换要连同站点的写入位置与 `faary` 的地址一起改，属于单独决策；本变更只交付新实例，两者并存。

**应用边界**：`facilities` 不是 `development` 单元，按[非 development 不自动 apply 的规则](../process/2026-11-29-no-auto-apply-non-development.md)只由人确认后执行；本变更只交付配置与只读校验，没有在集群创建任何对象。

## Alternatives considered

- **把现有 `valkey` Deployment 原地改成 StatefulSet + PVC**——Service 名和消费方都不用改，但会把“重建即清空”的临时语义悄悄换成持久化，违反现有使用者的预期；而且 Deployment 与 StatefulSet 同名切换需要先删 Deployment，属于线上操作；落选。
- **给现有 `valkey` 挂 PVC 但仍关 AOF**——卷上没有任何数据，等于没有持久化；落选。
- **把 StorageClass 放进 facilities 单元、让 PVC 显式引用**——上一版的临时方案：EKS 能用，但集群级对象混进命名空间单元的回收边界，且本地 orbstack 没有 `ebs.csi.eks.amazonaws.com`，同一份清单在本地 apply 时 `stateful-valkey` 会停在 Pending；改为顶层 `cluster/` 的默认 SC 后落选。
- **直接复用集群里已有的 `gp2`**——它的 provisioner 是 `kubernetes.io/aws-ebs`（in-tree，现代 Kubernetes 已移除，EKS Auto Mode 不提供）；PVC 会停在 Pending，Auto Mode 只接受由 `ebs.csi.eks.amazonaws.com` 供应的卷；落选。
- **用 RDB（`--save`）而不是 AOF**——RDB 只保留快照点，最近一次 save 之后的写入会丢，手工维护的 prompt 覆盖不适合这种丢失窗口；AOF `everysec` 最多丢 1 秒；落选。
- **沿用 `development` 的 512Mi 内存 limit**——这里数据上限只有 48mb，128Mi 已给 AOF 重写留出足够 headroom，也和临时实例的 64Mi 更接近；落选。
- **复用临时 `valkey` 的 Service / 选择器**——两个工作负载共用一个 Service 会互相抢流量；新实例用独立标签 `app.kubernetes.io/name: stateful-valkey` 和独立 Service 名；落选。
- **Deployment + 手工 PVC**——单 Pod 也能挂 RWO 卷，但 Deployment 没有稳定 Pod 标识，滚动更新会先起新 Pod 抢卷；StatefulSet 的稳定标识与先删后建更契合；落选。
- **本轮就把 `site` 与 `faary` 切到新实例**——会改变线上 prompt 的写入与读取位置，需要单独验证与回滚方案；本轮只交付新实例；落选。
- **无密码之外再加密码**——用户要求配置与现有 `valkey` 一致，临时实例无密码；加密码需要在 `facilities` 另建 Secret 并同步改消费方；落选。

## Consequences

- `facilities` 现在有 3 个 Deployment（`valkey`、`site`、`gotenberg`）+ 1 个 StatefulSet（`stateful-valkey`）+ 5 个 Service；唯一 PVC 是 `data-stateful-valkey-0`（1Gi），由集群默认 StorageClass 供应（EKS 是 `cluster/` 的 `ebs-gp3`，本地是 `local-path`）。
- 默认 SC 在顶层 `cluster/`，不随 `apply.sh` 创建：EKS 上要先手动 `kubectl apply -k cluster`，否则新 PVC 仍无法调度。`cluster/` 没有 `apply.sh` 与 `managed-by` 标签，`--list-prune` 不覆盖它。
- 本地 orbstack 的 `local-path` 本来就是默认 SC，本地 apply facilities 时 `stateful-valkey` 可直接启用；不要在本地应用 `cluster/`（没有该 CSI 驱动，而且会多一个默认 SC）。
- **从无 SC / 旧 SC 版本升级要重建**：`volumeClaimTemplates` 在已有 StatefulSet 上不可修改，PVC 的 `storageClassName` 也不可变；先 `kubectl -n facilities delete statefulset stateful-valkey`、再 `kubectl -n facilities delete pvc data-stateful-valkey-0`，然后重新 apply。若上一版的 `stateful-valkey-gp3` SC 已经应用，也要手工删掉。
- 数据在 Pod 重建、滚动更新、节点漂移后保留；删除 StatefulSet 不删 PVC，要清空必须手工 `kubectl -n facilities delete pvc data-stateful-valkey-0`（`apply.sh` 不删除对象，`--list-prune` 也不列 PVC）。
- 无密码，任何能访问 `facilities` 的 Pod 都能读写，与临时实例同一安全边界；能写这些键仍等于能改线上 prompt。
- 两个 Valkey 并存，端口都是 6379、Service 名不同；跨命名空间访问写 `stateful-valkey.facilities:6379`。
- **未切换消费方前没有持久化收益**：现有覆盖仍写在临时实例里，Pod 重建后仍会丢；要真正保住配置，后续需把站点的 `REDIS_URL` 与 `faary` 的 `FACILITIES_REDIS_HOST` 切到新实例（同一变更，先写入新实例再切读）。
- 内存 limit 128Mi 与 `--maxmemory 48mb` 绑定，调整时一起改；写入写满仍返回 OOM 错误（`noeviction`）。

## Verification

2026-12-10 的状态：

- 首次 apply 到 EKS（kubectl context `faary`）时 PVC 无法调度，报 `Failed to schedule pod, unbound pvc must define a storage class (PersistentVolumeClaim=facilities/data-stateful-valkey-0, StorageClass=)`——该集群没有默认 StorageClass。随后按 EKS Auto Mode 的要求在顶层 `cluster/` 声明默认 SC `ebs-gp3`，清单里的 PVC 继续不写 `storageClassName`。
- `kubectl kustomize namespaces/facilities` 渲染通过，包含 `Service/stateful-valkey`、`Service/stateful-valkey-headless`、`StatefulSet/stateful-valkey`；StatefulSet 的 `volumeClaimTemplates` 不含 `storageClassName`。`kubectl kustomize cluster` 渲染出默认 `StorageClass/ebs-gp3`。
- 本机只有未运行的 orbstack 集群，没有该 EKS 的 kubeconfig，未执行任何 apply。需要人先在 EKS 上 `kubectl apply -k cluster`，再按上面的“从无 SC / 旧 SC 版本升级要重建”删掉旧对象、重新 apply facilities；验证 `kubectl -n facilities get pvc` 为 `Bound`、Pod 为 `Running`，再写入 key、删除 `stateful-valkey-0` 确认重建后 key 仍在。

## Related

- 顶层 `cluster/` 与默认 StorageClass：[cluster note](../architecture/2026-12-10-add-cluster-default-storageclass.md)
- 临时 Valkey 与 `facilities` 单元：[facilities Valkey note](2026-12-01-add-facilities-valkey.md)
- 持久化的参考实现（本地开发）：[development Valkey note](2026-11-19-add-development-valkey.md)
- 镜像 tag：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 单元说明：[`README.md`](../../../../README.md) 的「`facilities` 单元」与「顶层 `cluster/`」两节
