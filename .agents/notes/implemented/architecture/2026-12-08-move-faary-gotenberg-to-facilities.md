# Agent Note: 把 gotenberg 从 faary 迁到 facilities

Status: implemented

## Problem

`gotenberg` 是 2026-12-07 加进 `faary` 的无状态文档渲染服务（HTML/Office → PDF），当时由 `faary` 的 `tools` 与 `website` 通过同命名空间的短名 `http://gotenberg:3000` 调用，见 [原 note](../feature/2026-12-07-add-faary-gotenberg-and-tools-email-r2.md)。

它不是面向用户或业务的接口：没有持久化、没有 Secret、不注册任何对外入口，只是把文档渲染成 PDF 的进程内工具。放在业务主命名空间 `faary` 里会带来两个问题：

- **归属错位**：`faary` 是业务单元（品牌名），`apply.sh` 会要求人工确认后才应用；把调试/渲染类基础设施放进去，会让「这个命名空间里到底有哪些是业务负载」变得不清楚。
- **清单与回收列表混杂**：`faary` 的 `--list-prune` 与人工 review 都要额外分辨哪些对象不是业务对象；`facilities` 本来就是开发期工具单元（Valkey、site），渲染器放这里与它的定位一致。

用户要求把 `gotenberg` 移到 `facilities` 命名空间。本次只做位置迁移，不改镜像 tag、不改渲染参数、不动 `tools` / `website` 的其它配置。

## Decision

1. **清单整体搬到 `facilities`**：`namespaces/faary/gotenberg.yaml` 删除，内容移到 `namespaces/facilities/gotenberg.yaml`（Deployment + ClusterIP Service `gotenberg:3000`，镜像 `gotenberg/gotenberg`，tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)），标签从 `app.kubernetes.io/part-of: faary` 改为 `facilities`；`faary/kustomization.yaml` 去掉该条目，`facilities/kustomization.yaml` 加入。
2. **调用方改跨命名空间地址**：`faary` 的 `tools.yaml` 与 `website.yaml` 的 `GOTENBERG_URL` 从 `http://gotenberg:3000` 改为 `http://gotenberg.facilities:3000`。写法与既有的 `FACILITIES_REDIS_HOST=valkey.facilities` 一致：`<Service>.<Namespace>` 靠 Pod 的 `svc.cluster.local` 搜索域补全成 `gotenberg.facilities.svc.cluster.local`。
3. **入站收紧到只允许 `faary`**：新增 `namespaces/facilities/gotenberg-networkpolicy.yaml`，选中 `app.kubernetes.io/name: gotenberg` 的 Pod，Ingress 只放行 `kubernetes.io/metadata.name: faary` 命名空间的 TCP 3000；不放行 `cloudflare`（不对外暴露），也不放行 `facilities` 内其它 Pod（当前没有同单元调用方）。与 `site-networkpolicy.yaml` 一样，只有在 VPC CNI 开启 network policy 后才生效；未开启时策略被忽略。
4. **迁移顺序由人执行**（`facilities` 不是 `development` 单元，按应用边界不自动 apply）：
   1. `./namespaces/facilities/apply.sh`：先在 `facilities` 建出 `gotenberg` 与 NetworkPolicy，此时 `faary` 的调用方仍指向旧的同命名空间服务，线上不受影响；
   2. `./namespaces/faary/apply.sh`：切换 `GOTENBERG_URL`，`tools` / `website` 的 Pod 滚动重建后开始走跨命名空间地址；
   3. 验证一次 PDF 渲染（`tools` 的邮件附件 / `website` 的资产渲染链路）；
   4. `./namespaces/faary/apply.sh --list-prune` 会列出 `faary` 里已不在清单中的 `gotenberg` Deployment 与 Service（`apply.sh` 只列出、不删除），确认新链路可用后手工 `kubectl -n faary delete deploy/gotenberg svc/gotenberg`。

迁移期间新旧两个 `gotenberg` 会短暂并存：它们在不同命名空间，Service 名相同但不冲突，各 1 副本。旧对象要等 `faary` 的 `tools` / `website` 滚动完成、渲染验证通过后再删——提前删会让尚未重建的旧 Pod（仍指向 `gotenberg:3000`）渲染失败；删除前旧对象继续占资源（`requests` 512Mi / `limits` 1Gi）。

## Testing

只读校验（本地 OrbStack 集群，未 apply）：

- `kubectl kustomize namespaces/facilities`：正常渲染 `gotenberg` Deployment、Service、`gotenberg-allow-faary` NetworkPolicy；
- `kubectl kustomize namespaces/faary`：不再输出 `gotenberg` 对象，`tools` / `website` 的 `GOTENBERG_URL` 为 `http://gotenberg.facilities:3000`；
- `./namespaces/facilities/apply.sh --dry-run`：server dry-run 显示 `service/gotenberg created`、`deployment.apps/gotenberg created`、`networkpolicy.networking.k8s.io/gotenberg-allow-faary created`；
- `./namespaces/faary/apply.sh --dry-run`：server dry-run 通过，`GOTENBERG_URL` 为新地址。

生产集群的 `kubectl diff -k` 与真正的 apply 仍由人用正确 context 执行；本次只交付配置。

## Alternatives considered

- **继续留在 `faary`**：放弃。归属与业务命名空间不符，且 `faary` 是线上业务单元，渲染器出问题时会把调试类变更混进业务 apply 的 review；`facilities` 已承载 Valkey 与 site，是这类无状态工具的既有归属。
- **把 `gotenberg` 放进 `development`**：放弃。`development` 是本地开发环境的共享依赖单元，生产集群不部署它；`faary` 线上的 `tools` / `website` 会失联。
- **在 `faary` 里保留一个 `ExternalName` Service 名为 `gotenberg`，指向 `gotenberg.facilities`**：放弃。只是为了少改两个环境变量，却多一个需要维护的对象；跨命名空间直接写 `<svc>.<ns>` 与 `valkey.facilities` 的既有约定一致，review 时也更容易看出依赖方向。
- **给每个调用方加 sidecar**：已在原 note 否决（两份 Chromium/LibreOffice 内存开销、与业务容器生命周期耦合），不重复讨论。
- **不加 NetworkPolicy，沿用「没有策略即全放行」**：放弃。`facilities` 里没有业务 Pod 需要访问渲染器，补一条只放行 `faary` 的策略，既写明依赖方向，也避免 NetworkPolicy 开启后才发现漏配。

## Consequences

- **好处**：`faary` 回到纯业务负载，`facilities` 的工具集合（Valkey、site、gotenberg）归属一致；渲染器可以单独调资源、单独重启，不影响业务 Deployment 的清单 review。
- **代价**：新增一条跨命名空间依赖（`gotenberg.facilities:3000`），地址只写在 `faary` 的 `tools.yaml` 与 `website.yaml` 两处，改命名空间要同步改；`facilities` 的 `apply.sh` 从此也决定渲染器能否上线，故障排查要多看一个单元。
- **迁移窗口**：必须按上述顺序操作；先切 `faary` 而不先建 `facilities`，或提前删旧对象，都会让 PDF 渲染短暂失败（`tools` / `website` 拿到连接错误）。`apply.sh` 不删除对象，旧 `gotenberg` 不会自动消失，需要人工 `--list-prune` 后清理。
- **回滚**：把清单移回 `faary`、`GOTENBERG_URL` 改回 `http://gotenberg:3000`，重新 `./namespaces/faary/apply.sh`；`facilities` 里的对象可保留（不影响）或在其 `--list-prune` 后删除。
- **回滚的代价**：迁移完成后如果又搬回 `faary`，`facilities` 的 NetworkPolicy 与 `--list-prune` 需要一起改回，且要再走一次人工确认；因此这次迁移只在「渲染器属于工具单元」这个定位成立时才有意义。

## Related

- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
