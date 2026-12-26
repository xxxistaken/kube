# Agent Note: 本地开发镜像去 root：migration 镜像加 USER，业务 Pod 加 runAsNonRoot

Status: implemented

## Problem

两个 migration 镜像都由 `migrate/migrate:v4.20.1` 构建，Dockerfile 里没有 `USER`，容器默认以 uid 0 运行。它们只在 init 容器里执行一次 `migrate up`，平时不显眼，但仍拥有 root 身份；业务 Pod 的 `runAsNonRoot: true` 护栏如果缺失，镜像被换回 root 构建也不会有人察觉。

本地开发仓库对应的 Kubernetes 工作负载中，`facilities` 的 `site` 与 `faary` 的 `gateway-site` 早已设置 Pod 级 `runAsNonRoot: true`；但 `faary` 的七个 `agent-worker` Deployment 与 `agent-assets` 只有 `seccompProfile: RuntimeDefault` 以及容器级 `allowPrivilegeEscalation: false` / `capabilities.drop: [ALL]`，没有 Pod 级 `runAsNonRoot`。同时需要核对有没有遗漏的本地开发 Pod，避免只改了部分。

## Decision

1. **两个 migration 镜像都加 `USER 65532:65532`**：`xxx.agent/migration.dockerfile` 与 `xxx.agent-assets/migration.dockerfile` 在 `COPY ./migrations /migrations` 之后加 `USER 65532:65532` 再 `ENTRYPOINT`。使用数值 UID/GID，不执行 `useradd`；`migrate/migrate` 的 Alpine 里没有 65532 这个名字，但 Linux 权限判断只用数值，`/migrations` 是 `drwxr-xr-x`、`migrate` 可执行，迁移只需要读文件与连数据库，不需要写 `/migrations` 或解析用户名。65532 与项目内其他 distroless `:nonroot` 镜像的约定一致。
2. **给 `agent-worker` 七个 Deployment 与 `agent-assets` 加 Pod 级 `runAsNonRoot: true`**：`agent-worker-activities` / `dispatcher` / `guest` / `worker` / `crontab-dispatcher` / `video-analyse` / `agent-bridge` 与 `agent-assets` 的 Pod 模板 `securityContext` 都加在 `seccompProfile` 之前。Pod 级配置同时覆盖主容器与 activities / agent-assets 的 `migrate` init 容器，不需要在每个容器重复。
3. **`facilities/site` 与 `gateway-site` 已有 Pod 级 `runAsNonRoot: true`**（`gateway-site.yaml` 与 `site-deployment.yaml` 的注释都说明是第二层护栏），本次不再改动。`cloudflare` 的 `cloudflared` 也早已有，但它不是本地开发镜像。
4. **范围核对**：本地开发的四个业务镜像仓库（agent-worker / agent-assets / facilities-site / gateway-site）对应的 Pod 共 10 个 Deployment：`agent-worker` 七个、`agent-assets`、`facilities/site`、`gateway-site`；另外还有两个 migration init 镜像（`agent-worker-migration` / `agent-assets-migration`）。本次后这 10 个 Deployment 都有 Pod 级 `runAsNonRoot: true`，init 容器一并覆盖。没有其他本地开发仓库对应的 Kubernetes Pod；`xxx.agent-assets-worker` 是 Cloudflare Worker，不是 Pod；`docker-build` 产出的 account / message / tools 等镜像的 Pod 不在这次四个开发仓库范围内，本次未加 `runAsNonRoot`，其镜像也另属独立的构建来源。
5. **镜像 tag 已同步**：两个 migration Dockerfile 改动后，`migration-0.0.12`（`xxx.agent`）与 `migration-0.0.7`（`xxx.agent-assets`）已构建并推送到 ECR；清单的 init 镜像 pin 与 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 当前版本/更新历史已更新到 `agent-worker-migration:0.0.12` / `agent-assets-migration:0.0.7`。旧 `0.0.11` / `0.0.6` 是 root 镜像，不再被引用；迁移文件与 schema 没有变化，只改变运行身份。
6. **文档同步**：README 的 agent-assets / worker / gateway-site 小节与 `PROJECT_STRUCTURE.md` 的 faary 行补充 nonroot 护栏；`IMAGE_TAG_HISTORY.md` 记录两个 migration 新 tag；本 note 记录决策与核对范围。

## Alternatives considered

**只在 Kubernetes 里给 init 容器写 `runAsUser: 65532`，不改 Dockerfile。** 否决：镜像本身仍是 root，离开这个集群（本地 `docker run`、其他环境或后续复用的 Pod）仍以 root 运行；集群清单掩盖了镜像的缺陷。镜像 `USER` 才是身份来源，`runAsNonRoot` 只是护栏。
**使用 `USER nonroot` 或 `USER nobody`。** 否决：`migrate/migrate` 里没有 `nonroot` 用户，Docker 按名字解析会直接报找不到用户；`nobody` 虽是 65534，但与项目其他镜像的 65532 约定不一致，也没有必要引入名字依赖。数值 UID 不依赖 `/etc/passwd`，最稳定。
**在 Pod 级同时写 `runAsUser: 65532` / `runAsGroup: 65532`。** 否决：主镜像已经是 distroless nonroot（65532），migration 镜像加上 `USER` 后也是同一数值；再在 Pod 里硬编码会覆盖镜像自身的身份声明，后续若某个镜像有意用别的非 root UID 反而会被静默改掉。`runAsNonRoot` 足够；需要固定 GID 时由镜像 `USER uid:gid` 表达。
**一次给 `faary` 所有 Deployment 都加 `runAsNonRoot`。** 否决：本轮范围是本地开发仓库对应的 Pod；account / message / tools / shortlink / media / catalog / website 的镜像来源与 USER 配置未纳入审计，贸然加护栏可能让它们下次发布时因镜像仍是 root 而失败，应另开变更逐个核对。
**先只改 Dockerfile，等新 migration 镜像发布后再加 Pod 护栏。** 否决：用户要求同轮交付两层防护；在 note 与 README 明确记录「旧 tag 在重建前会导致 init 启动失败」的发布前置，比留下一个可以静默回退到 root 的窗口更安全。

## Consequences

- 两个 migration 镜像从此固定以 `uid=65532 gid=65532` 运行；`migrate` 功能不变（已验证 `migrate -version` 与读取 `/migrations` 正常），但任何未来往 `/migrations` 写文件的迁移逻辑都会失败，需要显式改目录权限或挂载可写卷。
- `agent-worker` 七个 Deployment 与 `agent-assets` 的 Pod 级 `runAsNonRoot: true` 覆盖主容器与 migrate init；未来如果误把某个镜像换成无 `USER` 或 root `USER` 的构建，Pod 会快速失败而不是静默以 root 运行。
- **上线顺序**：两个 migration 新 tag 已构建并推送，清单 pin 与 `IMAGE_TAG_HISTORY.md` 已更新；apply 时 kubelet 会检查迁移镜像的数值 `User=65532:65532`。旧 tag 已不再被清单引用，不要回退到仍是 root 的旧 tag，否则 `runAsNonRoot` 会拦住 init 容器。
- 本地开发 Pod 的覆盖清单：`agent-worker` 七个、`agent-assets`、`facilities/site`、`gateway-site`；其他业务 Pod 的 `runAsNonRoot` 状态不变（仍未设置），不在本次范围。
- 未执行任何集群 apply，未创建或修改集群对象；两个 migration 新 tag 已由用户构建并推送。

## Testing

- 在本机用修改后的两个 Dockerfile 各构建一个测试镜像（`agent-worker-migration:unroot-test`、`agent-assets-migration:unroot-test`，未推送）：`docker image inspect` 均显示 `User=65532:65532`；以默认身份运行 `id` 得 `uid=65532 gid=65532`，`/usr/local/bin/migrate -version` 输出 `4.20.1`，`ls /migrations` 可读。
- `kubectl kustomize namespaces/faary` 渲染成功：9 个 Pod 模板出现 `runAsNonRoot: true`（七个 agent-worker、agent-assets、gateway-site），activities 与 agent-assets 的 init 容器位于同一 Pod securityContext 下；`kubectl kustomize namespaces/facilities` 中 `site` 仍为 1 处 `runAsNonRoot: true`。
- `kubectl kustomize namespaces/faary` 渲染出的迁移镜像为 `agent-worker-migration:0.0.12` 与 `agent-assets-migration:0.0.7`，`kubectl apply --dry-run=client` 通过；`IMAGE_TAG_HISTORY.md` 当前版本行、更新历史与清单一致，`git diff --check` 通过。
- 未对集群执行 diff / apply，未创建或修改集群对象；新 tag 的镜像内容（`User=65532:65532`）由上述本地测试验证，ECR 推送由用户完成。

## Related

- [agent-worker 七个 Deployment 初装 note](../feature/2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-assets 初装 note](../feature/2026-12-08-add-faary-agent-assets.md)
- [facilities site 初装 note](../feature/2026-12-02-add-facilities-site.md)
- [gateway-site 迁到 EKS note](../feature/2026-12-11-move-faary-gateway-to-eks.md)
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)、[`namespaces/faary/agent-worker-activities-deployment.yaml`](../../../../namespaces/faary/agent-worker-activities-deployment.yaml)
- [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
