# Agent Note: 新增顶层 cluster 单元与 EKS 默认 StorageClass

Status: implemented

## Problem

`facilities` 的 `stateful-valkey` 需要 1Gi 持久卷。目标 EKS 集群（EKS Auto Mode）没有默认 StorageClass：唯一已有的 `gp2` 使用已移除的 in-tree provisioner `kubernetes.io/aws-ebs`，而 Auto Mode 只接受以 `ebs.csi.eks.amazonaws.com` 为 provisioner 的 StorageClass。不写 `storageClassName` 的 PVC 因此无法调度，报 `Failed to schedule pod, unbound pvc must define a storage class`。

把 SC 放进 `namespaces/facilities/` 并让 PVC 显式引用，能修 EKS，但会让同一份清单无法在本地 orbstack 启用：本地没有该 CSI 驱动，Pod 会停在 Pending。需要的是集群级、被所有命名空间共享的默认 StorageClass，放在任何命名空间单元之外，由人手动应用；facilities 的 PVC 继续省略 `storageClassName`，EKS 用这个默认 SC、本地用 orbstack 自带的 `local-path`。

## Decision

- 新增顶层 `cluster/` 目录：`kustomization.yaml` 只列 `default-storageclass.yaml`。它没有 `apply.sh`、不带 `managed-by` 标签、不属于任何命名空间，也不进入 `namespaces/*/apply.sh` 的批量循环与 `--list-prune`；由人手动应用：`kubectl apply -k cluster`。
- `cluster/default-storageclass.yaml`：`StorageClass ebs-gp3`，注释 `storageclass.kubernetes.io/is-default-class: "true"` 设为集群默认；`provisioner: ebs.csi.eks.amazonaws.com`（EKS Auto Mode 托管），`parameters.type: gp3`、`encrypted: "true"`，`volumeBindingMode: WaitForFirstConsumer`，`allowedTopologies` 限定 `eks.amazonaws.com/compute-type: auto` 的节点。
- `facilities/stateful-valkey` 的 `volumeClaimTemplates` 不写 `storageClassName`：EKS 由 `ebs-gp3` 供应，本地 orbstack 由 `local-path` 供应。facilities 单元里不再包含任何 StorageClass，`apply.sh` 的 allowlist 也不含该类型。

## Alternatives considered

- **把 SC 放进 `namespaces/facilities/` 并让 PVC 引用**——上一版的临时方案：EKS 能用，但集群级对象混进命名空间单元的回收边界；本地 orbstack 没有 `ebs.csi.eks.amazonaws.com`，同一份清单在本地 apply 时 `stateful-valkey` 会停在 Pending；落选。
- **直接复用已有的 `gp2` 作为默认**——它的 provisioner 是 `kubernetes.io/aws-ebs`（in-tree，现代 Kubernetes 已移除），EKS Auto Mode 不提供；PVC 会停在 Pending；落选。
- **让集群管理员手工建一个默认 SC，仓库不记录**——可行但不可复现，SC 的 provisioner 与参数会散落在集群里；落选。
- **只在文档里描述 SC、不提供 YAML**——人仍需手写参数，错误成本高；落选。
- **用 hostPath / emptyDir 绕过 SC**——不跨节点持久，违背持久化目标；落选。
- **给默认 SC 配置自管 KMS 密钥**——需要额外的集群角色权限，当前用 AWS 默认密钥即可；落选。

## Consequences

- `cluster/` 成为仓库里第一个非命名空间单元：没有 `managed-by`、没有 `apply.sh`、不参与批量循环与 `--list-prune`；仓库的命名空间单元约定不适用于它，需要单独维护。
- 默认 SC 影响 EKS 集群内所有未指定 `storageClassName` 的 PVC；目前只有 `facilities` 的 `data-stateful-valkey-0`。EKS 上要先手动 apply `cluster/` 再 apply facilities，否则 PVC 仍无法调度。
- 本地不要应用 `cluster/`：orbstack 的默认 SC 是 `local-path`，`stateful-valkey` 在本地可直接使用；若误应用，`ebs-gp3` 会成为第二个默认 SC，可能影响本地 PVC。
- `cluster/` 的对象不随任何 `apply.sh` 创建或删除；删除默认 SC 要手工 `kubectl delete storageclass ebs-gp3`。
- 上一版 `facilities` 里的 `stateful-valkey-gp3` SC（如果已经 apply）不再由仓库管理，需要手工删除；已有 PVC 的 `storageClassName` 不可变，从无 SC / 旧 SC 版本升级要先删 StatefulSet 与 `data-stateful-valkey-0` 再 apply。
- `allowedTopologies` 把使用该 SC 的 Pod 限制在 EKS Auto 节点；当前集群全部节点是 Auto。

## Verification

2026-12-10 只读校验：

- `kubectl kustomize cluster` 渲染出 `StorageClass/ebs-gp3`，带默认注解、EKS Auto Mode provisioner、gp3 与加密参数。
- `kubectl kustomize namespaces/facilities` 渲染的 StatefulSet 的 `volumeClaimTemplates` 不含 `storageClassName`；facilities 单元不再包含 StorageClass 对象。
- 未执行 apply：本机没有该 EKS 集群的 kubeconfig，且 `cluster/` 按约定由人手动应用。应用顺序：`kubectl apply -k cluster` → 删除旧 StatefulSet 与 PVC（如果之前 apply 过）→ 应用 facilities → 确认 PVC `Bound`、Pod `Running`。

## Related

- facilities 持久化 Valkey：[stateful-valkey note](../feature/2026-12-10-add-facilities-stateful-valkey.md)
- EKS Auto Mode 的 StorageClass 要求：[Create a storage class](https://docs.aws.amazon.com/eks/latest/userguide/create-storage-class.html)
- 单元说明：[`README.md`](../../../../README.md) 的「顶层 `cluster/`」一节
