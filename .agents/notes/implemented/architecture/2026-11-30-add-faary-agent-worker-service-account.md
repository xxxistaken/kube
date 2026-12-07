# Agent Note: faary/agent-worker——Temporal worker 的 Pod Identity 身份

Status: implemented

## Problem

要部署 agent-worker 的若干 Temporal worker（当前是 [五个 Deployment](../feature/2026-11-30-add-faary-agent-worker-deployments.md)（2026-12-04 起新增 `agent-worker-guest`，见 [guest note](../feature/2026-12-04-add-faary-agent-worker-guest.md)））：同一个镜像、不同 command（不同 task queue）。它们需要访问 S3 桶 `agent-backup-783037964060-us-east-1-an` 做备份读写，即 `s3:ListBucket` + 对象前缀下的 `s3:GetObject` / `s3:PutObject`。

仓库此前没有 ServiceAccount 清单，也没有 IAM 相关配置；线上集群 `production`（`us-east-1`，账号 `783037964060`，EKS Auto Mode）需要一条可复用、不与具体 Deployment 绑死的身份，避免每个 worker 各自手建 SA、或在 Pod 里塞长期 AK。

## Decision

用一个 ServiceAccount `faary/agent-worker` 作为权限边界，这批 Temporal worker 共用：

1. **身份通过 EKS Pod Identity 提供**，不是 IRSA、也不是 IAM 用户：
   - 集群是 EKS Auto Mode，Pod Identity Agent 内置，不需要单独装 add-on；
   - 关联 `a-bgiwzztxocmwvyd1n`：`namespace=faary`、`serviceAccount=agent-worker` → `arn:aws:iam::783037964060:role/AgentWorker`；
   - 角色信任 `pods.eks.amazonaws.com`，Action 为 `sts:AssumeRole` + `sts:TagSession`（后者是 Pod Identity 会话标签所必需）；
   - 权限策略：`s3:ListBucket` 作用在桶 ARN 上，`s3:GetObject` / `s3:PutObject` 作用在 `arn:aws:s3:::.../*` 上——对象级操作只给桶 ARN 会全部 `AccessDenied`；
   - SA 上**不写** `eks.amazonaws.com/role-arn` 注解（那是 IRSA 的接法），应用走默认凭据链即可。

2. **SA 与关联都留在集群侧，不进仓库的 kustomize 清单**：它和 IAM 角色、策略一样，属于“与线上环境强关联、由人维护”的资源；`apply.sh` 不创建也不删除它（脚本也不再自动 prune，见 [apply.sh 不再自动 prune](../process/2026-11-30-apply-sh-list-prune.md)）。仓库只记录它的名称、权限边界和重建方式：

   ```yaml
   apiVersion: v1
   kind: ServiceAccount
   metadata:
     name: agent-worker
     namespace: faary
   ```

   重建：`kubectl -n faary create serviceaccount agent-worker`。关联按 `namespace` + SA 名保存，重建同名 SA 后自动恢复，不需要重新执行 `aws eks create-pod-identity-association`。

3. **IAM 角色、策略、关联由控制台 / CLI 在集群外创建**，不进本仓库：kustomize 渲染不出 `podidentityassociation`，这类线上 IAM 变更按 [非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md) 只能由人执行。

4. **共用而不是按 worker 拆分**：这批 worker 权限集合相同，共用一个 SA 让 CloudTrail 的 `assumed-role/AgentWorker` 事件集中在一处；某个 worker 需要不同权限时再拆 SA + 角色。

**0.0.18 起的删除权限（2026-12-07）**：worker 0.0.18 的 guest handoff 会把 guest session 对象改名备份。`agent-backup-783037964060-us-east-1-an` 是通用桶（名字不以 `--x-s3` 结尾），`S3StorageDriver.rename` 走 `CopyObject` + `DeleteObject`，因此同一个 `AgentWorker` 角色策略还必须包含作用在 `arn:aws:s3:::.../*` 上的 `s3:DeleteObject`（桶开版本控制时，删除旧版本还需要 `s3:DeleteObjectVersion`）。这两项已于 2026-12-07 补入角色策略（用户确认）；本仓库仍不管理 IAM，后续换角色或重建时要一并保留（见 [handoff note](../feature/2026-12-07-add-faary-agent-worker-guest-handoff.md)）。

## Verification

2026-11-30：

- 在 `agent-worker` SA 的一次性 Pod（`--overrides` 指定 `serviceAccountName`）里执行 `aws s3` 命令访问该桶，读写正常（用户反馈；具体命令与输出未归档）；
- 关联由 `aws eks create-pod-identity-association` 创建并返回 `associationId=a-bgiwzztxocmwvyd1n`（`namespace=faary`、`serviceAccount=agent-worker`、`roleArn=...:role/AgentWorker`，`disableSessionTags=false`）。

## Alternatives considered

**IRSA（OIDC + `eks.amazonaws.com/role-arn` 注解）**——需要为集群创建 OIDC provider、角色信任策略绑定 issuer，多一层配置且与集群版本/issuer 耦合；Pod Identity 的关联与信任策略更直接，官方也推荐新集群用它。

**把 SA 收进 `namespaces/faary/` 的 kustomize 清单**——SA 只是关联的锚点，跟着线上身份一起由人维护更简单；放进清单会让 `apply.sh` 成为它的 owner，与本工作区“线上强关联资源只记录、不自动管理”的边界不一致（[相关决策](../process/2026-11-30-apply-sh-list-prune.md)）。

**每个 Temporal worker 一个 SA + 角色**——权限边界更细，但这批 worker 的 S3 权限完全相同，拆开只会增加关联数量与 CloudTrail 噪音；等出现按前缀/读写分离的真实需求再拆。

**把 IAM 用户的长期 AK 放进 Secret 注入**——静态密钥、需要轮换、容易随日志/错误信息泄露，且 Pod 内任何容器都能读到；Pod Identity 提供的是每 Pod 短时凭据，落选。

**直接用 IAM 用户身份**——Pod Identity（以及 IRSA）只能代入角色，用户身份没有可代入的机制；控制台中文文案曾把它叫成“用户”，实际创建的是 Role。

## Consequences

- 所有引用 `agent-worker` 的 Pod 共享同一组 S3 权限；要区分读/写或不同前缀，得拆 SA 或改用 ABAC（Pod Identity 会把 `kubernetes-service-account` 等会话标签带进角色会话）。
- 角色的信任策略目前没有 `aws:SourceAccount` / `aws:SourceArn` 条件，未收窄到本账号/本集群；补上不影响运行，属于待加固项。
- 关联对 `namespace`/`serviceAccount` 不可原地修改，改 SA 名或换命名空间必须删掉重建关联；`role-arn` 可以 update。
- SA 不在任何清单里：误删后五个 worker 的新 Pod 都会因找不到 SA 无法创建，需要人工重建同名 SA（关联仍在，重建即恢复）；`apply.sh --list-prune` 也不会报告它。
- 应用侧不能残留 `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`，否则会覆盖 Pod Identity 注入的凭据。
