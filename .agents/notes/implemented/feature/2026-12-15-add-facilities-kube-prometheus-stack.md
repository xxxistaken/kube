# Agent Note: 在 facilities 单元添加 kube-prometheus-stack（Helm）

Status: implemented

## Problem

`facilities` 目前只有持久化 Valkey、运维站点 `site` 与文档渲染 `gotenberg`，集群里没有任何指标、仪表盘与告警组件。需要在 `facilities` 命名空间部署一套集群监控栈，收集节点、容器、Kubernetes 对象与控制面指标，并能从集群内（本机 `kubectl port-forward`）查看 Prometheus / Grafana / Alertmanager。

监控栈由大量 CRD、ClusterRole、Operator、StatefulSet、DaemonSet 与默认规则组成；用 kustomize 手写这些清单维护成本高，上游已提供 Helm chart `https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack`。仓库已有 Temporal 采用“values 入库 + Helm 管理、不进 kustomize/`apply.sh`”的先例。

## Decision

- 在 `namespaces/facilities/` 新增 `kube-prometheus-stack-values.yaml`，按仓库约定**不进入** `kustomization.yaml` 的 resources，也不加 `managed-by` 标签；Helm release 不归 `apply.sh` 创建或回收。
- 固定 chart 版本 `96.2.2`（appVersion `v0.95.2`，Prometheus Operator），release 名固定为 `kube-prometheus-stack`，安装在 `facilities` 命名空间。安装/升级命令写在 values 文件头；按「非 `development` 不自动 apply」的规则，**只由人确认后执行**，本变更不安装、不 apply。
- `crds.enabled: true`：CRD 由 Helm install 创建（cluster 级对象，不经 kustomize/`apply.sh`）；note/values 提醒 `helm upgrade` 不会升级 `crds/` 里的 CRD。
- 面向 EKS 托管控制面（不存在可抓取的 etcd / controller-manager / scheduler / kube-proxy endpoint），关闭这四个组件的 ServiceMonitor 与对应的默认规则，避免空目标和永远不会恢复的告警；保留 apiserver、kubelet/cAdvisor、CoreDNS、node-exporter、kube-state-metrics。
- 资源与持久化：Prometheus 单副本、`requests` `250m`/`512Mi`、`limits` `memory: 2Gi`，7d / 8GiB 保留期，10Gi PVC；Alertmanager 单副本、72h retention、`requests` `50m`/`64Mi`、`limits` `256Mi`，1Gi PVC；Grafana 单副本（`type: sts` 持久化 2Gi PVC）、`requests` `100m`/`128Mi`、`limits` `512Mi`；operator / kube-state-metrics / node-exporter 也配置了 requests 与内存 limits。所有 PVC 不写 `storageClassName`，依赖顶层 `cluster/` 的默认 StorageClass（本地 orbstack 用自带的 `local-path`）。
- Grafana 的登录鉴权交给 Cloudflare Access：values 的 `grafana.env` 开启匿名访问（`GF_AUTH_ANONYMOUS_ENABLED: true`、`GF_AUTH_ANONYMOUS_ORG_ROLE: Admin`）并关闭登录表单（`GF_AUTH_DISABLE_LOGIN_FORM: true`），用户只需通过 Cloudflare Access 登录。**不关闭 Basic Auth**：chart 的 dashboard / datasource sidecar 用 admin Secret `kube-prometheus-stack-grafana` 的 basic auth 调 reload API，关闭会让配置热更新失败；页面上不会出现登录框。values 不写明文密码。需要只读时把匿名角色改为 Viewer。
- 不启用 Ingress / 对外暴露：Prometheus、Grafana、Alertmanager 都是 ClusterIP Service；需要时由人用 `kubectl -n facilities port-forward` 访问，将来通过 Cloudflare Tunnel 暴露需另立变更。默认 Alertmanager 配置仍是 `null` receiver（只保留 UI / silence，不发外部通知）。
- 本地 OrbStack 的 kubelet `/metrics/cadvisor` 只返回 `machine_*`（没有 `container_*`），而 `/metrics/resource` 提供 `container_cpu_usage_seconds_total` 与 `container_memory_working_set_bytes`；新增 `kube-prometheus-stack-values.orbstack.yaml` 作为仅本地使用的叠加 values：启用 `kubelet.serviceMonitor.resource: true`、`resourcePath: /metrics/resource`，并用 `resourceMetricRelabelings` 给这些系列补上 stock 仪表盘与 recording rules 需要的 `metrics_path=/metrics/cadvisor` 与 `image=unknown` 两个标签。EKS 不叠加这个文件，避免与 cAdvisor 的指标重复。
- 同步更新 `README.md` 的 `facilities` 单元、`PROJECT_STRUCTURE.md` 与 `IMAGE_TAG_HISTORY.md`（chart pin 的唯一记录处），并新增本 note。

## Alternatives considered

- **用 kustomize 手写 Operator / CRD / 规则清单**——上游已维护完整 chart，手写会持续漂移，升级成本高；落选。
- **把 Helm 渲染结果提交成静态 YAML**——失去 chart 的参数化与升级入口，CRD 与 webhook 证书等细节容易漏；落选。
- **放在 `development` 单元**——该单元只用于本地开发环境且不部署线上，监控需要覆盖线上 EKS 集群；`facilities` 正是开发期工具单元；落选。
- **保留默认的控制面抓取**——EKS 不运行这些静态 Pod / 组件端点，只会产生空 target 与误报；落选。
- **不配置持久化（emptyDir）**——Prometheus 指标与 Grafana 数据在 Pod 重建后全部丢失，调试价值低；写入 PVC 依赖已有默认 StorageClass，收益明显；落选。
- **把 Grafana 密码写进 values 或引用另一个命名空间的 Secret**——明文入库或跨单元耦合都不合适；改用 Cloudflare Access 单层登录、Grafana 匿名管理员；落选。
- **保留 Grafana 登录表单与 Cloudflare Access 双层登录**——同一个内部运维页面要维护两套账号，且 Grafana 密码需要人工分发/轮换；用户明确要求由 Cloudflare 统一登录；落选。
- **安装时就配置外部告警通知（SMTP / webhook）**——接收方与凭据未确定，先保留 `null` receiver 与 UI，后续按需补；落选。
- **在 OrbStack 上用 metrics-server 满足实际占用查看**——只能补 `kubectl top` / Metrics API，Grafana 的 Prometheus 仪表盘仍然没有 `container_*` 序列；落选。改为叠加 OrbStack values 抓 kubelet 的 `/metrics/resource`。
- **改写 stock 仪表盘查询去匹配 `/metrics/resource`**——仪表盘由 Helm chart 管理，升级会被覆盖，且 recording rules 还有大量 `metrics_path="/metrics/cadvisor"` 过滤；落选。

## Consequences

- `facilities` 多出一个 Helm 管理的监控栈：Operator、Prometheus、Alertmanager、Grafana、kube-state-metrics、node-exporter，以及 Helm 管理的 CRD 与集群级 RBAC / webhook 对象。`kustomize` 渲染与 `apply.sh --list-prune` 都看不到它们（没有 `managed-by: facilities` 标签）；删除/升级走 Helm，不能用 `apply.sh`。
- 首次安装前必须先有 `facilities` 命名空间（`./namespaces/facilities/apply.sh` 或 `kubectl create namespace facilities`）与默认 StorageClass（`kubectl apply -k cluster`），否则 PVC 无法调度。
- 额外占用集群资源与 EBS 卷：Prometheus 10Gi、Alertmanager 1Gi、Grafana 2Gi；节点上每个节点多一个 node-exporter Pod。当前单副本，Prometheus / Alertmanager / Grafana Pod 重建期间监控或 UI 短暂不可用。
- CRD 是集群级对象，Helm 只装不升级；升级 chart 时需按上游流程手动更新 CRD，删除 release 也需确认 CRD 是否保留（可能影响其他使用这些 CRD 的组件）。
- Grafana 页面对用户不再有登录墙：任何能访问 Grafana Service 的入口都等同于管理员（匿名角色 Admin）。Service 仍是 ClusterIP、无 Ingress，必须确保只有 Cloudflare Tunnel + Access 能到达，且 Access policy 覆盖所有 Grafana 路径。Basic Auth 仍由 chart 的 sidecar 内部使用（admin Secret 在集群里），因此不要把 Service/端口暴露到集群外。
- 本地 OrbStack 叠加 `kube-prometheus-stack-values.orbstack.yaml` 后，Pod 仪表盘的 CPU Usage（经 recording rules）和 Memory Usage (WSS) 可以显示实际值；但 `/metrics/resource` 没有 cAdvisor 的 cfs/network/fs 序列，CPU Throttling、网络与磁盘 I/O 面板在 OrbStack 上仍会是 No data。`image=unknown` 是为兼容 stock 查询的占位标签，不代表真实镜像。
- 按非 `development` 应用边界，变更只交付 values 与文档，未在自动流程中安装或 apply；之后由用户在本地 OrbStack 上手动安装了 release（chart 96.2.2，并叠加 OrbStack override）。EKS 尚未安装。

## Verification

2026-12-15 只读校验（本机没有该 EKS 集群的 kubeconfig，未做集群侧校验）：

- 用 chart `96.2.2` 对本 values 执行 `helm template` 与 `helm lint`，确认可以渲染，检查渲染结果包含预期的 StatefulSet / Deployment / DaemonSet / PVC / Service / ServiceMonitor 等对象；控制面禁用项对应对象不渲染。
- 叠加 `kube-prometheus-stack-values.orbstack.yaml` 后再次 `helm lint` / `helm template`，确认 kubelet ServiceMonitor 多出 `/metrics/resource` 端点，并带有 `resourceMetricRelabelings`（补 `metrics_path=/metrics/cadvisor` 与 `image=unknown`）。
- `kubectl kustomize namespaces/facilities` 仍只渲染原有 kustomize 清单，不包含 kube-prometheus-stack 的 Helm 对象。
- 2026-12-15 在本地 OrbStack（context `orbstack`）已安装的 release 上只读排查：Grafana Pod 仪表盘显示 requests/limits 但 CPU Usage / Memory Usage 为 No data；Prometheus 中没有任何 `container_*` 序列；kubelet `/metrics/cadvisor` 只有 31 行 `machine_*` 指标，而 `/metrics/resource` 有 229 行含容器 CPU/内存指标。未对已安装 release 执行升级 / apply。

## Related

- Chart：[prometheus-community/helm-charts / kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
- 版本 pin：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 单元说明：[`README.md`](../../../../README.md) 的「`facilities` 单元」一节
- 应用边界：[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)
- 默认 StorageClass：[顶层 cluster/ 与 EKS 默认 StorageClass](../architecture/2026-12-10-add-cluster-default-storageclass.md)
