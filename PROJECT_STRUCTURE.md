# 项目结构

xxx.kube 是微服务的 Kubernetes 配置集中管理仓库：资源以声明式 YAML 维护，用 Kustomize 组合，不含应用代码。唯一例外是 Temporal——它以 Helm release 管理，配置仍入库（`development` 的已安装；`faary` 线上的 values 是**未安装**的初始稿，见下表）。

| 路径 | 说明 |
| --- | --- |
| `namespaces/faary/` | 业务主命名空间 `faary`（品牌名）的基础配置：`namespace.yaml`（Namespace 对象）与 `kustomization.yaml`（显式列出 resources）；业务应用及其资源归属此单元。另含线上（AWS EKS）Temporal 的 Helm values `temporal-values.yaml`（chart `temporal` 1.8.0 / appVersion 1.32.2，T1 规格，内部测试阶段全部 1 副本（PDB 已配、扩副本后生效），连 Aurora Serverless v2 的 `temporal`/`temporal_visibility` 两库；**未 `helm install`**，不经 kustomize/`apply.sh`，密码取自同命名空间的 Secret `secrets`，集群 writer endpoint `prod-1.cluster-c8vco6cua2nf.us-east-1.rds.amazonaws.com:5432` 已明文写进 values（不要用实例 endpoint，故障切换后会变成 reader）；见 [note](.agents/notes/proposed/feature/2026-11-29-add-faary-temporal.md)）。另有 `temporal-web-networkpolicy.yaml`：只允许 `cloudflare` 命名空间的 Pod 访问 `temporal-web:8080`（需 VPC CNI 开启 network policy 才生效） |
| `namespaces/cloudflare/` | 线上 Temporal UI 的对外入口单元（**不部署到本地**）：命名空间 `cloudflare` + `cloudflared` Deployment（2 副本，remotely-managed Cloudflare Tunnel connector，token 取自同命名空间 Secret `secrets` 的 `cfTunnelToken` 键）+ ServiceAccount（不挂 token）+ PodDisruptionBudget（`minAvailable: 1`），把 `https://temporal.faary.ai` 的流量转发到 `temporal-web.faary.svc.cluster.local:8080`；TLS 与登录（Cloudflare Access）都在 Cloudflare 侧，集群不需要 Ingress/公网 IP；见 [note](.agents/notes/proposed/feature/2026-11-29-add-cloudflare-tunnel.md) |
| `namespaces/development/` | 开发者本地环境用的便捷单元（**不部署到生产**）：命名空间 `development` 的基础配置，与 `faary/` 同构（`managed-by: development`，独立 `apply.sh`）；另含本地开发用的 PostgreSQL StatefulSet（`postgres:18.7-trixie`，库/用户 `faary`，密码取自同命名空间 `secrets` 的 `dbPassword`）与 Valkey StatefulSet（`valkey/valkey:9-trixie`，AOF 持久化，监听 `valkey:6379`，密码取自同命名空间 `secrets` 的 `vkPassword`）；以及 Helm release `temporal`（chart `temporal` 1.8.0，Temporal server + UI，持久化复用同库 PostgreSQL 的 `temporal`/`temporal_visibility` 库，配置在 `temporal-values.yaml`，不经 kustomize/`apply.sh`；见 [note](.agents/notes/implemented/feature/2026-11-24-add-development-temporal.md)） |
| `namespaces/<ns>/apply.sh` | 应用该命名空间单元：预检 + server dry-run 预演 + `kubectl apply -k namespaces/<ns> -n <ns> --prune -l managed-by=<ns> --prune-allowlist=...`，回收类型清单 (`prune_allowlist`，起步为 `core/v1/Namespace`；`development` 含 `core/v1/Service`、`apps/v1/StatefulSet`，`faary` 含 `networking.k8s.io/v1/NetworkPolicy`，`cloudflare` 含 `core/v1/ServiceAccount`、`apps/v1/Deployment`、`policy/v1/PodDisruptionBudget`) 随单元维护且只增不减；见 [note](.agents/notes/implemented/process/2026-11-02-apply-namespace-script.md) |
| `.agents/notes/` | Agent Notes，记录布局与流程决策；规则见 [`.agents/notes/README.md`](.agents/notes/README.md) |
| `AGENTS.md` | 面向 agent 的工作区说明入口 |
| `README.md` | 面向人的仓库用途与使用约定 |

每个 `namespaces/<ns>/kustomization.yaml` 都带 `labels` 转换器注入 `managed-by: <ns>`（值等于该目录的命名空间名），目录内所有资源自动获得该标签，供 `kubectl apply -k namespaces/<ns> -n <ns> --prune -l managed-by=<ns>`（即 `namespaces/<ns>/apply.sh`）回收。标签只在 Kustomization 中声明一次，不写进单个 YAML。该标签只覆盖 kustomize 渲染出的对象；两处 Temporal（`development` 的 release、`faary` 的待装 values）都由 Helm 管理，不带该标签，也不受 `apply.sh` 的 prune 影响。

新增命名空间：复制 `namespaces/faary/` 目录，把目录名、对象名与 `kustomization.yaml` 的 `managed-by` 值一并改成新命名空间名。跨命名空间共享的对象（如 ClusterRole）尚无归属目录，需要时新增顶层目录并在 `.agents/notes/` 记录。
